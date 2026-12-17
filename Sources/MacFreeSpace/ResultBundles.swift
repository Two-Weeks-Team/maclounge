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
    /// Device, inode, size and modification time of the item and, for a folder, of everything in it.
    public let fingerprint: String
    public let modified: Date
    /// A hard link or a symbolic link inside: the space is not this bundle's alone.
    public let shared: Bool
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
        /// The newest passing run of its tests on its device: the one copy kept as the record.
        case representative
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
            let (outcome, key, finished) = result.map(read) ?? (.unknown, nil, nil)
            return ResultBundle(id: stem, files: files, outcome: outcome, key: key, finished: finished)
        }
    }

    /// Sorts each bundle: what stays and why, or ready to go to the Trash.
    public static func classify(_ bundles: [ResultBundle], in folder: URL, now: Date,
                                alive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM },
                                quiet: TimeInterval = 600) -> [ResultCandidate] {
        let references = Self.references(in: folder, bundles: bundles)
        // The newest passing run of each test on each device stays as its record.
        var newest: [String: ResultBundle] = [:]
        for b in bundles where b.outcome == .passed {
            guard let key = b.key else { continue }
            if let other = newest[key], (other.finished ?? .distantPast, other.id) >= (b.finished ?? .distantPast, b.id) { continue }
            newest[key] = b
        }
        return bundles.map { b in
            var why: [ResultCandidate.Reason] = []
            let recording = b.files.first { $0.kind == .recording }
            if let recording, let pid = try? String(contentsOf: folder.appendingPathComponent(recording.name), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines), let n = Int32(pid), alive(n) {
                why.append(.running)
            }
            switch b.outcome {
            case .failed: why.append(.failed)
            case .unknown: why.append(.outcomeUnknown)
            case .passed: break
            }
            let by = references[b.id] ?? []
            if !by.isEmpty { why.append(.referenced) }
            if b.outcome == .passed, b.key == nil || newest[b.key!]?.id == b.id { why.append(.representative) }
            if b.files.contains(where: { now.timeIntervalSince($0.modified) < quiet }) { why.append(.recentlyChanged) }
            if b.files.contains(where: \.shared) { why.append(.shared) }
            return ResultCandidate(bundle: b, status: why.isEmpty ? .ready : .keep(why), referencedBy: by)
        }
    }

    /// Which text files in the folder (and one level down) name a bundle's files, by bundle.
    static func references(in folder: URL, bundles: [ResultBundle]) -> [String: [String]] {
        let texts = ["md", "json", "txt", "log", "csv", "html", "yml", "yaml"]
        var candidates: [URL] = []
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                guard url.pathExtension.lowercased() != "xcresult" else { continue }
                candidates += ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
                    .filter { texts.contains($0.pathExtension.lowercased()) }
            } else if texts.contains(url.pathExtension.lowercased()) {
                candidates.append(url)
            }
        }
        var out: [String: [String]] = [:]
        for text in candidates {
            guard let size = try? text.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8_000_000,
                  let body = try? String(contentsOf: text, encoding: .utf8) else { continue }
            let relative = text.path.replacingOccurrences(of: folder.path + "/", with: "")
            for b in bundles {
                // A bundle's own log does not count as a reference to it.
                if b.files.contains(where: { $0.name == text.lastPathComponent }) { continue }
                if b.files.contains(where: { $0.kind != .recording && body.contains($0.name) }) {
                    out[b.id, default: []].append(relative)
                }
            }
        }
        return out
    }

    static func describe(_ url: URL) -> ResultFile {
        var allocated: Int64 = 0
        var shared = false
        var parts: [String] = []
        var latest = Date.distantPast
        func visit(_ u: URL) {
            var s = stat()
            guard lstat(u.path, &s) == 0 else { parts.append(u.lastPathComponent + ":gone"); return }
            if (s.st_mode & S_IFMT) == S_IFLNK { shared = true }
            if (s.st_mode & S_IFMT) == S_IFREG && s.st_nlink > 1 { shared = true }
            allocated += Int64(s.st_blocks) * 512
            let m = Date(timeIntervalSince1970: TimeInterval(s.st_mtimespec.tv_sec) + TimeInterval(s.st_mtimespec.tv_nsec) / 1e9)
            latest = max(latest, m)
            parts.append("\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)")
        }
        visit(url)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
           let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: []) {
            for case let u as URL in walk { visit(u) }
        }
        let kind = extensions[url.pathExtension.lowercased()] ?? .other
        return ResultFile(name: url.lastPathComponent, kind: kind, allocated: allocated,
                          fingerprint: SHA256.hash(data: Data(parts.joined(separator: ",").utf8))
                              .map { String(format: "%02x", $0) }.joined(),
                          modified: latest, shared: shared)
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

/// An approval for one bundle as it was shown, in one folder, for ten minutes.
public struct ResultApproval: Codable, Equatable, Sendable {
    public let bundle: String
    public let fingerprint: String
    public let folder: String
    public let expires: Date

    public init(_ bundle: ResultBundle, folder: URL, now: Date, lifetime: TimeInterval = 600) {
        self.bundle = bundle.id
        fingerprint = bundle.fingerprint
        self.folder = folder.standardizedFileURL.path
        expires = now.addingTimeInterval(lifetime)
    }

    public func valid(at now: Date) -> Bool { now < expires }
}

/// What was moved where, measured. Moving to the Trash frees nothing until the Trash is emptied.
public struct ResultReceipt: Codable, Equatable, Sendable {
    public struct Moved: Codable, Equatable, Sendable {
        public let original: String
        public let trashed: String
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

public enum ResultCleanup {
    public enum Held: Error, Equatable {
        case expired, wrongFolder, gone, changed, notReady([ResultCandidate.Reason]), moveFailed, unreadable
    }

    public typealias Mover = (URL) throws -> URL

    public static let trash: Mover = { url in
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        guard let out else { throw Held.moveFailed }
        return out as URL
    }

    /// Reads the folder again right now and moves the approved bundle's files to the Trash, all of them or none.
    public static func run(_ approval: ResultApproval, folder: URL, now: Date, read: ResultBundles.Reader = ResultBundles.xcresult,
                           alive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM },
                           free: (URL) -> Int64? = SimulatorCleanup.freeBytes, mover: Mover = trash) -> Result<ResultReceipt, Held> {
        guard approval.valid(at: now) else { return .failure(.expired) }
        guard approval.folder == folder.standardizedFileURL.path else { return .failure(.wrongFolder) }
        guard let bundles = try? ResultBundles.scan(folder, read: read) else { return .failure(.unreadable) }
        guard let bundle = bundles.first(where: { $0.id == approval.bundle }) else { return .failure(.gone) }
        guard bundle.fingerprint == approval.fingerprint else { return .failure(.changed) }
        let candidate = ResultBundles.classify(bundles, in: folder, now: now, alive: alive).first { $0.bundle.id == bundle.id }!
        if case let .keep(why) = candidate.status { return .failure(.notReady(why)) }
        let before = free(folder)
        var moved: [ResultReceipt.Moved] = []
        for file in bundle.files {
            let url = folder.appendingPathComponent(file.name)
            do {
                let to = try mover(url)
                moved.append(.init(original: url.path, trashed: to.path))
            } catch {
                // All or none: put back what already went.
                _ = restore(moved)
                return .failure(.moveFailed)
            }
        }
        return .success(ResultReceipt(bundle: bundle.id, moved: moved, allocated: bundle.allocated, freeBefore: before,
                                      freeAfter: free(folder), at: now))
    }

    /// Puts each moved file back where it was, unless something has taken its place; returns the ones that could not.
    @discardableResult
    public static func restore(_ moved: [ResultReceipt.Moved]) -> [ResultReceipt.Moved] {
        moved.filter { item in
            guard !FileManager.default.fileExists(atPath: item.original),
                  (try? FileManager.default.moveItem(atPath: item.trashed, toPath: item.original)) != nil
            else { return true }
            return false
        }
    }
}
