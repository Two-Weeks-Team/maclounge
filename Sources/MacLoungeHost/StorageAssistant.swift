import AppKit
import CryptoKit
import Darwin
import Foundation
import MacLoungeKit

/// Reads Finder's selection. Selecting goes through NSWorkspace; reading it back uses Apple Events.
public protocol FinderSelection: Sendable {
    /// Shows the file selected in a Finder window.
    @MainActor func select(_ url: URL)
    /// The files Finder shows selected. Throws `StorageAssistant.FinderError.notAllowed` without permission.
    func selection() async throws -> [URL]
}

/// A disk that can receive moved files.
public struct StorageVolume: Sendable, Equatable {
    public let id: String
    public let name: String
    public let url: URL

    public init(id: String, name: String, url: URL) {
        self.id = id
        self.name = name
        self.url = url
    }
}

/// Lists large files in the chosen folder, selects one in Finder and moves it to a disk the user approved.
/// Each step is checked against the real file system and Finder; nothing moves without a confirmed selection.
@MainActor
public final class StorageAssistant {
    public enum FinderError: Error { case notAllowed, failed }

    public static let listedFiles = 8
    public static let listedDestinations = 4

    private struct Listed: Equatable {
        let file: StorageFile
        let url: URL
        let identity: FileIdentity
    }

    private let folder: @MainActor () -> URL
    private let finder: FinderSelection
    private let volumes: @Sendable () -> [StorageVolume]
    private let freeSpace: @Sendable (URL) -> UInt64?
    private let settle: Duration
    private var listed: [String: Listed] = [:]
    private var destinations: [String: StorageVolume] = [:]
    private var confirmed: Set<String> = []
    /// The file Finder last confirmed, with when, for the cat to point at.
    public private(set) var lastRevealed: (url: URL, at: Date)?

    /// The file Finder confirmed within the last minute, once: the next cat visit points at it.
    public func takeFileToPointAt(now: Date = Date()) -> URL? {
        defer { lastRevealed = nil }
        guard let lastRevealed, now.timeIntervalSince(lastRevealed.at) < 60 else { return nil }
        return lastRevealed.url
    }

    public init(folder: @escaping @MainActor () -> URL, finder: FinderSelection = SystemFinder(),
                volumes: @escaping @Sendable () -> [StorageVolume] = { StorageAssistant.externalVolumes() },
                freeSpace: @escaping @Sendable (URL) -> UInt64? = { StorageAssistant.freeSpace($0) },
                settle: Duration = .milliseconds(400)) {
        self.folder = folder
        self.finder = finder
        self.volumes = volumes
        self.freeSpace = freeSpace
        self.settle = settle
    }

    public func perform(_ request: StorageRequest) async -> StorageReply {
        switch request.kind {
        case .scan: await scan(request.id)
        case let .reveal(file): await reveal(file, request: request.id)
        case let .move(file, destination): await move(file, to: destination, request: request.id)
        }
    }

    // MARK: Listing

    private func scan(_ request: UUID) async -> StorageReply {
        let folder = folder()
        let found = await Task.detached(priority: .userInitiated) { Self.largestFiles(in: folder) }.value
        guard let found else { return StorageReply(request: request, outcome: .failed, folder: folder.lastPathComponent) }
        let source = Self.volumeID(of: folder)
        let disks = volumes().filter { $0.id != source }.prefix(Self.listedDestinations)
        listed = [:]
        confirmed = []
        lastRevealed = nil
        var files: [StorageFile] = []
        for (url, identity) in found.prefix(Self.listedFiles) {
            let file = StorageFile(id: UUID().uuidString, name: url.lastPathComponent, bytes: identity.size)
            listed[file.id] = Listed(file: file, url: url, identity: identity)
            files.append(file)
        }
        destinations = Dictionary(disks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let offered = disks.map { StorageDestination(id: $0.id, name: $0.name, freeBytes: freeSpace($0.url)) }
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
        guard let item = listed[id] else { return StorageReply(request: request, outcome: .sourceChanged) }
        guard FileIdentity(item.url) == item.identity else {
            return StorageReply(request: request, outcome: .sourceChanged, file: item.file)
        }
        confirmed.remove(id)
        finder.select(item.url)
        var outcome = StorageReply.Outcome.selectionDiffers
        // Finder takes a moment to open the window and change its selection.
        for _ in 0..<6 {
            try? await Task.sleep(for: settle)
            do {
                let selected = try await finder.selection()
                if selected.count == 1, Self.sameFile(selected[0], item.url) {
                    outcome = .revealed
                    break
                }
            } catch FinderError.notAllowed {
                outcome = .finderNotAllowed
                break
            } catch {
                outcome = .failed
            }
        }
        if outcome == .revealed {
            confirmed.insert(id)
            lastRevealed = (item.url, Date())
        }
        return StorageReply(request: request, outcome: outcome, file: item.file)
    }

    nonisolated static func sameFile(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: Moving

    private func move(_ id: String, to destinationID: String, request: UUID) async -> StorageReply {
        guard let item = listed[id], confirmed.contains(id), let volume = destinations[destinationID] else {
            return StorageReply(request: request, outcome: .failed)
        }
        confirmed.remove(id)
        listed[id] = nil
        lastRevealed = nil
        let source = item.url.deletingLastPathComponent()
        let before = freeSpace(source)
        let freeSpace = freeSpace
        let result = await Task.detached(priority: .userInitiated) {
            Self.moveFile(item.url, identity: item.identity, to: volume.url, freeOnDestination: freeSpace(volume.url))
        }.value
        var after: UInt64?
        if result == .moved || result == .needsAttention {
            // APFS can report the freed blocks a moment after the delete.
            after = freeSpace(source)
            for _ in 0..<4 where after.map({ $0 <= (before ?? 0) }) ?? true {
                try? await Task.sleep(for: .milliseconds(500))
                after = freeSpace(source)
            }
        }
        return StorageReply(request: request, outcome: result, file: item.file, destination: volume.name,
                            freeBefore: before, freeAfter: after)
    }

    /// Copies to a hidden draft, checks the copy byte for byte, names it, and only then removes the original.
    nonisolated static func moveFile(_ source: URL, identity: FileIdentity, to volume: URL,
                                     freeOnDestination: UInt64?) -> StorageReply.Outcome {
        let manager = FileManager.default
        guard FileIdentity(source) == identity else { return .sourceChanged }
        let folder = volume.appendingPathComponent(StorageDestination.folderName, isDirectory: true)
        let target = folder.appendingPathComponent(source.lastPathComponent)
        if manager.fileExists(atPath: target.path) { return .conflict }
        if let free = freeOnDestination, free < identity.size + 64 * 1024 * 1024 { return .noRoom }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return .failed
        }
        let draft = folder.appendingPathComponent(".\(source.lastPathComponent).\(UUID().uuidString.prefix(8)).maclounge-partial")
        guard let copied = copy(source, to: draft), copied.size == identity.size,
              digest(of: draft) == copied.digest else {
            try? manager.removeItem(at: draft)
            return .failed
        }
        guard FileIdentity(source) == identity else {
            try? manager.removeItem(at: draft)
            return .sourceChanged
        }
        if renamex_np(draft.path, target.path, UInt32(RENAME_EXCL)) != 0 {
            let error = errno
            // exFAT and some other volumes cannot rename exclusively; check for a file of that name instead.
            if (error == ENOTSUP || error == EINVAL), !manager.fileExists(atPath: target.path),
               rename(draft.path, target.path) == 0 {
                // Named after the existence check.
            } else {
                try? manager.removeItem(at: draft)
                return error == EEXIST || manager.fileExists(atPath: target.path) ? .conflict : .failed
            }
        }
        do {
            try manager.removeItem(at: source)
        } catch {
            return .needsAttention
        }
        return .moved
    }

    private nonisolated static let chunk = 4 * 1024 * 1024

    nonisolated static func copy(_ source: URL, to draft: URL) -> (size: UInt64, digest: SHA256.Digest)? {
        guard FileManager.default.createFile(atPath: draft.path, contents: nil),
              let input = try? FileHandle(forReadingFrom: source),
              let output = try? FileHandle(forWritingTo: draft) else { return nil }
        defer {
            try? input.close()
            try? output.close()
        }
        var hash = SHA256()
        var size: UInt64 = 0
        do {
            while let data = try input.read(upToCount: chunk), !data.isEmpty {
                hash.update(data: data)
                try output.write(contentsOf: data)
                size += UInt64(data.count)
            }
            try output.synchronize()
        } catch {
            return nil
        }
        return (size, hash.finalize())
    }

    nonisolated static func digest(of url: URL) -> SHA256.Digest? {
        guard let input = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? input.close() }
        var hash = SHA256()
        do {
            while let data = try input.read(upToCount: chunk), !data.isEmpty { hash.update(data: data) }
        } catch {
            return nil
        }
        return hash.finalize()
    }

    // MARK: System

    /// Free space as the dashboard reports it, for the volume that holds `url`.
    public nonisolated static func freeSpace(_ url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfFileSystem(forPath: url.path)[.systemFreeSize] as? NSNumber)?.uint64Value
    }

    nonisolated static func volumeID(of url: URL) -> String? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return nil }
        return "\(info.f_fsid.val.0)-\(info.f_fsid.val.1)"
    }

    /// Writable disks other than the internal ones, such as USB drives and external SSDs.
    public nonisolated static func externalVolumes() -> [StorageVolume] {
        let keys: [URLResourceKey] = [.volumeIsInternalKey, .volumeIsLocalKey, .volumeIsReadOnlyKey,
                                      .volumeIsBrowsableKey, .volumeNameKey, .volumeIsRootFileSystemKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsInternal == false,
                  values.volumeIsLocal == true, values.volumeIsReadOnly != true, values.volumeIsBrowsable == true,
                  values.volumeIsRootFileSystem != true, let id = volumeID(of: url) else { return nil }
            return StorageVolume(id: id, name: values.volumeName ?? url.lastPathComponent, url: url)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Size, inode and modification time. A file that changed in any of them is not the file the user picked.
struct FileIdentity: Equatable, Sendable {
    let size: UInt64
    let inode: UInt64
    let device: Int32
    let modified: timespec

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        size = UInt64(info.st_size)
        inode = info.st_ino
        device = info.st_dev
        modified = info.st_mtimespec
    }

    static func == (a: Self, b: Self) -> Bool {
        a.size == b.size && a.inode == b.inode && a.device == b.device
            && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
    }
}

/// Finder on this Mac. Reading the selection needs permission to control Finder (Automation).
public struct SystemFinder: FinderSelection {
    public init() {}

    @MainActor public func select(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func selection() async throws -> [URL] {
        try await Task.detached(priority: .userInitiated) {
            let script = """
            tell application "Finder"
                set picked to selection
                set output to ""
                repeat with entry in picked
                    set output to output & POSIX path of (entry as alias) & linefeed
                end repeat
                return output
            end tell
            """
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            process.waitUntilExit()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let problem = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            guard process.terminationStatus == 0 else {
                // -1743: the user has not allowed MacLounge to control Finder.
                throw problem.contains("-1743") ? StorageAssistant.FinderError.notAllowed : StorageAssistant.FinderError.failed
            }
            return text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
        }.value
    }
}

/// Runs one storage request at a time and keeps each reply until the phone acknowledges it.
@MainActor
public final class StorageSession {
    private let perform: @MainActor (StorageRequest) async -> StorageReply
    private var replies: [StorageReply] = []
    private var recent: [UUID] = []
    public private(set) var active: StorageRequest?
    /// Called when a request finishes, with its reply.
    public var onReply: ((StorageRequest, StorageReply) -> Void)?

    public init(perform: @escaping @MainActor (StorageRequest) async -> StorageReply) {
        self.perform = perform
    }

    public var pendingReply: StorageReply? { replies.first }

    public func receive(_ storage: PhoneStorage?) {
        guard let storage else { return }
        if let acknowledged = storage.acknowledged { replies.removeAll { $0.request == acknowledged } }
        guard let request = storage.request, !recent.contains(request.id) else { return }
        recent.append(request.id)
        if recent.count > 64 { recent.removeFirst() }
        guard active == nil else {
            if replies.count < 4 { replies.append(StorageReply(request: request.id, outcome: .busy)) }
            return
        }
        active = request
        Task { [weak self, perform] in
            let reply = await perform(request)
            guard let self else { return }
            active = nil
            replies.append(reply)
            if replies.count > 4 { replies.removeFirst() }
            onReply?(request, reply)
        }
    }
}
