import CryptoKit
import Darwin
import Foundation

/// One file of a test run's bundle: its result, its recording, its log or other files sharing its name.
public struct ResultFile: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case result, video, log, recording, other }
    public let name: String
    public let kind: Kind
    /// Bytes the file or folder holds on disk, as the file system allocates them.
    public let allocated: Int64
    /// Names, device, inode, size and modification time of the item and, for a folder, of everything in it.
    public let fingerprint: String
    public let modified: Date
    /// A hard link or a symbolic link inside: the space is not this bundle's alone.
    public let shared: Bool
    /// What its name says it is: a result is a folder with Info.plist, a recording or log is a plain file.
    public let wellFormed: Bool
    /// Bytes of content: the file's, or for a folder everything in it.
    public var bytes: Int64 = 0

    /// Something that can stand in as the copy kept: what its name says, and not empty.
    public var usable: Bool { wellFormed && bytes > 0 }
}

/// What one test run left in a folder, grouped by file name: `name.xcresult`, `name.mov`, `name.log`...
public struct ResultBundle: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable { case passed, failed, unknown }
    public let id: String
    public let files: [ResultFile]
    public let outcome: Outcome
    /// The tests the result holds and the device they ran on; runs with the same key are runs of the same thing.
    public let key: String?
    public let finished: Date?

    public var allocated: Int64 { files.map(\.allocated).reduce(0, +) }
    public var fingerprint: String { files.map { $0.name + "=" + $0.fingerprint }.sorted().joined(separator: ";") }
}

public struct ResultCandidate: Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// Still being written or recorded.
        case running
        case failed
        /// No result, or one that could not be read.
        case outcomeUnknown
        /// Another file in the folder names one of its files: a report or submission relies on it.
        case referenced
        /// Some text file in the folder could not be read through, so whether one names it is not known.
        case referencesUnchecked
        /// The newest passing run of its tests on its device: the one copy kept as the record.
        case representative
        /// The newest recording or log of its tests on its device: the newest passing run has none of that kind.
        case onlyCopy
        /// A file is not what its name says (a folder named .mov, a result without Info.plist...).
        case unexpectedKind
        case recentlyChanged
        case shared
    }
    public enum Status: Equatable, Sendable { case keep([Reason]), ready }
    public let bundle: ResultBundle
    public let status: Status
    public let referencedBy: [String]
}

public enum ResultBundles {
    /// Reads a result: whether it passed and which tests on which device. Unknown when xcresulttool cannot read it.
    public typealias Reader = (URL) -> (ResultBundle.Outcome, String?, Date?)

    static let extensions: [String: ResultFile.Kind] = [
        "xcresult": .result, "mov": .video, "mp4": .video, "log": .log, "txt": .log, "recpid": .recording,
    ]
    static let texts: Set<String> = ["md", "json", "txt", "log", "csv", "html", "yml", "yaml"]

    /// Groups the folder's own files (not its subfolders' files) by name.
    public static func scan(_ folder: URL, read: Reader = xcresult) throws -> [ResultBundle] {
        let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        var groups: [String: [URL]] = [:]
        for url in items where extensions[url.pathExtension.lowercased()] != nil {
            groups[url.deletingPathExtension().lastPathComponent, default: []].append(url)
        }
        return groups.keys.sorted().map { stem in
            let urls = groups[stem]!.sorted { $0.lastPathComponent < $1.lastPathComponent }
            let files = urls.map(describe)
            let result = urls.first { $0.pathExtension.lowercased() == "xcresult" }
            let readable = result.map { u in files.first { $0.name == u.lastPathComponent }!.wellFormed } ?? false
            let (outcome, key, finished) = readable ? read(result!) : (.unknown, nil, nil)
            return ResultBundle(id: stem, files: files, outcome: outcome, key: key, finished: finished)
        }
    }

    /// Sorts each bundle: what stays and why, or ready to go to the Trash.
    public static func classify(_ bundles: [ResultBundle], in folder: URL, now: Date,
                                alive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM },
                                quiet: TimeInterval = 600) -> [ResultCandidate] {
        let (references, complete) = Self.references(in: folder, bundles: bundles)
        func later(_ a: ResultBundle, _ b: ResultBundle) -> Bool {
            (a.finished ?? .distantPast, a.id) > (b.finished ?? .distantPast, b.id)
        }
        // The newest passing run of each test on each device stays as its record, and so does the newest recording
        // and the newest log of each, when that run has none of its own.
        var newest: [String: ResultBundle] = [:]
        var newestOfKind: [String: ResultBundle] = [:]
        for b in bundles where b.outcome == .passed {
            guard let key = b.key else { continue }
            if newest[key].map({ later(b, $0) }) ?? true { newest[key] = b }
            // An empty or malformed recording or log does not stand in for an older one.
            for kind in Set(b.files.filter(\.usable).map(\.kind)) where kind == .video || kind == .log {
                let k = key + "#" + kind.rawValue
                if newestOfKind[k].map({ later(b, $0) }) ?? true { newestOfKind[k] = b }
            }
        }
        return bundles.map { b in
            var why: [ResultCandidate.Reason] = []
            if let recording = b.files.first(where: { $0.kind == .recording }) {
                let pid = (try? String(contentsOf: folder.appendingPathComponent(recording.name), encoding: .utf8))
                    .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                // A recorder file that does not read as an ended process keeps the run.
                if pid.map(alive) ?? true { why.append(.running) }
            }
            switch b.outcome {
            case .failed: why.append(.failed)
            case .unknown: why.append(.outcomeUnknown)
            case .passed: break
            }
            let by = references[b.id] ?? []
            if !by.isEmpty { why.append(.referenced) }
            if !complete { why.append(.referencesUnchecked) }
            if b.outcome == .passed {
                if b.key == nil || newest[b.key!]?.id == b.id {
                    why.append(.representative)
                } else if [ResultFile.Kind.video, .log].contains(where: { newestOfKind[b.key! + "#" + $0.rawValue]?.id == b.id }) {
                    why.append(.onlyCopy)
                }
            }
            if b.files.contains(where: { !$0.wellFormed }) { why.append(.unexpectedKind) }
            if b.files.contains(where: { now.timeIntervalSince($0.modified) < quiet }) { why.append(.recentlyChanged) }
            if b.files.contains(where: \.shared) { why.append(.shared) }
            return ResultCandidate(bundle: b, status: why.isEmpty ? .ready : .keep(why), referencedBy: by)
        }
    }

    /// Which text files in the folder (and one level down) name a bundle's files, by bundle, and whether every one of
    /// them was read through. A bundle's own files at the top of the folder do not count; a same-named file
    /// elsewhere does.
    static func references(in folder: URL, bundles: [ResultBundle]) -> ([String: [String]], Bool) {
        let fm = FileManager.default
        var complete = true
        var candidates: [URL] = []
        guard let top = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return ([:], false)
        }
        for url in top {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            let ext = url.pathExtension.lowercased()
            if isDir {
                // A bundle's own result is not a document; anything else one level down is read.
                if ext == "xcresult" { continue }
                guard let inner = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) else {
                    complete = false
                    continue
                }
                candidates += inner.filter { texts.contains($0.pathExtension.lowercased()) }
            } else if texts.contains(ext) {
                candidates.append(url)
            }
        }
        let own = Set(bundles.flatMap { b in b.files.map { folder.appendingPathComponent($0.name).standardizedFileURL.path } })
        let needles = bundles.map { b in (b.id, b.files.filter { $0.kind != .recording }.map { Data($0.name.utf8) }) }
        let longest = needles.flatMap(\.1).map(\.count).max() ?? 0
        var out: [String: [String]] = [:]
        for text in candidates {
            let path = text.standardizedFileURL.path
            var found: Set<String> = []
            _ = own
            guard let handle = try? FileHandle(forReadingFrom: text) else { complete = false; continue }
            defer { try? handle.close() }
            var tail = Data()
            var ok = true
            while true {
                let chunk: Data
                do {
                    // nil, or nothing, at the end of the file; a thrown error is a file not read through.
                    guard let read = try handle.read(upToCount: 4 << 20), !read.isEmpty else { break }
                    chunk = read
                } catch {
                    ok = false
                    break
                }
                let window = tail + chunk
                for (id, names) in needles where !found.contains(id) && names.contains(where: { window.range(of: $0) != nil }) {
                    found.insert(id)
                }
                tail = window.suffix(max(longest - 1, 0))
            }
            if !ok { complete = false }
            let relative = path.replacingOccurrences(of: folder.standardizedFileURL.path + "/", with: "")
            for id in found {
                let b = bundles.first { $0.id == id }!
                if b.files.contains(where: { folder.appendingPathComponent($0.name).standardizedFileURL.path == path }) { continue }
                out[id, default: []].append(relative)
            }
        }
        return (out, complete)
    }

    static func describe(_ url: URL) -> ResultFile {
        var allocated: Int64 = 0
        var bytes: Int64 = 0
        var shared = false
        var parts: [String] = []
        var latest = Date.distantPast
        let kind = extensions[url.pathExtension.lowercased()] ?? .other
        var top = stat()
        let exists = lstat(url.path, &top) == 0
        let type = top.st_mode & S_IFMT
        func visit(_ u: URL, _ name: String) {
            var s = stat()
            guard lstat(u.path, &s) == 0 else { CacheScan.failed(); parts.append(name + ":gone"); return }
            if (s.st_mode & S_IFMT) == S_IFLNK { shared = true }
            if (s.st_mode & S_IFMT) == S_IFREG && s.st_nlink > 1 { shared = true }
            allocated += Int64(s.st_blocks) * 512
            if (s.st_mode & S_IFMT) == S_IFREG { bytes += Int64(s.st_size) }
            let m = Date(timeIntervalSince1970: TimeInterval(s.st_mtimespec.tv_sec) + TimeInterval(s.st_mtimespec.tv_nsec) / 1e9)
            latest = max(latest, m)
            parts.append("\(name):\(s.st_mode & S_IFMT):\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)")
        }
        visit(url, ".")
        if exists, type == S_IFDIR {
            let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [],
                                                      errorHandler: { _, _ in CacheScan.failed(); return true })
            if walk == nil { CacheScan.failed() }
            var inner: [URL] = []
            if let walk { for case let u as URL in walk { inner.append(u) } }
            let base = url.standardizedFileURL.path + "/"
            for u in inner.sorted(by: { $0.path < $1.path }) {
                visit(u, u.standardizedFileURL.path.replacingOccurrences(of: base, with: ""))
            }
        }
        let wellFormed: Bool = switch kind {
        case .result: exists && type == S_IFDIR && FileManager.default.fileExists(atPath: url.appendingPathComponent("Info.plist").path)
        default: exists && type == S_IFREG
        }
        var file = ResultFile(name: url.lastPathComponent, kind: kind, allocated: allocated,
                              fingerprint: SHA256.hash(data: Data(parts.joined(separator: ",").utf8))
                                  .map { String(format: "%02x", $0) }.joined(),
                              modified: latest, shared: shared, wellFormed: wellFormed)
        file.bytes = bytes
        return file
    }

    /// `xcresulttool`: passed or failed, the tests and device, and when it finished. Unknown when it cannot be read.
    public static func xcresult(_ url: URL) -> (ResultBundle.Outcome, String?, Date?) {
        func run(_ args: [String]) -> [String: Any]? {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            p.arguments = ["xcresulttool", "get", "test-results"] + args + ["--path", url.path, "--compact"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            guard (try? p.run()) != nil else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        guard let summary = run(["summary"]) else { return (.unknown, nil, nil) }
        let outcome: ResultBundle.Outcome = switch summary["result"] as? String {
        case "Passed": .passed
        case "Failed": .failed
        default: .unknown
        }
        let finished = (summary["finishTime"] as? Double).map { Date(timeIntervalSince1970: $0) }
        var names: [String] = []
        func walk(_ nodes: [[String: Any]]) {
            for n in nodes {
                if n["nodeType"] as? String == "Test Case", let id = n["nodeIdentifier"] as? String { names.append(id) }
                walk(n["children"] as? [[String: Any]] ?? [])
            }
        }
        let tests = run(["tests"])
        walk(tests?["testNodes"] as? [[String: Any]] ?? [])
        let device = ((tests?["devices"] as? [[String: Any]])?.first).map {
            "\($0["modelName"] as? String ?? "?") \($0["osVersion"] as? String ?? "?")"
        }
        let key = names.isEmpty || device == nil ? nil : names.sorted().joined(separator: ",") + " @ " + device!
        return (outcome, key, finished)
    }
}

/// An approval for one bundle as it was shown, in one folder, for ten minutes, good for one move.
public struct ResultApproval: Codable, Equatable, Sendable {
    public let id: UUID
    public let bundle: String
    public let fingerprint: String
    /// Each file as it was shown, so each is checked again right before it moves.
    public let files: [String: String]
    public let folder: String
    public let expires: Date

    public init(_ bundle: ResultBundle, folder: URL, now: Date, lifetime: TimeInterval = 600) {
        id = UUID()
        self.bundle = bundle.id
        fingerprint = bundle.fingerprint
        files = Dictionary(uniqueKeysWithValues: bundle.files.map { ($0.name, $0.fingerprint) })
        self.folder = folder.standardizedFileURL.path
        expires = now.addingTimeInterval(lifetime)
    }

    public func valid(at now: Date) -> Bool { now < expires }
}

/// Approvals already used, on disk, so one approval moves a bundle once, also after a restore or a relaunch.
public struct SpentApprovals: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public static var standard: SpentApprovals {
        if let path = ProcessInfo.processInfo.environment["MACLOUNGE_RESULT_APPROVALS"], !path.isEmpty {
            return SpentApprovals(url: URL(fileURLWithPath: path))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SpentApprovals(url: support.appendingPathComponent("org.maclounge.mac/SpentResultApprovals.json"))
    }

    /// Marks it used; false when it already was, or when the record cannot be read or written.
    public func spend(_ id: UUID) -> Bool {
        guard (try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil
        else { return false }
        let fd = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return false }
        defer { flock(fd, LOCK_UN) }
        var spent: [String] = []
        if FileManager.default.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([String].self, from: data) else {
                return false
            }
            spent = list
        }
        guard !spent.contains(id.uuidString) else { return false }
        spent.append(id.uuidString)
        return (try? JSONEncoder().encode(spent).write(to: url, options: .atomic)) != nil
    }
}

/// What was moved where, measured. Moving to the Trash frees nothing until the Trash is emptied.
public struct ResultReceipt: Codable, Equatable, Sendable {
    public struct Moved: Codable, Equatable, Sendable {
        public let original: String
        public let trashed: String
        /// The file as it was when it moved; it goes back only if it is still that file.
        public let fingerprint: String
    }
    public let bundle: String
    public let moved: [Moved]
    public let allocated: Int64
    public let freeBefore: Int64?
    public let freeAfter: Int64?
    public let at: Date

    public var measuredChange: Int64? {
        guard let freeBefore, let freeAfter else { return nil }
        return freeAfter - freeBefore
    }
}

/// A file that could not go back, where it is now and why.
public struct Unrestored: Codable, Equatable, Sendable {
    public enum Why: String, Codable, Equatable, Sendable {
        /// Something else is at its original place.
        case occupied
        /// It is no longer where it was moved.
        case missing
        /// What is there now is not the file that was moved.
        case replaced
        case failed
    }
    public let item: ResultReceipt.Moved
    public let why: Why
}

public enum ResultCleanup {
    public indirect enum Held: Error, Codable, Equatable {
        case expired, wrongFolder, gone, changed, notReady([ResultCandidate.Reason]), moveFailed, unreadable
        /// This approval was already used.
        case alreadyUsed
        /// The move stopped and putting back what had gone did not fully work: these are still away.
        case incomplete(Held, [Unrestored])
    }

    public typealias Mover = (URL) throws -> URL

    public static let trash: Mover = { url in
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        guard let out else { throw Held.moveFailed }
        return out as URL
    }

    /// Reads the folder again right now and moves the approved bundle's files to the Trash, all of them or none, each
    /// checked again just before it moves. An approval moves once.
    public static func run(_ approval: ResultApproval, folder: URL, now: Date, read: ResultBundles.Reader = ResultBundles.xcresult,
                           alive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM },
                           free: (URL) -> Int64? = SimulatorCleanup.freeBytes, spent: SpentApprovals = .standard,
                           mover: Mover = trash) -> Result<ResultReceipt, Held> {
        guard approval.valid(at: now) else { return .failure(.expired) }
        guard approval.folder == folder.standardizedFileURL.path else { return .failure(.wrongFolder) }
        guard let bundles = try? ResultBundles.scan(folder, read: read) else { return .failure(.unreadable) }
        guard let bundle = bundles.first(where: { $0.id == approval.bundle }) else { return .failure(.gone) }
        guard bundle.fingerprint == approval.fingerprint else { return .failure(.changed) }
        let candidate = ResultBundles.classify(bundles, in: folder, now: now, alive: alive).first { $0.bundle.id == bundle.id }!
        if case let .keep(why) = candidate.status { return .failure(.notReady(why)) }
        guard spent.spend(approval.id) else { return .failure(.alreadyUsed) }
        let before = free(folder)
        var moved: [ResultReceipt.Moved] = []
        func undo(_ held: Held) -> Result<ResultReceipt, Held> {
            let left = restore(moved)
            return .failure(left.isEmpty ? held : .incomplete(held, left))
        }
        for file in bundle.files {
            let url = folder.appendingPathComponent(file.name)
            // Each file as approved, right before it moves: one may change while the one before it moves.
            guard let expected = approval.files[file.name], ResultBundles.describe(url).fingerprint == expected else {
                return undo(.changed)
            }
            guard let to = try? mover(url) else { return undo(.moveFailed) }
            moved.append(.init(original: url.path, trashed: to.path, fingerprint: expected))
            guard ResultBundles.describe(to).fingerprint == expected else { return undo(.changed) }
        }
        return .success(ResultReceipt(bundle: bundle.id, moved: moved, allocated: bundle.allocated, freeBefore: before,
                                      freeAfter: free(folder), at: now))
    }

    /// A nil fingerprint asks only about occupancy. Never treat a failed lookup as an empty path.
    public struct RestoreIO {
        enum Probe { case absent, matching, different, unknown }
        var probe: (String, String?) -> Probe
        var putBack: (ResultReceipt.Moved) -> Bool

        public static var exclusive: Self {
            Self(probe: { path, expected in
                var s = stat()
                guard lstat(path, &s) == 0 else { return errno == ENOENT ? .absent : .unknown }
                guard let expected else { return .different }
                let actual = ResultBundles.describe(URL(fileURLWithPath: path)).fingerprint
                return actual == expected ? .matching : .different
            }, putBack: { item in
                renamex_np(item.trashed, item.original, UInt32(RENAME_EXCL)) == 0
            })
        }
    }

    /// Puts each moved file back where it was, if it is still the file that moved and nothing has taken its place;
    /// returns the ones that could not go back, where they are and why.
    @discardableResult
    public static func restore(_ moved: [ResultReceipt.Moved]) -> [Unrestored] {
        var io = RestoreIO.exclusive
        io.putBack = { item in
            (try? FileManager.default.moveItem(atPath: item.trashed, toPath: item.original)) != nil
        }
        return restore(moved, using: io, allowed: { _ in true })
    }

    static func restore(_ moved: [ResultReceipt.Moved], using io: RestoreIO,
                        allowed: (String) -> Bool) -> [Unrestored] {
        moved.reversed().compactMap { item in
            func left(_ why: Unrestored.Why) -> Unrestored { Unrestored(item: item, why: why) }
            guard allowed(item.original) else { return left(.failed) }
            switch io.probe(item.original, nil) {
            case .unknown: return left(.failed)
            case .absent: break
            default: return left(.occupied)
            }
            switch io.probe(item.trashed, item.fingerprint) {
            case .absent: return left(.missing)
            case .different: return left(.replaced)
            case .unknown: return left(.failed)
            case .matching: break
            }
            guard allowed(item.original) else { return left(.failed) }
            guard io.putBack(item) else {
                return left(io.probe(item.original, nil) == .different ? .occupied : .failed)
            }
            guard io.probe(item.original, item.fingerprint) == .matching,
                  io.probe(item.trashed, nil) == .absent else { return left(.failed) }
            return nil
        }
    }
}
