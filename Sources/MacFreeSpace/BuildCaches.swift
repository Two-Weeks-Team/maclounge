import CryptoKit
import Darwin
import Foundation

/// A cache a build tool keeps in a project and makes again on the next build: Cargo's incremental, dependency and
/// build-script output, SwiftPM's and Xcode's intermediates, index and module cache, and downloaded packages. Found
/// only by each tool's own signature; products, results and sources are never listed.
public struct BuildCache: Equatable, Sendable {
    public enum Tool: String, Codable, Sendable { case cargo, swiftPM, xcode }
    public enum Part: String, Codable, Sendable {
        case incremental, dependencies, buildScripts, intermediates, index, moduleCache, packageDownloads
    }
    /// The folder the tool keeps its output in: `target`, `.build` or a DerivedData folder.
    public let home: String
    /// What it was built from, as far as the tool records it.
    public let project: String
    public let tool: Tool
    public let part: Part
    /// The folders that make up this part, as they were read.
    public let items: [ResultFile]
    public let folders: [String]

    public var id: String { home + "#" + part.rawValue + "#" + (folders.count == 1 ? folders[0] : "\(folders.count)") }
    public var allocated: Int64 { items.map(\.allocated).reduce(0, +) }
    public var modified: Date { items.map(\.modified).max() ?? .distantPast }
}

public struct CacheCandidate: Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// Something in it changed in the last ten minutes.
        case recentlyChanged
        /// A process has a file in it open.
        case openFiles
        /// A build tool is working in this project, or whether one is could not be told.
        case activeWork
        /// Open files could not be checked.
        case unchecked
        /// A hard or symbolic link inside: the space is not this cache's alone.
        case shared
        /// A downloaded package whose sources could not be shown to come back as they are: changes, untracked files,
        /// a commit no remote or tag holds, or a checkout git cannot read.
        case uniqueSource
        /// Test results are inside; they are kept wherever they are.
        case holdsResults
        /// The user confirmed in MacLounge that there was recent activity in this project.
        case confirmedActivity
    }
    public enum Status: Equatable, Sendable { case keep([Reason]), ready }
    public let cache: BuildCache
    public let status: Status
    /// The same folder was moved to the Trash before and the tool made it again: not counted again as recovered.
    public let regenerated: Bool
}

/// What runs on this Mac, asked through injectable checks so tests never look at real processes.
/// What MacLounge says about the user's confirmed lines: whether one about recent activity holds a project folder.
/// MacLounge sets it whenever its lines or the projects it may read change; until then nothing is held.
public enum ConfirmedActivity {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var check: @Sendable (URL) -> Bool = { _ in false }

    public static func use(_ check: @escaping @Sendable (URL) -> Bool) {
        lock.lock(); defer { lock.unlock() }
        self.check = check
    }

    public static func holds(_ project: URL) -> Bool {
        lock.lock()
        let check = self.check
        lock.unlock()
        return check(project)
    }
}

public struct CacheActivity: Sendable {
    /// true when a process has a file open under the folder, nil when that cannot be told.
    public var openFiles: @Sendable (URL) -> Bool?
    /// true when a build tool works in the project folder, nil when that cannot be told.
    public var working: @Sendable (URL) -> Bool?

    /// true when a downloaded package checkout would come back as it is: clean, and its commit held by a remote
    /// branch or tag; nil when git cannot tell.
    public var reproducible: @Sendable (URL) -> Bool?

    /// true when the user confirmed a line about recent activity in the project folder that may still be used. It only
    /// keeps; it never makes a cache ready.
    public var confirmedActivity: @Sendable (URL) -> Bool

    public init(openFiles: @escaping @Sendable (URL) -> Bool?, working: @escaping @Sendable (URL) -> Bool?,
                reproducible: @escaping @Sendable (URL) -> Bool? = CacheActivity.gitReproducible,
                confirmedActivity: @escaping @Sendable (URL) -> Bool = { _ in false }) {
        self.openFiles = openFiles
        self.working = working
        self.reproducible = reproducible
        self.confirmedActivity = confirmedActivity
    }

    /// Only what a remote holds comes back: no changes, untracked or ignored files, no stash, and no commit (HEAD,
    /// a branch or a tag) that no remote branch holds. A local tag alone proves nothing.
    public static let gitReproducible: @Sendable (URL) -> Bool? = { checkout in
        var s = stat()
        guard lstat(checkout.appendingPathComponent(".git").path, &s) == 0 else { return nil }
        func git(_ args: [String]) -> (Int32, String) {
            run("/usr/bin/git", ["-C", checkout.path] + args, timeout: 30)
        }
        let (c1, status) = git(["status", "--porcelain", "--untracked-files=all", "--ignored"])
        guard c1 == 0 else { return nil }
        if !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        let (c2, stash) = git(["for-each-ref", "--count=1", "--format=%(refname)", "refs/stash"])
        guard c2 == 0 else { return nil }
        if !stash.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        let (c3, local) = git(["rev-list", "-n", "1", "HEAD", "--branches", "--tags", "--not", "--remotes"])
        guard c3 == 0 else { return nil }
        return local.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static let system = CacheActivity(
        openFiles: { url in
            // lsof lists the processes holding a file open; it exits 1 both when none is found and with +D when some
            // are, so the list decides. A timeout or another exit is an answer not had.
            let (code, out) = run("/usr/sbin/lsof", ["-t", "+D", url.path], timeout: 60)
            if !out.isEmpty && (code == 0 || code == 1) { return true }
            return code == 0 || code == 1 ? false : nil
        },
        working: { project in
            // ucomm is the program's own name, without its path; ps pads it with spaces.
            let (code, out) = run("/bin/ps", ["-axww", "-o", "pid=,ucomm="], timeout: 20)
            guard code == 0 else { return nil }
            let pids = buildToolPIDs(out)
            if pids.isEmpty { return false }
            // A build tool is running somewhere: it counts if its working folder or its arguments are in this project.
            // lsof names the real path (/private/var/...), which URL standardizing would turn back into /var/...
            let root = realpath(project.path, nil).map { p -> String in defer { free(p) }; return String(cString: p) } ?? project.path
            let (c2, cwd) = run("/usr/sbin/lsof", ["-a", "-d", "cwd", "-Fn", "-p", pids.map(String.init).joined(separator: ",")], timeout: 20)
            guard c2 == 0 || c2 == 1 else { return nil }
            if cwd.split(separator: "\n").contains(where: { $0.hasPrefix("n") && ($0.dropFirst() == root || $0.dropFirst().hasPrefix(root + "/")) }) {
                return true
            }
            let (c3, args) = run("/bin/ps", ["-ww", "-o", "args=", "-p", pids.map(String.init).joined(separator: ",")], timeout: 20)
            guard c3 == 0 || c3 == 1 else { return nil }
            return args.contains(root)
        },
        confirmedActivity: { ConfirmedActivity.holds($0) })

    static let buildTools: Set<String> = ["cargo", "rustc", "swift-build", "swift-frontend", "swift-package", "xcodebuild",
                                          "XCBBuildService", "SWBBuildService", "clang", "ld"]

    /// The processes in `ps -o pid=,ucomm=` output that are build tools, whatever padding ps adds around the name.
    static func buildToolPIDs(_ psOutput: String) -> [Int32] {
        psOutput.split(separator: "\n").compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2 else { return nil }
            let name = String(parts[1]).trimmingCharacters(in: .whitespaces)
            guard buildTools.contains(name.split(separator: "/").last.map(String.init) ?? name) else { return nil }
            return Int32(parts[0])
        }
    }

    static func run(_ tool: String, _ args: [String], timeout: TimeInterval) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        // Unread, a stderr pipe can fill with lsof's warnings and stall it.
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, "") }
        let deadline = DispatchTime.now() + timeout
        let reader = DispatchQueue(label: "cache-activity")
        var data = Data()
        let group = DispatchGroup()
        group.enter()
        reader.async { data = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        if group.wait(timeout: deadline) == .timedOut { p.terminate(); return (-1, "") }
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Folders moved before, so a cache the tool makes again is shown as regenerated and not counted twice.
public struct CacheRecord: Codable, Equatable, Sendable {
    public struct Cleaned: Codable, Equatable, Sendable {
        public let folder: String
        public let allocated: Int64
        public let at: Date
    }
    public var version = 1
    public var cleaned: [Cleaned] = []
    fileprivate var phoneResults: [String: Data]?
    // Separate from the original R7 receipt. Absent on v1 ledgers before the first explicit return.
    struct ReturnProgress: Codable, Equatable, Sendable {
        var generation = 0
        var inFlight: Set<Int> = []
        var finished: Set<Int> = []
        var secondChoices: [UUID: PhoneCacheSecondChoice.Outcome]?
    }
    var phoneReturns: [String: ReturnProgress]?
    // Both absent on ledgers written before the Mac kept its own order. Never filled in afterwards.
    var hostSequence: Int?
    var hostStamps: [String: CacheHostTimes]?
    public init() {}

    // V1 writers know only "cleaned". Version 2 was already treated as unreadable.
    // Protect the first extended write, including a proposal that has no receipt yet.
    private static let extendedVersion = 3
    private var protectedFields: [String]?

    private var extensionsPresent: [String] {
        var names = [String]()
        if phoneResults != nil { names.append("phoneResults") }
        if phoneReturns != nil { names.append("phoneReturns") }
        if hostSequence != nil { names.append("hostSequence") }
        if hostStamps != nil { names.append("hostStamps") }
        return names
    }

    private var hasEvidence: Bool {
        if let hostSequence, hostSequence <= 0 { return false }
        guard phoneReturns?.isEmpty != true, hostStamps?.isEmpty != true,
              phoneResults?.isEmpty != true, phoneResults?.values.contains(where: { $0.isEmpty }) != true
        else { return false }
        return hostSequence != nil || phoneResults != nil || phoneReturns != nil || hostStamps != nil
    }

    // Shared with receipt projections. CacheLedger also checks the original JSON
    // for fields that Codable cannot preserve.
    var readable: Bool {
        switch version {
        case 1: return protectedFields == nil
        case Self.extendedVersion: return hasEvidence && protectedFields == extensionsPresent
        default: return false
        }
    }

    fileprivate mutating func protectExtensions() throws {
        let fields = extensionsPresent
        guard !fields.isEmpty else {
            guard protectedFields == nil else { throw CacheLedger.Unreadable() }
            return
        }
        guard hasEvidence else { throw CacheLedger.Unreadable() }
        if version == 1 { version = Self.extendedVersion }
        protectedFields = fields
    }

    /// Only allocate inside a ledger update. Missing order must not undo an effect or reset a counter.
    mutating func nextStamp(at time: Date) -> CacheHostStamp? {
        let last = hostSequence ?? 0
        guard time.timeIntervalSince1970.isFinite, last < Int.max,
              hostSequence == nil || last > 0 else { return nil }
        // v1 may have no counter at all. Never start over behind stamps we can still see.
        if let history = hostStamps {
            for times in history.values {
                if let p = times.proposed, p.sequence > last { return nil }
                if let m = times.moved, m.sequence > last { return nil }
                if times.restored?.values.contains(where: { $0.sequence > last }) == true { return nil }
            }
        }
        hostSequence = last + 1
        return CacheHostStamp(at: time, sequence: last + 1)
    }

    /// Called only in the transaction inserting the original, unique move receipt.
    mutating func recordMoveTime(offer: UUID, proposed: CacheHostStamp?, finished: Date) {
        // Include the committed proposal in the check even if the counter disappeared since presentation.
        if hostStamps == nil { hostStamps = [:] }
        hostStamps?[offer.uuidString] = CacheHostTimes(proposed: proposed)
        let moved = nextStamp(at: finished)
        hostStamps?[offer.uuidString]?.moved = moved
    }

    /// When this Mac made the offer, finished the move and put each folder back, as it saw each one happen.
    /// nil without a successful move for this exact card; a missing field is unknown, not zero or now.
    public func hostTimes(offer: UUID, target: String, revision: Int, registration: String) -> CacheHostTimes? {
        guard PhoneCacheOffer.returnSource(in: self, id: offer, target: target, revision: revision,
                                           registration: registration) != nil else { return nil }
        return hostStamps?[offer.uuidString] ?? CacheHostTimes()
    }

    public func regenerated(_ cache: BuildCache) -> Bool {
        cache.folders.contains { f in cleaned.contains { $0.folder == f } }
    }
    /// Space moved to the Trash once per folder, whatever was made again after.
    public var countedOnce: Int64 {
        Dictionary(grouping: cleaned, by: \.folder).values.compactMap { $0.min { $0.at < $1.at }?.allocated }.reduce(0, +)
    }
}

/// A time this Mac read from its own clock when it saw something happen, and its place in this Mac's order.
/// Times are kept to the second; the sequence orders events within one.
public struct CacheHostStamp: Codable, Equatable, Sendable {
    public let at: Date
    public let sequence: Int
}

public struct CacheHostTimes: Codable, Equatable, Sendable {
    /// When the offer was made on this Mac, before the iPhone saw it.
    public var proposed: CacheHostStamp?
    /// When every folder had moved and the receipt was written.
    public var moved: CacheHostStamp?
    /// By row: when this Mac put the folder back itself and saw it home. A row put back elsewhere has none.
    public var restored: [Int: CacheHostStamp]?

    public init(proposed: CacheHostStamp? = nil, moved: CacheHostStamp? = nil, restored: [Int: CacheHostStamp]? = nil) {
        self.proposed = proposed
        self.moved = moved
        self.restored = restored
    }
}

/// A transaction succeeds only after the mutated record has been stored.
protocol CacheRecordUpdating {
    func update(_ body: (inout CacheRecord) throws -> Void) throws
}

extension CacheRecordUpdating {
    /// A stamp for an offer this Mac is making now. nil when the ledger cannot be written: then the offer's time is
    /// unknown, never guessed later.
    func stampProposal(at time: Date) -> CacheHostStamp? {
        var stamp: CacheHostStamp?
        do {
            try update {
                stamp = $0.nextStamp(at: time)
                guard stamp != nil else { throw CacheLedger.Unreadable() }
            }
            return stamp
        } catch {
            return nil
        }
    }
}

public struct CacheLedger: Sendable, CacheRecordUpdating {
    public let url: URL
    public init(url: URL) { self.url = url }

    public static var standard: CacheLedger {
        if let path = ProcessInfo.processInfo.environment["MACLOUNGE_CACHE_LEDGER"], !path.isEmpty {
            return CacheLedger(url: URL(fileURLWithPath: path))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return CacheLedger(url: support.appendingPathComponent("org.maclounge.mac/BuildCaches.json"))
    }

    public struct Unreadable: Error {}

    // An empty legacy lock cannot tell us whether a ledger was lost. Only a failed
    // first transaction leaves this marker. Never unlink a lock under a waiting writer.
    private static let uncommitted = Array("MacLounge.CacheLedger.first-write-failed\n".utf8)
    private static func mayRetry(_ fd: Int32) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_size == uncommitted.count else { return false }
        var bytes = [UInt8](repeating: 0, count: uncommitted.count)
        return pread(fd, &bytes, uncommitted.count, 0) == uncommitted.count && bytes == uncommitted
    }

    public func read() throws -> CacheRecord {
        if let record = try existing() { return record }
        let fd = open(url.path + ".lock", O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            guard errno == ENOENT else { throw Unreadable() }
        } else {
            defer { close(fd) }
            guard Self.mayRetry(fd) else { throw Unreadable() }
        }
        return CacheRecord()
    }

    private func existing() throws -> CacheRecord? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            guard errno == ENOENT else { throw Unreadable() }
            return nil
        }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard info.st_mode & S_IFMT == S_IFREG, let data = try? Data(contentsOf: url),
              let r = try? d.decode(CacheRecord.self, from: data), r.readable,
              let original = try? Self.contents(data),
              let decoded = try? Self.contents(Self.encode(r)), original.isEqual(decoded)
        else { throw Unreadable() }
        return r
    }

    private static func encode(_ record: CacheRecord) throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(record)
    }

    // Codable silently skips unfamiliar keys. Compare the full JSON values, accounting for
    // the two unordered sets and Swift's alternating key/value encoding of UUID dictionaries.
    private static func contents(_ data: Data) throws -> NSDictionary {
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Unreadable() }
        if var returns = root["phoneReturns"] as? [String: [String: Any]] {
            for (id, var row) in returns {
                for key in ["inFlight", "finished"] {
                    if let indices = row[key] as? [Int] { row[key] = indices.sorted() }
                }
                if let pairs = row["secondChoices"] as? [Any] {
                    guard pairs.count.isMultiple(of: 2) else { throw Unreadable() }
                    var choices = [String: Any]()
                    for index in stride(from: 0, to: pairs.count, by: 2) {
                        guard let key = pairs[index] as? String, choices[key] == nil else { throw Unreadable() }
                        choices[key] = pairs[index + 1]
                    }
                    row["secondChoices"] = choices
                }
                returns[id] = row
            }
            root["phoneReturns"] = returns
        }
        return root as NSDictionary
    }

    public func update(_ body: (inout CacheRecord) throws -> Void) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lock = url.path + ".lock"
        let created = open(lock, O_CREAT | O_EXCL | O_RDWR | O_EXLOCK, 0o600)
        let fd = created >= 0 ? created : open(lock, O_RDWR | O_NOFOLLOW | O_EXLOCK)
        guard fd >= 0 else { throw Unreadable() }
        defer { close(fd) }
        let original = try existing()
        let retry = Self.mayRetry(fd)
        guard original != nil || created >= 0 || retry else { throw Unreadable() }
        // Clear before the attempt. An interruption of unknown outcome must never authorize a reset.
        if retry, ftruncate(fd, 0) != 0 { throw Unreadable() }
        var r = original ?? CacheRecord()
        do {
            try body(&r)
            try r.protectExtensions()
            try Self.encode(r).write(to: url, options: .atomic)
        } catch {
            var info = stat()
            if original == nil, lstat(url.path, &info) != 0, errno == ENOENT {
                guard pwrite(fd, Self.uncommitted, Self.uncommitted.count, 0) == Self.uncommitted.count
                else { throw Unreadable() }
            }
            throw error
        }
    }
}

/// Discover still returns the safe subset on a partial walk. Only a completed
/// walk can be evidence that an accumulation has cleared. Scoped to one
/// synchronous C4 classification, including the existing per-folder stat walk.
enum CacheScan {
    final class Audit: @unchecked Sendable {
        private let lock = NSLock()
        private var failed = false
        func fail() { lock.withLock { failed = true } }
        var complete: Bool { lock.withLock { !failed } }
    }

    @TaskLocal static var audit: Audit?
    static func failed() { audit?.fail() }

    static func list(_ directory: URL) -> [URL] {
        do { return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch {
            failed()
            return []
        }
    }

    static func exists(_ path: String) -> Bool {
        let found = FileManager.default.fileExists(atPath: path)
        if !found, audit != nil {
            var s = stat()
            if lstat(path, &s) == 0 || errno != ENOENT { failed() }
        }
        return found
    }

    static func directory(_ path: String, optional: Bool = false) -> Bool {
        var info = stat()
        if lstat(path, &info) != 0 {
            if !optional || errno != ENOENT { failed() }
            return false
        }
        return info.st_mode & S_IFMT == S_IFDIR
    }
}

public enum BuildCaches {
    static let skip: Set<String> = [".git", "node_modules", ".venv", "venv", "__pycache__", "Pods"]

    /// Walks the folder (not following links, down to `depth` levels) and lists the caches each tool's signature
    /// proves; also the folder itself when it is a DerivedData folder or holds them.
    public static func discover(in root: URL, depth: Int = 4) -> [BuildCache] {
        var out: [BuildCache] = []
        func isDir(_ u: URL) -> Bool {
            CacheScan.directory(u.path)
        }
        func children(_ u: URL) -> [URL] {
            CacheScan.list(u)
                .filter(isDir).sorted { $0.path < $1.path }
        }
        func walk(_ u: URL, _ level: Int) {
            if let found = cargo(u) ?? swiftPM(u) ?? xcode(u) { out += found; return }
            guard level < depth else { return }
            for c in children(u) where !skip.contains(c.lastPathComponent) && c.pathExtension != "xcresult" { walk(c, level + 1) }
        }
        // The real path, so a cache found now and at run time has the same name whatever link led to it.
        guard let start = realRoot(root) else { return [] }
        walk(start, 0)
        // Every folder, the marks that named it and each folder on the way must be real folders and files inside
        // the chosen folder: a link on the way would lead somewhere else.
        return out.filter { c in
            inside(c.home, root: start.path) && c.folders.allSatisfy { inside($0, root: start.path) }
                && marks(c).allSatisfy { regularFile($0) && inside($0, root: start.path, last: false) }
        }
    }

    static func realRoot(_ root: URL) -> URL? {
        realpath(root.path, nil).map { p -> URL in defer { free(p) }; return URL(fileURLWithPath: String(cString: p)) }
    }

    /// True when `path` lies under `root` and every step down to it is a real folder, not a link. With `last` false
    /// the final step is not checked (a file).
    static func inside(_ path: String, root: String, last: Bool = true) -> Bool {
        guard path.hasPrefix(root + "/") || (path == root && last) else { return false }
        let steps = path.dropFirst(root.count).split(separator: "/").map(String.init)
        guard !steps.contains("..") && !steps.contains(".") else { return false }
        var at = root
        for (i, step) in steps.enumerated() {
            at += "/" + step
            if i == steps.count - 1 && !last { break }
            var s = stat()
            guard lstat(at, &s) == 0, (s.st_mode & S_IFMT) == S_IFDIR else { return false }
        }
        return true
    }

    static func regularFile(_ path: String) -> Bool {
        var s = stat()
        return lstat(path, &s) == 0 && (s.st_mode & S_IFMT) == S_IFREG
    }

    /// The files whose presence named this cache's tool.
    static func marks(_ c: BuildCache) -> [String] {
        switch c.tool {
        case .cargo: return [c.home + "/CACHEDIR.TAG", c.home + "/.rustc_info.json"]
        case .swiftPM: return [c.home + "/workspace-state.json"]
        case .xcode: return [c.home + "/info.plist"]
        }
    }

    /// Test results anywhere inside, found without following links.
    static func holdsResults(_ folder: String) -> Bool {
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil,
                                                     options: [], errorHandler: { _, _ in CacheScan.failed(); return true }) else { CacheScan.failed(); return true }
        for case let u as URL in e where u.pathExtension == "xcresult" { return true }
        return false
    }

    /// The package checkouts inside a downloads folder.
    static func checkouts(_ c: BuildCache) -> [URL] {
        guard c.part == .packageDownloads else { return [] }
        return c.folders.filter { $0.hasSuffix("/checkouts") }.flatMap { f in
            CacheScan.list(URL(fileURLWithPath: f))
                .filter { u in CacheScan.directory(u.path) }
        }
    }

    static func make(_ home: URL, _ project: URL, _ tool: BuildCache.Tool, _ part: BuildCache.Part,
                     _ folders: [URL]) -> BuildCache? {
        let present = folders.filter { u in
            CacheScan.directory(u.path, optional: true)
        }
        guard !present.isEmpty else { return nil }
        return BuildCache(home: home.path, project: project.path, tool: tool, part: part,
                          items: present.map(ResultBundles.describe), folders: present.map(\.path))
    }

    /// Cargo: a `target` folder with Cargo's CACHEDIR.TAG; each profile folder holds a `.fingerprint`.
    static func cargo(_ u: URL) -> [BuildCache]? {
        let marker = u.appendingPathComponent("CACHEDIR.TAG")
        guard let tag = try? String(contentsOf: marker, encoding: .utf8) else {
            if CacheScan.audit != nil, CacheScan.exists(marker.path) { CacheScan.failed() }
            return nil
        }
        guard tag.hasPrefix("Signature: 8a477f597d28d172789f06886806bc55"),
              CacheScan.exists(u.appendingPathComponent(".rustc_info.json").path)
        else { return nil }
        var profiles: [URL] = []
        for c in CacheScan.list(u) where CacheScan.directory(c.path) {
            if CacheScan.exists(c.appendingPathComponent(".fingerprint").path) { profiles.append(c) }
            // A cross-compiled build keeps its profiles one level down, under the target triple.
            for d in CacheScan.list(c)
            where CacheScan.directory(d.path) && CacheScan.exists(d.appendingPathComponent(".fingerprint").path) { profiles.append(d) }
        }
        let project = u.deletingLastPathComponent()
        return profiles.sorted { $0.path < $1.path }.flatMap { p in
            [make(u, project, .cargo, .incremental, [p.appendingPathComponent("incremental")]),
             make(u, project, .cargo, .dependencies, [p.appendingPathComponent("deps")]),
             make(u, project, .cargo, .buildScripts, [p.appendingPathComponent("build")])].compactMap { $0 }
        }
    }

    /// SwiftPM: a `.build` folder with workspace-state.json; each configuration folder (a real folder, not the
    /// debug/release links) with description.json holds intermediates (`*.build`), the index and module cache.
    static func swiftPM(_ u: URL) -> [BuildCache]? {
        guard u.lastPathComponent == ".build",
              CacheScan.exists(u.appendingPathComponent("workspace-state.json").path) else { return nil }
        let project = u.deletingLastPathComponent()
        var out: [BuildCache] = []
        func realDirs(_ d: URL) -> [URL] {
            CacheScan.list(d).filter { c in
                CacheScan.directory(c.path)
            }.sorted { $0.path < $1.path }
        }
        for triple in realDirs(u) {
            for config in realDirs(triple) where CacheScan.exists(config.appendingPathComponent("description.json").path) {
                let objects = realDirs(config).filter { $0.pathExtension == "build" }
                out += [make(u, project, .swiftPM, .intermediates, objects),
                        make(u, project, .swiftPM, .index, [config.appendingPathComponent("index")]),
                        make(u, project, .swiftPM, .moduleCache, [config.appendingPathComponent("ModuleCache")])].compactMap { $0 }
            }
        }
        // The Swift Build layout keeps one Xcode-like `out` folder: products stay, the rest is made again.
        let swiftBuild = u.appendingPathComponent("out")
        if CacheScan.exists(swiftBuild.appendingPathComponent("Intermediates.noindex").path) {
            out += [make(u, project, .swiftPM, .intermediates, [swiftBuild.appendingPathComponent("Intermediates.noindex")]),
                    make(u, project, .swiftPM, .index, [swiftBuild.appendingPathComponent("v5"),
                                                        swiftBuild.appendingPathComponent("Index.noindex")]),
                    make(u, project, .swiftPM, .moduleCache, [swiftBuild.appendingPathComponent("ModuleCache.noindex"),
                                                              swiftBuild.appendingPathComponent("SDKExplicitPrecompiledModules"),
                                                              swiftBuild.appendingPathComponent("SDKStatCaches.noindex"),
                                                              swiftBuild.appendingPathComponent("PCH")])].compactMap { $0 }
        }
        if let downloads = make(u, project, .swiftPM, .packageDownloads,
                                [u.appendingPathComponent("checkouts"), u.appendingPathComponent("repositories")]) {
            out.append(downloads)
        }
        return out
    }

    /// Xcode: a DerivedData folder, whose info.plist names the workspace. Products and Logs (where results are)
    /// stay out.
    static func xcode(_ u: URL) -> [BuildCache]? {
        let marker = u.appendingPathComponent("info.plist")
        guard let data = try? Data(contentsOf: marker) else {
            if CacheScan.audit != nil, CacheScan.exists(marker.path) { CacheScan.failed() }
            return nil
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let workspace = plist["WorkspacePath"] as? String,
              CacheScan.exists(u.appendingPathComponent("Build").path)
        else { return nil }
        let project = URL(fileURLWithPath: workspace).deletingLastPathComponent()
        return [make(u, project, .xcode, .intermediates, [u.appendingPathComponent("Build/Intermediates.noindex")]),
                make(u, project, .xcode, .index, [u.appendingPathComponent("Index.noindex")]),
                make(u, project, .xcode, .moduleCache, [u.appendingPathComponent("ModuleCache.noindex")]),
                make(u, project, .xcode, .packageDownloads, [u.appendingPathComponent("SourcePackages/checkouts"),
                                                            u.appendingPathComponent("SourcePackages/repositories")])]
            .compactMap { $0 }
    }

    public static func classify(_ caches: [BuildCache], now: Date, activity: CacheActivity = .system, record: CacheRecord,
                                quiet: TimeInterval = 600) -> [CacheCandidate] {
        // Asked once per project: true, false, or nil when it could not be told.
        var working: [String: Bool] = [:]
        var unknown: Set<String> = []
        return caches.map { c in
            var why: [CacheCandidate.Reason] = []
            if now.timeIntervalSince(c.modified) < quiet { why.append(.recentlyChanged) }
            let open = c.folders.map { activity.openFiles(URL(fileURLWithPath: $0)) }
            if open.contains(where: { $0 == true }) { why.append(.openFiles) }
            else if open.contains(where: { $0 == nil }) { why.append(.unchecked); CacheScan.failed() }
            if working[c.project] == nil && !unknown.contains(c.project) {
                if let answer = activity.working(URL(fileURLWithPath: c.project)) { working[c.project] = answer }
                else { unknown.insert(c.project); CacheScan.failed() }
            }
            if working[c.project] != false { why.append(.activeWork) }
            if c.items.contains(where: \.shared) { why.append(.shared) }
            if checkouts(c).contains(where: { activity.reproducible($0) != true }) { why.append(.uniqueSource) }
            if c.folders.contains(where: holdsResults) { why.append(.holdsResults) }
            if activity.confirmedActivity(URL(fileURLWithPath: c.project)) { why.append(.confirmedActivity) }
            return CacheCandidate(cache: c, status: why.isEmpty ? .ready : .keep(why), regenerated: record.regenerated(c))
        }
    }
}

/// An approval for one cache as it was shown, for ten minutes, good for one move.
public struct CacheApproval: Codable, Equatable, Sendable {
    public let id: UUID
    public let cache: String
    public let files: [String: String]
    public let expires: Date

    public init(_ cache: BuildCache, now: Date, lifetime: TimeInterval = 600) {
        id = UUID()
        self.cache = cache.id
        files = Dictionary(uniqueKeysWithValues: zip(cache.folders, cache.items.map(\.fingerprint)).map { ($0, $1) })
        expires = now.addingTimeInterval(lifetime)
    }

    public func valid(at now: Date) -> Bool { now < expires }
}

/// What the approval listed, what moved, measured; moving to the Trash frees nothing until it is emptied.
public struct CacheReceipt: Codable, Equatable, Sendable {
    public let cache: String
    public let planned: [String]
    public let moved: [ResultReceipt.Moved]
    public let allocated: Int64
    public let regenerated: Bool
    public let freeBefore: Int64?
    public let freeAfter: Int64?
    public let at: Date

    // Absent on old receipts. Stored only in the local, immutable phone result.
    var volumeEvidence: [Int: MoveVolume]? = nil

    public var measuredChange: Int64? {
        guard let freeBefore, let freeAfter else { return nil }
        return freeAfter - freeBefore
    }
}

/// Retain on the Mac from presentation through reply. Never reconstruct it from a phone payload.
public struct PhoneCacheOffer: Sendable {
    public struct Scope: Codable, Equatable, Sendable {
        public let registration: String
        public let root: URL
        public let revision: Int

        // Absent in older receipts. Never infer it from a current folder or phone answer.
        let projectBinding: String?

        public init(registration: String, root: URL, revision: Int) {
            self.init(registration: registration, root: root, revision: revision, projectBinding: nil)
        }

        init(registration: String, root: URL, revision: Int, projectBinding: String?) {
            self.projectBinding = projectBinding
            self.registration = registration
            self.root = root
            self.revision = revision
        }
    }

    struct Root: Codable, Equatable, Sendable {
        let path: String
        let device: dev_t
        let inode: ino_t

        init?(_ url: URL) {
            var s = stat()
            guard url.isFileURL, let real = BuildCaches.realRoot(url),
                  lstat(real.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR else { return nil }
            path = real.path
            device = s.st_dev
            inode = s.st_ino
        }
    }

    public let scope: Scope
    public let cache: BuildCache
    /// Identifies the exact selection without sending paths. A multi-folder cache ID alone can collide.
    public let target: String
    public var id: UUID { approval.id }
    public var expires: Date { approval.expires }
    var closedPlan: CacheMoveBridge.PlanRow?
    private let approval: CacheApproval
    private let root: Root
    private let eligible: @Sendable (BuildCache) -> Bool
    /// Set by the Mac that makes the offer, once. Kept with the receipt only if this card moves.
    var proposed: CacheHostStamp?

    /// The host supplies the selected project and a live exclusion check for protected projects and CI.
    public init?(scope: Scope, now: Date, activity: CacheActivity = .system, ledger: CacheLedger = .standard,
                 eligible: @escaping @Sendable (BuildCache) -> Bool) {
        guard let found = Self.look(scope: scope, now: now, activity: activity, ledger: ledger, eligible: eligible).offer
        else { return nil }
        self = found
    }

    /// One look at a chosen folder: the cache to offer, if any, and whether a cache there that would otherwise be
    /// ready was kept only because the user confirmed recent activity in the project. Nothing is said about a
    /// project without such a line: no line is not "no recent activity".
    public static func look(scope: Scope, now: Date, activity: CacheActivity = .system, ledger: CacheLedger = .standard,
                            observed: (([CacheCandidate]) -> Void)? = nil,
                            eligible: @escaping @Sendable (BuildCache) -> Bool)
        -> (offer: PhoneCacheOffer?, keptByActivity: Bool) {
        look(scope: scope, now: now, activity: activity, ledger: ledger, trial: nil,
             observed: observed, eligible: eligible)
    }

    static func look(scope: Scope, now: Date, activity: CacheActivity, ledger: CacheLedger,
                     trial: CacheTrialLink.Search?, observed: (([CacheCandidate]) -> Void)?,
                     eligible: @escaping @Sendable (BuildCache) -> Bool)
        -> (offer: PhoneCacheOffer?, keptByActivity: Bool) {
        guard !scope.registration.isEmpty, let root = Root(scope.root), let record = try? ledger.read() else {
            trial?.fail(.incomplete)
            return (nil, false)
        }
        var rows: [CacheCandidate] = []
        let choices: [CacheCandidate]
        if let trial {
            guard let narrowed = trial.candidates(scope: scope, root: root, at: now, activity: activity,
                record: record, eligible: eligible, observed: { rows = $0 }) else { return (nil, false) }
            choices = narrowed
        } else {
            rows = CacheReview.candidates(in: scope.root, now: now, activity: activity, record: record, eligible: eligible)
            choices = rows
        }
        if observed != nil, Root(scope.root) == root { observed?(rows) }
        let kept = rows.contains { $0.status == .keep([.confirmedActivity]) }
        return (PhoneCacheOffer(scope: scope, root: root, rows: choices, now: now, eligible: eligible), kept)
    }

    private init?(scope: Scope, root: Root, rows: [CacheCandidate], now: Date,
                  eligible: @escaping @Sendable (BuildCache) -> Bool) {
        guard let best = rows.filter({ $0.status == .ready }).max(by: { $0.cache.allocated < $1.cache.allocated }),
              Root(scope.root) == root else { return nil }
        self.scope = scope
        self.root = root
        self.eligible = eligible
        cache = best.cache
        approval = CacheApproval(best.cache, now: now)
        let parts = [cache.project, cache.id] + zip(cache.folders, cache.items).flatMap { [$0, $1.fingerprint] }
        target = Data(SHA256.hash(data: Data(parts.joined(separator: "\0").utf8))).base64EncodedString()
    }

    /// The frozen outcome of an interrupted cleanup, in the order offered. Not authority to retry.
    public struct Recovery: Codable, Equatable, Sendable {
        public enum State: Codable, Equatable, Sendable {
            case notMoved, moved, restored, pending(Unrestored.Why), unknown(Unrestored.Why?)
        }
        public let original: String
        public let move: ResultReceipt.Moved?
        public let state: State
    }

    fileprivate func canRestore(_ path: String) -> Bool {
        Root(scope.root) == root && BuildCaches.inside(path, root: root.path, last: false)
    }

    private struct Saved: Codable {
        enum Outcome: Codable {
            case moved(CacheReceipt)
            case kept
            case held(ResultCleanup.Held)
        }
        let id: UUID
        let target: String
        let scope: Scope
        let root: Root
        let approve: Bool
        let outcome: Outcome
        let recovery: [Recovery]?
    }

    static func recordedPlan(in record: CacheRecord, id: UUID) -> CacheMoveBridge.PlanRow? {
        guard let bytes = record.phoneResults?[id.uuidString] else { return nil }
        return (try? JSONDecoder().decode(CacheMoveBridge.Stamp.self, from: bytes))?.closedPlan
    }

    typealias ReturnSource = (scope: Scope, root: Root, receipt: CacheReceipt)

    /// Only a successful move can be the source of a later user-requested return.
    static func returnSource(in record: CacheRecord, id: UUID, target: String, revision: Int,
                             registration: String) -> ReturnSource? {
        guard let bytes = record.phoneResults?[id.uuidString],
              let saved = try? JSONDecoder().decode(Saved.self, from: bytes),
              saved.id == id, saved.target == target, saved.approve, saved.recovery == nil,
              saved.scope.registration == registration, saved.scope.revision == revision,
              case let .moved(receipt) = saved.outcome, !receipt.moved.isEmpty,
              receipt.planned == receipt.moved.map(\.original),
              Set(receipt.planned).count == receipt.moved.count,
              Set(receipt.moved.map(\.trashed)).count == receipt.moved.count else { return nil }
        return (saved.scope, saved.root, receipt)
    }

    /// Read only. Missing results (including an interrupted claim) are unknown, never permission to execute.
    /// current must still authorize this exact card. Expiry limits moving, not reading its original receipt.
    public static func replay(id: UUID, target: String, registration: String, revision: Int, approve: Bool,
                              current: () -> Scope?, ledger: CacheLedger = .standard,
                              recovery: ([Recovery]) -> Void = { _ in }) -> Result<CacheReceipt?, ResultCleanup.Held>? {
        do {
            guard let bytes = try ledger.read().phoneResults?[id.uuidString] else { return nil }
            let saved = try JSONDecoder().decode(Saved.self, from: bytes)
            guard saved.id == id, saved.target == target, saved.approve == approve,
                  saved.scope.registration == registration, saved.scope.revision == revision,
                  current() == saved.scope, Root(saved.scope.root) == saved.root else { return .failure(.changed) }
            if let rows = saved.recovery { recovery(rows) }
            switch saved.outcome {
            case .moved(let receipt): return .success(receipt)
            case .kept: return .success(nil)
            case .held(let held): return .failure(held)
            }
        } catch { return .failure(.unreadable) }
    }

    private func save(_ outcome: Saved.Outcome, approve: Bool, recovery: [Recovery]? = nil, in record: inout CacheRecord) throws {
        guard record.phoneResults?[id.uuidString] == nil else { throw CacheLedger.Unreadable() }
        let saved = Saved(id: id, target: target, scope: scope, root: root, approve: approve, outcome: outcome, recovery: recovery)
        // Preserve subsecond receipt times independently of the v1 ledger's whole-second ISO dates.
        let bytes: Data
        if case .moved = outcome {
            bytes = try CacheMoveBridge.encode(saved, plan: closedPlan)
        } else {
            bytes = try JSONEncoder().encode(saved)
        }
        if record.phoneResults == nil { record.phoneResults = [:] }
        record.phoneResults?[id.uuidString] = bytes
    }

    fileprivate func saveMove(_ receipt: CacheReceipt, in record: inout CacheRecord) throws {
        try save(.moved(receipt), approve: true, in: &record)
    }

    /// readVolume measures each moved object locally. Without it the legacy free values are
    /// observations of cache.home only, never evidence for a particular folder.
    /// registration comes from the authenticated connection. current must read live Mac state for this
    /// card (nil on withdrawal). Both policy callbacks should read synchronized snapshots.
    /// A matching answer consumes the offer even on keep or a failed recheck. Only keep returns success(nil).
    /// alreadyUsed without a saved result is unresolved, never a successful move.
    public func respond(id: UUID, target: String, registration: String, revision: Int, approve: Bool,
                        current: () -> Scope?, now: () -> Date = Date.init, activity: CacheActivity = .system,
                        ledger: CacheLedger = .standard, spent: SpentApprovals = CacheCleanup.spentStandard,
                        free: (URL) -> Int64? = SimulatorCleanup.freeBytes,
                        readVolume: CacheReceipt.VolumeReader? = nil,
                        restoreIO: ResultCleanup.RestoreIO = .exclusive,
                        recovery: ([Recovery]) -> Void = { _ in },
                        mover: ResultCleanup.Mover = ResultCleanup.trash) -> Result<CacheReceipt?, ResultCleanup.Held> {
        guard id == self.id, target == self.target, registration == scope.registration, revision == scope.revision
        else { return .failure(.changed) }
        func previous() -> Result<CacheReceipt?, ResultCleanup.Held>? {
            Self.replay(id: id, target: target, registration: registration, revision: revision,
                        approve: approve, current: current, ledger: ledger, recovery: recovery)
        }
        if let result = previous() { return result }
        // The winner can commit between the read and spend. Never run a second time if it has not.
        guard spent.spend(id) else { return previous() ?? .failure(.alreadyUsed) }
        func check() -> ResultCleanup.Held? {
            guard current() == scope, Root(scope.root) == root, eligible(cache) else { return .changed }
            return approval.valid(at: now()) ? nil : .expired
        }
        var rows: [Recovery]?
        let result: Result<CacheReceipt?, ResultCleanup.Held>
        if let held = check() {
            result = .failure(held)
        } else if !approve {
            result = .success(nil)
        } else if !BuildCaches.inside(cache.home, root: root.path) {
            result = .failure(.changed)
        } else {
            let before = readVolume == nil ? free(URL(fileURLWithPath: cache.home)) : nil
            result = CacheCleanup.perform(approval, root: scope.root, now: now(), activity: activity, ledger: ledger,
                                          claim: .phone(self, before), free: free, mover: mover, check: check,
                                          readVolume: readVolume, clock: now,
                                          restoreIO: restoreIO, report: { rows = $0 }).map(Optional.some)
        }

        var reply = result
        do {
            switch result {
            case .success(.some), .failure(.unreadable), .failure(.incomplete(.unreadable, _)):
                // Moves commit with cleaned. A failed commit must not get a second, independent write.
                break
            case .success(nil):
                try ledger.update { try save(.kept, approve: false, in: &$0) }
            case .failure(let held):
                try ledger.update { try save(.held(held), approve: approve, recovery: rows, in: &$0) }
            }
        } catch { reply = .failure(.unreadable) }
        guard current() == scope, Root(scope.root) == root else { return .failure(.changed) }
        if let rows { recovery(rows) }
        return reply
    }
}

public enum CacheCleanup {
    public static var spentStandard: SpentApprovals {
        if let path = ProcessInfo.processInfo.environment["MACLOUNGE_CACHE_APPROVALS"], !path.isEmpty {
            return SpentApprovals(url: URL(fileURLWithPath: path))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SpentApprovals(url: support.appendingPathComponent("org.maclounge.mac/SpentCacheApprovals.json"))
    }

    /// Reads the cache again right now and moves its folders to the Trash, all of them or none, each checked again
    /// just before it moves and where it lands. An approval moves once.
    public static func run(_ approval: CacheApproval, root: URL, now: Date, activity: CacheActivity = .system,
                           ledger: CacheLedger = .standard, spent: SpentApprovals = spentStandard,
                           free: (URL) -> Int64? = SimulatorCleanup.freeBytes,
                           mover: ResultCleanup.Mover = ResultCleanup.trash) -> Result<CacheReceipt, ResultCleanup.Held> {
        perform(approval, root: root, now: now, activity: activity, ledger: ledger, claim: .local(spent),
                free: free, mover: mover, check: { nil })
    }

    fileprivate enum Claim {
        case local(SpentApprovals)
        case phone(PhoneCacheOffer, Int64?) // Already consumed and measured before revalidation.
    }

    fileprivate static func perform(_ approval: CacheApproval, root: URL, now: Date, activity: CacheActivity,
                                    ledger: CacheLedger, claim: Claim, free: (URL) -> Int64?,
                                    mover: ResultCleanup.Mover, check: () -> ResultCleanup.Held?,
                                    readVolume: CacheReceipt.VolumeReader? = nil,
                                    clock: () -> Date = Date.init,
                                    restoreIO: ResultCleanup.RestoreIO = .exclusive,
                                    report: ([PhoneCacheOffer.Recovery]) -> Void = { _ in }) -> Result<CacheReceipt, ResultCleanup.Held> {
        guard approval.valid(at: now) else { return .failure(.expired) }
        guard let record = try? ledger.read() else { return .failure(.unreadable) }
        // A record that cannot be written stops the run before anything moves.
        guard (try? ledger.update { _ in }) != nil else { return .failure(.unreadable) }
        guard let realRoot = BuildCaches.realRoot(root) else { return .failure(.gone) }
        let cache: BuildCache
        switch claim {
        case .local:
            guard let found = BuildCaches.discover(in: root).first(where: { $0.id == approval.cache }) else { return .failure(.gone) }
            cache = found
        case let .phone(offer, _):
            let shown = offer.cache
            if let held = check() { return .failure(held) }
            // A multi-folder cache ID includes the count, not every path. Match the entire offer.
            guard BuildCaches.inside(shown.home, root: realRoot.path),
                  shown.folders.allSatisfy({ BuildCaches.inside($0, root: realRoot.path) }),
                  BuildCaches.marks(shown).allSatisfy({
                      BuildCaches.inside($0, root: realRoot.path, last: false) && BuildCaches.regularFile($0)
                  }),
                  BuildCaches.discover(in: URL(fileURLWithPath: shown.home), depth: 0).contains(shown)
            else { return .failure(.changed) }
            cache = shown
        }
        guard Set(cache.folders) == Set(approval.files.keys) else { return .failure(.changed) }
        let candidate = BuildCaches.classify([cache], now: now, activity: activity, record: record)[0]
        if case let .keep(why) = candidate.status { return .failure(.notReady(why.map(\.asResultReason))) }
        let before: Int64?
        switch claim {
        case let .local(spent):
            guard spent.spend(approval.id) else { return .failure(.alreadyUsed) }
            before = free(URL(fileURLWithPath: cache.home))
        case let .phone(_, measured):
            before = measured
        }
        var moved: [ResultReceipt.Moved] = []
        func undo(_ held: ResultCleanup.Held, uncertain: String? = nil) -> Result<CacheReceipt, ResultCleanup.Held> {
            guard case let .phone(offer, _) = claim else {
                let left = ResultCleanup.restore(moved)
                return .failure(left.isEmpty ? held : .incomplete(held, left))
            }
            // If the mover lost its destination, stop writes until the unknown effect is reconciled.
            let left = uncertain == nil ? ResultCleanup.restore(moved, using: restoreIO, allowed: offer.canRestore) : []
            report(cache.folders.map { path in
                guard let item = moved.first(where: { $0.original == path }) else {
                    return .init(original: path, move: nil, state: path == uncertain ? .unknown(nil) : .notMoved)
                }
                let why = left.first(where: { $0.item == item })?.why
                let state: PhoneCacheOffer.Recovery.State
                if uncertain == nil && why == nil {
                    state = .restored
                } else if restoreIO.probe(item.trashed, item.fingerprint) != .matching {
                    state = .unknown(why)
                } else if let why {
                    state = .pending(why)
                } else {
                    state = .moved
                }
                return .init(original: path, move: item, state: state)
            })
            return .failure(left.isEmpty ? held : .incomplete(held, left))
        }
        var pairs: [(CacheReceipt.Reading?, CacheReceipt.Reading?)] = []
        for folder in cache.folders {
            let url = URL(fileURLWithPath: folder)
            if readVolume != nil {
                if let held = check() { return undo(held) }
                guard BuildCaches.inside(folder, root: realRoot.path) else { return undo(.changed) }
            }
            let prior = readVolume?(folder)
            // Again just before it moves: still inside the chosen folder with no link on the way.
            guard BuildCaches.inside(folder, root: realRoot.path) else { return undo(.changed) }
            guard let expected = approval.files[folder], ResultBundles.describe(url).fingerprint == expected else { return undo(.changed) }
            if let held = check() { return undo(held) }
            guard let to = try? mover(url) else {
                if case let .phone(offer, _) = claim,
                   !offer.canRestore(folder) || restoreIO.probe(folder, expected) != .matching {
                    return undo(.moveFailed, uncertain: folder)
                }
                return undo(.moveFailed)
            }
            moved.append(.init(original: folder, trashed: to.path, fingerprint: expected))
            guard restoreIO.probe(to.path, expected) == .matching else { return undo(.changed) }
            if let readVolume {
                pairs.append((prior, check() == nil ? readVolume(to.path) : nil))
            }
        }
        let receipt = CacheReceipt(cache: cache.id, planned: cache.folders, moved: moved, allocated: cache.allocated,
                                   regenerated: candidate.regenerated, freeBefore: before,
                                   freeAfter: readVolume == nil ? free(URL(fileURLWithPath: cache.home)) : nil, at: now)
            .recordingVolumes(offer: approval.id, pairs: pairs)
        // Every folder is away and was seen where it landed: the move is done now, if the receipt is written with it.
        let finished = clock()
        // Unrecorded, a move would be counted again later: put it back instead.
        do {
            try ledger.update { r in
                if case let .phone(offer, _) = claim {
                    try offer.saveMove(receipt, in: &r)
                    r.recordMoveTime(offer: offer.id, proposed: offer.proposed, finished: finished)
                }
                r.cleaned += zip(cache.folders, cache.items).map { .init(folder: $0, allocated: $1.allocated, at: now) }
            }
        } catch { return undo(.unreadable) }
        return .success(receipt)
    }
}

extension CacheCandidate.Reason {
    /// The same refusal as a result-bundle reason, so one message list serves both.
    var asResultReason: ResultCandidate.Reason {
        switch self {
        case .recentlyChanged: .recentlyChanged
        case .openFiles, .activeWork: .running
        case .unchecked: .referencesUnchecked
        case .shared: .shared
        case .uniqueSource: .onlyCopy
        case .holdsResults: .unexpectedKind
        case .confirmedActivity: .running
        }
    }
}
