import AppKit
import Darwin
import Foundation
import MacLoungeKit

/// Reads Finder's selection. Selecting goes through NSWorkspace; reading it back uses Apple Events.
public protocol FinderSelection: Sendable {
    /// Shows the file selected in a Finder window.
    @MainActor func select(_ url: URL)
    /// The one file Finder shows selected, or nil when none or several are.
    /// Throws `StorageAssistant.FinderError`; an answer that takes too long throws `noAnswer`.
    func selectedFile() async throws -> URL?
}

/// A disk that can receive moved files.
public struct StorageVolume: Sendable, Equatable {
    public let id: String
    public let name: String
    public let url: URL
    /// The volume's own UUID, which another disk mounted at the same place does not share.
    public let uuid: String?
    /// The device number of the folder at `url`, which changes when another disk takes its place.
    public let device: Int32?
    /// The file system type, such as "apfs" or "exfat".
    public let format: String

    public init(id: String, name: String, url: URL, uuid: String? = nil, device: Int32? = nil, format: String = "apfs") {
        self.id = id
        self.name = name
        self.url = url
        self.uuid = uuid
        self.device = device
        self.format = format
    }

    /// Why files cannot move here, or nil when they can.
    public var problem: String? {
        FileMove.supportedFormats.contains(format) ? nil : FileMove.unsupportedReason(disk: name, format: format)
    }
}

/// What the Mac knows about a request the phone asks about by id.
public enum StorageLookup: Equatable, Sendable {
    case reply(StorageReply)
    /// No record from this registration. Whether the request ran is not known here, so this never
    /// means that nothing moved.
    case unknown
    /// The request is still running.
    case running
    /// The record cannot be read, so nothing can be said yet.
    case unavailable
}

/// Lists large files in the chosen folder, selects one in Finder and moves it to a disk the user approved.
/// Each step is checked against the real file system and Finder; nothing moves without a confirmed selection.
@MainActor
public final class StorageAssistant {
    public enum FinderError: Error { case notAllowed, noAnswer, failed }

    public static let listedFiles = 8
    public static let listedDestinations = 4
    /// Selecting in Finder gives up after this long in all.
    public static let revealLimit: Duration = .seconds(8)

    private struct Listed: Equatable {
        let file: StorageFile
        let url: URL
        let identity: FileIdentity
    }

    private struct Revealed {
        let request: UUID
        let url: URL
        let identity: FileIdentity
        let at: Date
    }

    private let folder: @MainActor () -> URL
    private let finder: FinderSelection
    private let volumes: @Sendable () -> [StorageVolume]
    private let freeSpace: @Sendable (URL) -> UInt64?
    private let settle: Duration
    private let journal: MoveJournal
    /// The current registration. Move records belong to the registration that asked for them.
    public var registration: String?
    private var listed: [String: Listed] = [:]
    private var reviewID = UUID()
    private var destinations: [String: StorageVolume] = [:]
    private var confirmed: Set<String> = []
    private var lastRevealed: Revealed?
    /// The file a visit is about to point at, checked against Finder once more before drawing.
    private var pointed: Revealed?
    /// The move running right now.
    public private(set) var activeMove: UUID?
    /// Unfinished moves from an earlier run being checked now, away from the main actor.
    private var checking: Set<UUID> = []
    /// Checks that could not settle a move yet, answered once and then checked again on the next lookup.
    private var unsettled: [UUID: StorageReply] = [:]

    public init(folder: @escaping @MainActor () -> URL, finder: FinderSelection = SystemFinder(),
                volumes: @escaping @Sendable () -> [StorageVolume] = { StorageAssistant.externalVolumes() },
                freeSpace: @escaping @Sendable (URL) -> UInt64? = { StorageAssistant.freeSpace($0) },
                settle: Duration = .milliseconds(400),
                journal: MoveJournal = MoveJournal(file: .applicationSupport("StorageMoves.json", folder: "org.maclounge.mac")),
                registration: String? = nil) {
        self.folder = folder
        self.finder = finder
        self.volumes = volumes
        self.freeSpace = freeSpace
        self.settle = settle
        self.journal = journal
        self.registration = registration
    }

    /// Forget only file choices. A copy already under way still owns its journal and receipt.
    public func invalidateReview() {
        reviewID = UUID()
        listed.removeAll()
        confirmed.removeAll()
        destinations.removeAll()
        lastRevealed = nil
        pointed = nil
    }

    private func inFavoriteFolder(_ file: URL) -> Bool {
        Self.sameFile(file.deletingLastPathComponent(), folder())
    }

    public func perform(_ request: StorageRequest) async -> StorageReply {
        switch request.kind {
        case .scan: await scan(request.id)
        case let .reveal(file): await reveal(file, request: request.id)
        case let .move(file, destination): await move(file, to: destination, request: request.id)
        }
    }

    // MARK: Pointing

    /// The file Finder confirmed for `reveal`, once, within `StorageLimits.pointWindow`, and only while it
    /// is still the same file. Any other visit gets nil.
    public func fileToPointAt(reveal: UUID, now: Date = Date()) -> URL? {
        guard let revealed = lastRevealed, revealed.request == reveal else { return nil }
        lastRevealed = nil
        pointed = nil
        guard inFavoriteFolder(revealed.url), now.timeIntervalSince(revealed.at) < StorageLimits.pointWindow,
              FileIdentity(revealed.url) == revealed.identity else { return nil }
        pointed = revealed
        return revealed.url
    }

    /// Whether Finder still shows exactly the file `fileToPointAt` returned selected: the same path and the
    /// same file, not another file that took its name. Asked once, with Finder's short limit.
    public func finderStillSelects(_ url: URL) async -> Bool {
        await confirmSelection(url) != nil
    }

    /// Like `finderStillSelects`, and gives the identity of the file Finder confirmed, so a visit beside it can
    /// keep checking for exactly that file.
    public func confirmSelection(_ url: URL) async -> FileIdentity? {
        guard let pointed, Self.sameFile(pointed.url, url) else { return nil }
        self.pointed = nil
        return await finderStillShows(url, identity: pointed.identity) ? pointed.identity : nil
    }

    /// Whether Finder still shows exactly `url` selected and it is still the file with `identity`: the same path
    /// and the same file, not one with the same name in another tab or one that took its name. Unlike
    /// `finderStillSelects`, it can be asked again, while a visit stays beside the file. Finder is asked off the
    /// main thread, within its short limit.
    public func finderStillShows(_ url: URL, identity: FileIdentity) async -> Bool {
        guard let selected = try? await finder.selectedFile() else { return false }
        return isCurrentPointingFile(url, identity: identity) && Self.sameFile(selected, url) && FileIdentity(selected) == identity
    }

    /// Recheck the local file after Finder has independently confirmed its selection.
    public func isCurrentPointingFile(_ url: URL, identity: FileIdentity) -> Bool {
        inFavoriteFolder(url) && FileIdentity(url) == identity
    }

    // MARK: Listing

    private func scan(_ request: UUID) async -> StorageReply {
        let started = reviewID
        let folder = folder()
        let found = await Task.detached(priority: .userInitiated) { Self.largestFiles(in: folder) }.value
        guard started == reviewID, Self.sameFile(folder, self.folder()) else {
            return StorageReply(request: request, outcome: .notShared)
        }
        guard let found else { return StorageReply(request: request, outcome: .failed, folder: folder.lastPathComponent) }
        let source = Self.volumeID(of: folder)
        let disks = volumes().filter { $0.id != source }.prefix(Self.listedDestinations)
        listed = [:]
        confirmed = []
        lastRevealed = nil
        var files: [StorageFile] = []
        for (url, identity) in found.prefix(Self.listedFiles) {
            let file = StorageFile(id: UUID().uuidString, name: url.lastPathComponent, bytes: identity.size,
                                   modified: identity.modifiedDate)
            listed[file.id] = Listed(file: file, url: url, identity: identity)
            files.append(file)
        }
        destinations = Dictionary(disks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let offered = disks.map {
            StorageDestination(id: $0.id, name: $0.name, freeBytes: freeSpace($0.url),
                               format: FileMove.displayFormat($0.format), problem: $0.problem,
                               totalBytes: Self.totalSpace($0.url), mountName: $0.url.lastPathComponent)
        }
        return StorageReply(request: request, outcome: .listed, folder: folder.lastPathComponent,
                            files: files, destinations: Array(offered))
    }

    /// Regular, visible files directly inside the folder, largest first. Nil when the folder cannot be read.
    nonisolated static func largestFiles(in folder: URL) -> [(URL, FileIdentity)]? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                     options: [.skipsHiddenFiles]) else { return nil }
        return items.compactMap { url -> (URL, FileIdentity)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  values.isSymbolicLink != true, values.isHidden != true,
                  let identity = FileIdentity(url), identity.size > 0 else { return nil }
            return (url, identity)
        }
        .sorted { $0.1.size != $1.1.size ? $0.1.size > $1.1.size : $0.0.lastPathComponent < $1.0.lastPathComponent }
    }

    // MARK: Finder

    private func reveal(_ id: String, request: UUID) async -> StorageReply {
        guard let item = listed[id], inFavoriteFolder(item.url) else {
            return StorageReply(request: request, outcome: .sourceChanged)
        }
        guard FileIdentity(item.url) == item.identity else {
            return StorageReply(request: request, outcome: .sourceChanged, file: item.file)
        }
        confirmed.remove(id)
        lastRevealed = nil
        finder.select(item.url)
        var outcome = StorageReply.Outcome.selectionDiffers
        var detail: String?
        let deadline = ContinuousClock.now + Self.revealLimit
        // Finder takes a moment to open the window and change its selection.
        for _ in 0..<6 where ContinuousClock.now < deadline {
            try? await Task.sleep(for: settle)
            do {
                if let selected = try await finder.selectedFile(), Self.sameFile(selected, item.url),
                   FileIdentity(selected) == item.identity {
                    outcome = .revealed
                    detail = nil
                    break
                }
                outcome = .selectionDiffers
                detail = nil
            } catch FinderError.notAllowed {
                outcome = .finderNotAllowed
                detail = nil
                break
            } catch FinderError.noAnswer {
                outcome = .failed
                detail = "Finder did not answer in time. Nothing was selected for moving."
            } catch {
                outcome = .failed
                detail = "MacLounge could not read Finder's selection."
            }
        }
        guard listed[id] == item, inFavoriteFolder(item.url) else {
            return StorageReply(request: request, outcome: .sourceChanged)
        }
        if outcome == .revealed {
            confirmed.insert(id)
            lastRevealed = Revealed(request: request, url: item.url, identity: item.identity, at: Date())
        }
        return StorageReply(request: request, outcome: outcome, file: item.file, detail: detail)
    }

    nonisolated static func sameFile(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: Moving

    /// What the Mac recorded about a move. An unfinished record from an earlier run is checked against the
    /// files away from the main actor: the lookup answers `running` until that check ends. A check that
    /// cannot settle the move, for example while its disk is not connected, is answered and not saved, so
    /// the next lookup checks again.
    public func lookup(_ request: UUID) -> StorageLookup {
        if activeMove == request || checking.contains(request) { return .running }
        switch journal.find(request) {
        case .unreadable: return .unavailable
        case .none: return .unknown
        case let .entry(entry):
            guard entry.registration == registration else { return .unknown }
            if let reply = entry.reply { return .reply(reply) }
            if let reply = unsettled.removeValue(forKey: request) { return .reply(reply) }
            checking.insert(request)
            let journal = journal
            Task { [weak self] in
                let result = await Task.detached(priority: .utility) { FileMove.reconcile(entry) }.value
                let reply = Self.reply(for: entry, result: result, freeAfter: nil)
                if result.settled { journal.finish(entry, reply: reply) }
                guard let self else { return }
                checking.remove(request)
                if !result.settled { unsettled[request] = reply }
            }
            return .running
        }
    }

    /// Waits until a lookup has an answer other than `running`, for callers that need one.
    public func settledLookup(_ request: UUID) async -> StorageLookup {
        while true {
            let found = lookup(request)
            guard found == .running else { return found }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func move(_ id: String, to destinationID: String, request: UUID) async -> StorageReply {
        // A move runs once. A request the Mac has any record of, from this registration or another, is never
        // run again: it gets that record's answer, or an unknown result until the record can be checked.
        switch journal.find(request) {
        case .unreadable:
            return StorageReply(request: request, outcome: .failed,
                                detail: "MacLounge could not read its record of earlier moves. Nothing was moved.")
        case let .entry(entry):
            if entry.registration == registration, case let .reply(earlier) = lookup(request) { return earlier }
            return StorageReply(request: request, outcome: .unknown,
                                detail: "MacLounge is still checking what happened to this move. It never moves a file twice.")
        case .none:
            break
        }
        guard let item = listed[id], inFavoriteFolder(item.url), confirmed.contains(id),
              let volume = destinations[destinationID] else {
            return StorageReply(request: request, outcome: .failed,
                                detail: "Select the file in Finder again before moving it. Nothing was moved.")
        }
        confirmed.remove(id)
        listed[id] = nil
        lastRevealed = nil
        let sourceFolder = item.url.deletingLastPathComponent()
        if let problem = volume.problem {
            return StorageReply(request: request, outcome: .unsupportedDisk, file: item.file, destination: volume.name,
                                detail: problem + " Nothing was moved.")
        }
        guard let registration else {
            return StorageReply(request: request, outcome: .failed, file: item.file, destination: volume.name)
        }
        let before = freeSpace(sourceFolder)
        let tag = String(request.uuidString.prefix(8))
        let entry = MoveJournal.Entry(request: request, registration: registration, source: item.url.path,
                                      identity: item.identity, volumeUUID: volume.uuid, volumePath: volume.url.path,
                                      volumeName: volume.name,
                                      draft: ".\(item.url.lastPathComponent).\(tag).maclounge-partial", tag: tag,
                                      file: item.file, folder: sourceFolder.lastPathComponent, freeBefore: before)
        activeMove = request
        defer { activeMove = nil }
        let journal = journal
        let freeSpace = freeSpace
        let result = await Task.detached(priority: .userInitiated) {
            FileMove.move(item.url, identity: item.identity, into: volume.url, volume: volume, draft: entry.draft,
                          tag: tag, freeOnDestination: freeSpace(volume.url)) { phase, progress in
                switch phase {
                case .started:
                    var started = entry
                    started.movedFolder = progress.folder
                    return journal.begin(started)
                case .drafted:
                    guard let mark = progress.draft else { return false }
                    return journal.drafted(request, mark: mark)
                case .named: return journal.named(request, digest: progress.digest ?? "")
                case .finished: return true
                }
            }
        }.value
        var after: UInt64?
        if result.outcome == .moved || result.outcome == .needsAttention {
            // APFS can report the freed blocks a moment after the delete.
            after = freeSpace(sourceFolder)
            for _ in 0..<4 where after.map({ $0 <= (before ?? 0) }) ?? true {
                try? await Task.sleep(for: .milliseconds(500))
                after = freeSpace(sourceFolder)
            }
        }
        let reply = Self.reply(for: entry, result: result, freeAfter: after)
        // A result a later check could change, such as an original kept aside because another file took its
        // name, is not saved as final: the next lookup checks the files again.
        if result.settled { journal.finish(entry, reply: reply) }
        return reply
    }

    private static func reply(for entry: MoveJournal.Entry, result: MoveResult, freeAfter: UInt64?) -> StorageReply {
        let measured = result.outcome == .moved || result.outcome == .needsAttention
        return StorageReply(request: entry.request, outcome: result.outcome, file: entry.file,
                            destination: entry.volumeName, freeBefore: measured ? entry.freeBefore : nil,
                            freeAfter: measured ? freeAfter : nil, detail: result.detail,
                            settled: result.settled ? nil : false)
    }

    /// Moves a file into `root`'s "MacLounge Moved" folder without a journal, as the checks in tests do.
    nonisolated static func moveFile(_ source: URL, identity: FileIdentity, to root: URL,
                                     freeOnDestination: UInt64?) -> StorageReply.Outcome {
        FileMove.move(source, identity: identity, into: root, volume: nil,
                      draft: ".\(source.lastPathComponent).\(UUID().uuidString.prefix(8)).maclounge-partial",
                      tag: String(UUID().uuidString.prefix(8)), freeOnDestination: freeOnDestination) { _, _ in true }
            .outcome
    }

    // MARK: System

    /// Free space as the dashboard reports it, for the volume that holds `url`.
    public nonisolated static func freeSpace(_ url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfFileSystem(forPath: url.path)[.systemFreeSize] as? NSNumber)?.uint64Value
    }

    /// The size of the disk that holds `url`.
    public nonisolated static func totalSpace(_ url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfFileSystem(forPath: url.path)[.systemSize] as? NSNumber)?.uint64Value
    }

    nonisolated static func volumeID(of url: URL) -> String? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return nil }
        return FileMove.volumeID(info)
    }

    /// Writable disks other than the internal ones, such as USB drives and external SSDs.
    public nonisolated static func externalVolumes() -> [StorageVolume] {
        let keys: [URLResourceKey] = [.volumeIsInternalKey, .volumeIsLocalKey, .volumeIsReadOnlyKey,
                                      .volumeIsBrowsableKey, .volumeNameKey, .volumeIsRootFileSystemKey,
                                      .volumeUUIDStringKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            var info = statfs()
            var root = stat()
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsInternal == false,
                  values.volumeIsLocal == true, values.volumeIsReadOnly != true, values.volumeIsBrowsable == true,
                  values.volumeIsRootFileSystem != true, statfs(url.path, &info) == 0, stat(url.path, &root) == 0
            else { return nil }
            return StorageVolume(id: FileMove.volumeID(info), name: values.volumeName ?? url.lastPathComponent, url: url,
                                 uuid: values.volumeUUIDString, device: root.st_dev, format: FileMove.formatName(info))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Size, inode, device and modification time. A file that changed in any of them is not the file the user picked.
public struct FileIdentity: Equatable, Sendable, Codable {
    public let size: UInt64
    public let inode: UInt64
    public let device: Int32
    public let seconds: Int
    public let nanoseconds: Int

    public init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        self.init(info)
    }

    public init?(_ info: stat) {
        guard (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        size = UInt64(info.st_size)
        inode = info.st_ino
        device = info.st_dev
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }

    var modifiedDate: Date { Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(nanoseconds) / 1e9) }
}

/// Finder on this Mac. Reading the selection needs permission to control Finder (Automation).
public struct SystemFinder: FinderSelection {
    /// How long one question to Finder may take, including a permission prompt left unanswered.
    public let limit: TimeInterval

    public init(limit: TimeInterval = 2) {
        self.limit = limit
    }

    @MainActor public func select(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func selectedFile() async throws -> URL? {
        let limit = limit
        try Task.checkCancellation()
        let selection = Task.detached(priority: .userInitiated) { try Self.ask(limit: limit) }
        return try await withTaskCancellationHandler {
            try await selection.value
        } onCancel: {
            selection.cancel()
        }
    }

    /// Asks Finder for its selection. Only one path, or nothing, comes back, so the answer stays small
    /// whatever Finder has selected; a slow or stuck answer is stopped at the limit.
    nonisolated static func ask(limit: TimeInterval) throws -> URL? {
        let script = """
        tell application "Finder"
            set picked to selection
            if (count of picked) is not 1 then return ""
            return POSIX path of ((item 1 of picked) as alias)
        end tell
        """
        let (status, text, problem) = try run(["/usr/bin/osascript", "-e", script], limit: limit)
        guard status == 0 else {
            // -1743: the user has not allowed MacLounge to control Finder.
            throw problem.contains("-1743") ? StorageAssistant.FinderError.notAllowed : StorageAssistant.FinderError.failed
        }
        let path = text.trimmingCharacters(in: .newlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    /// Runs a command whose output is small, and stops it at the limit.
    nonisolated static func run(_ arguments: [String], limit: TimeInterval) throws -> (Int32, String, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try Task.checkCancellation()
        try process.run()
        let deadline = DispatchTime.now() + limit
        while ended.wait(timeout: min(deadline, .now() + .milliseconds(50))) == .timedOut {
            if Task.isCancelled || DispatchTime.now() >= deadline {
                process.terminate()
                _ = ended.wait(timeout: .now() + 1)
                try Task.checkCancellation()
                throw StorageAssistant.FinderError.noAnswer
            }
        }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let problem = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationStatus, text, problem)
    }
}

/// Runs one storage request at a time and keeps each reply until the phone acknowledges it.
/// A move the phone asks about by id is answered from the Mac's record and never started again.
@MainActor
public final class StorageSession {
    private let perform: @MainActor (StorageRequest) async -> StorageReply
    private let lookup: @MainActor (UUID) -> StorageLookup
    private var replies: [(reply: StorageReply, isReview: Bool)] = []
    private var reviewID = UUID()
    private let resetChoices: @MainActor () -> Void
    private var recent: [UUID] = []
    public private(set) var active: StorageRequest?
    /// The visit the phone wants to point at a file, while disk space is shared.
    public private(set) var pointer: StoragePointer?
    /// Visits the phone started to point at a file, remembered even while disk space is not shared, so such
    /// a visit never appears elsewhere as if it had found the file.
    private var pointingVisits: [UUID] = []
    /// Whether disk space is shared. Without it no new step starts, files stay on the Mac,
    /// and only what happened to moves already accepted reaches the phone.
    public var sharing = true {
        didSet { if oldValue && !sharing { invalidateReview() } }
    }
    /// Called when a request finishes, with its reply.
    public var onReply: ((StorageRequest, StorageReply) -> Void)?

    public convenience init(assistant: StorageAssistant) {
        self.init(perform: assistant.perform, lookup: assistant.lookup, resetChoices: assistant.invalidateReview)
    }

    public init(perform: @escaping @MainActor (StorageRequest) async -> StorageReply,
                lookup: @escaping @MainActor (UUID) -> StorageLookup = { _ in .unavailable },
                resetChoices: @escaping @MainActor () -> Void = {}) {
        self.perform = perform
        self.lookup = lookup
        self.resetChoices = resetChoices
    }

    public func invalidateReview() {
        reviewID = UUID()
        pointer = nil
        replies.removeAll { $0.isReview }
        resetChoices()
    }

    public var pendingReply: StorageReply? { replies.first?.reply }

    /// True for a visit the phone started to point at a file.
    public func pointsAtFile(visit: UUID) -> Bool { pointingVisits.contains(visit) }

    /// The storage part of the next poll.
    /// The disk stage goes only while disk space is shared: a phone that is not shared it keeps no numbers.
    public func outbound(notice: StorageNotice?, noticeAge: TimeInterval?, pressure: StorageAlert? = nil,
                         pressureAge: TimeInterval? = nil, simulators: SimulatorSummary? = nil) -> MacStorage {
        guard sharing else {
            return MacStorage(notice: nil, reply: pendingReply?.withheld, working: active?.id, withheld: true)
        }
        return MacStorage(notice: notice, reply: pendingReply, working: active?.id, noticeAge: noticeAge,
                          reviewID: reviewID, pressure: pressure, pressureAge: pressure == nil ? nil : pressureAge,
                          simulators: simulators)
    }

    public func receive(_ storage: PhoneStorage?, respondingTo pollID: UUID? = nil) {
        guard let storage else { pointer = nil; return }
        if let acknowledged = storage.acknowledged { replies.removeAll { $0.reply.request == acknowledged } }
        if let visit = storage.pointAt?.visit, !pointingVisits.contains(visit) {
            pointingVisits.append(visit)
            if pointingVisits.count > 8 { pointingVisits.removeFirst() }
        }
        let current = pollID == nil || pollID == reviewID
        pointer = sharing && current ? storage.pointAt : nil
        if let id = storage.lookup, active?.id != id, !replies.contains(where: { $0.reply.request == id }) {
            switch lookup(id) {
            case let .reply(reply): keep(reply)
            case .unknown:
                remember(id)
                keep(StorageReply(request: id, outcome: .unknown))
            case .running, .unavailable: break
            }
        }
        guard let request = storage.request, !recent.contains(request.id) else { return }
        remember(request.id)
        if case .move = request.kind, case let .reply(earlier) = lookup(request.id) {
            keep(earlier)
            return
        }
        guard sharing, current else {
            rejectStaleRequest(request)
            return
        }
        guard active == nil else {
            if replies.count < 4 { keep(StorageReply(request: request.id, outcome: .busy), isReview: !request.isMove) }
            return
        }
        active = request
        Task { [weak self, perform, reviewID] in
            guard let self else { return }
            // Sharing or the folder may change before this task gets its turn.
            guard sharing, self.reviewID == reviewID else {
                active = nil
                rejectStaleRequest(request)
                return
            }
            let reply = await perform(request)
            active = nil
            guard request.isMove || self.reviewID == reviewID else { return }
            keep(reply, isReview: !request.isMove)
            onReply?(request, reply)
        }
    }

    private func rejectStaleRequest(_ request: StorageRequest) {
        let reply = sharing
            ? StorageReply(request: request.id, outcome: .failed,
                           detail: "The file list changed. Nothing was moved. Review files again.")
            : StorageReply(request: request.id, outcome: .notShared)
        keep(reply, isReview: !request.isMove)
    }

    private func keep(_ reply: StorageReply, isReview: Bool = false) {
        replies.removeAll { $0.reply.request == reply.request }
        replies.append((reply, isReview))
        if replies.count > 4 { replies.removeFirst() }
    }

    private func remember(_ id: UUID) {
        recent.append(id)
        if recent.count > 64 { recent.removeFirst() }
    }
}
