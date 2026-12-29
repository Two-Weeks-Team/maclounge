import Darwin
import Foundation

/// The jobs file the Mac app and the tools that start jobs share. Each change is made under a lock and saved whole, so
/// two tools starting at once both see the other's reservation.
public struct StorageJobLedger: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// MACLOUNGE_JOB_LEDGER when set, else next to the Mac app's other files.
    public static var standard: StorageJobLedger {
        if let path = ProcessInfo.processInfo.environment["MACLOUNGE_JOB_LEDGER"], !path.isEmpty {
            return StorageJobLedger(url: URL(fileURLWithPath: path))
        }
        return StorageJobLedger(url: DurableFile.applicationSupport("StorageJobs.json", folder: "org.maclounge.mac").url)
    }

    /// Whether a process is still there.
    public static func alive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// The file is there but cannot be read as jobs: cut short, another format, or not readable. It is left as it is.
    public struct Unreadable: Error, CustomStringConvertible {
        public let url: URL
        public let reason: String
        public var description: String { "the jobs file at \(url.path) cannot be read (\(reason)); it was left unchanged" }
    }

    /// The jobs as saved, without runs whose process is gone; none when nothing was saved yet. Reading takes no lock: a
    /// save replaces the file whole.
    public func read() throws -> StorageJobs {
        var jobs = try recorded()
        jobs.prune(alive: Self.alive)
        return jobs
    }

    /// No liveness probe or write. Stale reservations can only suppress advice.
    public func recorded() throws -> StorageJobs {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return StorageJobs()
        } catch {
            throw Unreadable(url: url, reason: "\(error.localizedDescription)")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let jobs: StorageJobs
        do {
            jobs = try decoder.decode(StorageJobs.self, from: data)
        } catch {
            throw Unreadable(url: url, reason: "not a jobs file this version reads")
        }
        return jobs
    }

    static let topKeys: Set<String> = ["version", "done", "running", "abandoned"]
    static let runKeys: Set<String> = ["id", "key", "start", "lowest", "end", "after", "allocated", "expected", "pid",
                                       "forced", "every", "exitCode", "startedAt", "endedAt"]
    static let jobKeys: Set<String> = ["project", "tool", "version", "os", "model", "isolation", "capture", "path"]

    /// Why this version must not write the file over: another format version, or fields it does not know and would
    /// drop. Nil when it may.
    static func unsupported(_ data: Data) -> String? {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let version = top["version"], (version as? Int) != StorageJobs.format { return "format version \(version)" }
        if let extra = Set(top.keys).subtracting(topKeys).sorted().first { return "unknown field \(extra)" }
        for list in ["done", "running", "abandoned"] {
            for case let run as [String: Any] in top[list] as? [Any] ?? [] {
                if let extra = Set(run.keys).subtracting(runKeys).sorted().first { return "unknown field \(list).\(extra)" }
                if let key = run["key"] as? [String: Any], let extra = Set(key.keys).subtracting(jobKeys).sorted().first {
                    return "unknown field \(list).key.\(extra)"
                }
            }
        }
        return nil
    }

    /// Reads, changes and saves the jobs while holding the lock. Nothing is written when nothing changed, so a check
    /// or a refused job leaves the file byte for byte as it was. A file this version would lose fields of is never
    /// written over: the change stops with `Unreadable`.
    public func update<T>(_ body: (inout StorageJobs) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileLocking) }
        defer { flock(fd, LOCK_UN) }
        // A file that cannot be read stops here, before anything is written over it.
        var jobs = try read()
        let before = jobs
        let result = try body(&jobs)
        guard jobs != before else { return result }
        if let data = try? Data(contentsOf: url), let why = Self.unsupported(data) {
            throw Unreadable(url: url, reason: why + "; this version would drop it")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(jobs).write(to: url, options: .atomic)
        return result
    }
}
