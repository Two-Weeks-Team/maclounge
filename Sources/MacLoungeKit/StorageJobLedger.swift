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

    /// The jobs as saved, without runs whose process is gone. Reading takes no lock: a save replaces the file whole.
    public func read() -> StorageJobs {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var jobs = (try? Data(contentsOf: url)).flatMap { try? decoder.decode(StorageJobs.self, from: $0) } ?? StorageJobs()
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
        var jobs = read()
        let result = try body(&jobs)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(jobs).write(to: url, options: .atomic)
        return result
    }
}
