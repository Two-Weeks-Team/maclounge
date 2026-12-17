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
        var jobs: StorageJobs
        do {
            jobs = try decoder.decode(StorageJobs.self, from: data)
        } catch {
            throw Unreadable(url: url, reason: "not a jobs file this version reads")
        }
        jobs.prune(alive: Self.alive)
        return jobs
    }

    /// Reads, changes and saves the jobs while holding the lock.
    public func update<T>(_ body: (inout StorageJobs) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileLocking) }
        defer { flock(fd, LOCK_UN) }
        // A file that cannot be read stops here, before anything is written over it.
        var jobs = try read()
        let result = try body(&jobs)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(jobs).write(to: url, options: .atomic)
        return result
    }
}
