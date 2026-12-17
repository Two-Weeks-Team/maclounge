import Foundation

/// How fast free space on one volume is going, from readings kept in 5-minute medians. A forecast is made only when the
/// readings are dense and agree: the last hour and the last day, where each is long enough, shrink the same way, and
/// so do both halves of each. Two readings alone never set a time.
public struct StorageTrend: Codable, Equatable, Sendable {
    public static let bucket: TimeInterval = 300
    public static let windows: [TimeInterval] = [3600, 24 * 3600]
    /// A window counts once readings cover this much of it and span at least `minimumSpan`.
    public static let coverage = 0.8
    public static let minimumSpan: TimeInterval = 1800
    /// A gap this long, the clock going back, another volume, or free space jumping up by this much (a cleanup) starts
    /// a new stretch: the readings before it say nothing about the rate after it.
    public static let longestGap: TimeInterval = 900
    public static let cleanup: UInt64 = 1_000_000_000

    public enum Outlook: Equatable, Sendable {
        /// Not enough readings, or too sparse, to say.
        case unknown
        /// Not shrinking.
        case steady
        /// Shrinking in the last hour, but the windows disagree: no time is given.
        case dropping(bytesPerHour: Double)
        /// Free space at this rate runs out in `seconds`, judged over `window`.
        case runsOut(seconds: TimeInterval, bytesPerHour: Double, window: TimeInterval)
    }

    struct Point: Codable, Equatable, Sendable {
        let now: TimeInterval
        let free: UInt64
    }

    public private(set) var volume: String?
    var points: [Point] = []

    public init() {}

    public mutating func add(_ sample: StorageSample) {
        guard let free = sample.free else { return }
        if volume != sample.volume {
            volume = sample.volume
            points = []
        }
        if let last = points.last {
            if sample.now < last.now || sample.now - last.now > Self.longestGap || free >= last.free + Self.cleanup {
                points = []
            }
        }
        points.append(Point(now: sample.now, free: free))
        let keep = sample.now - Self.windows.max()!
        if let first = points.firstIndex(where: { $0.now >= keep }), first > 0 { points.removeFirst(first) }
    }

    public func outlook(now: TimeInterval) -> Outlook {
        guard let free = points.last?.free else { return .unknown }
        let slopes = Self.windows.compactMap { window in rate(window: window, now: now).map { (window, $0) } }
        guard let (window, perSecond) = slopes.first else { return .unknown }
        let shrinking = slopes.map { $0.1 < 0 }
        if shrinking.allSatisfy({ !$0 }) { return .steady }
        let perHour = -perSecond * 3600
        guard shrinking.allSatisfy({ $0 }), halvesShrink(window: window, now: now) else {
            return perSecond < 0 ? .dropping(bytesPerHour: perHour) : .steady
        }
        return .runsOut(seconds: Double(free) / -perSecond, bytesPerHour: perHour, window: window)
    }

    /// The 5-minute medians in the window, oldest first.
    func medians(window: TimeInterval, now: TimeInterval) -> [(TimeInterval, Double)] {
        var groups: [Int: [UInt64]] = [:]
        for point in points where point.now > now - window && point.now <= now {
            groups[Int((point.now / Self.bucket).rounded(.down)), default: []].append(point.free)
        }
        return groups.keys.sorted().map { key in
            let values = groups[key]!.sorted()
            let middle = values.count / 2
            let median = values.count % 2 == 1
                ? Double(values[middle]) : (Double(values[middle - 1]) + Double(values[middle])) / 2
            return (Double(key) * Self.bucket, median)
        }
    }

    /// Bytes per second over the window (negative when shrinking), or nil when the window is too thin to say.
    func rate(window: TimeInterval, now: TimeInterval) -> Double? {
        let series = medians(window: window, now: now)
        guard let first = series.first, let last = series.last, last.0 - first.0 >= Self.minimumSpan - Self.bucket,
              Double(series.count) >= Self.coverage * window / Self.bucket else { return nil }
        return Self.theilSen(series)
    }

    private func halvesShrink(window: TimeInterval, now: TimeInterval) -> Bool {
        let series = medians(window: window, now: now)
        let half = series.count / 2
        guard half >= 2 else { return false }
        return [Array(series[..<half]), Array(series[half...])].allSatisfy { (Self.theilSen($0) ?? 0) < 0 }
    }

    /// The median of the slopes between every pair of points: a short spike or dip moves it little.
    static func theilSen(_ series: [(TimeInterval, Double)]) -> Double? {
        var slopes: [Double] = []
        for i in series.indices {
            for j in series.indices where j > i && series[j].0 > series[i].0 {
                slopes.append((series[j].1 - series[i].1) / (series[j].0 - series[i].0))
            }
        }
        guard !slopes.isEmpty else { return nil }
        slopes.sort()
        let middle = slopes.count / 2
        return slopes.count % 2 == 1 ? slopes[middle] : (slopes[middle - 1] + slopes[middle]) / 2
    }
}

/// The conditions a job's disk use is compared under: the same project with the same tool, version and settings.
public struct StorageJobKey: Codable, Hashable, Sendable {
    public var project, tool, version, os, model, isolation, capture, path: String

    public init(project: String, tool: String, version: String = "", os: String = "", model: String = "",
                isolation: String = "", capture: String = "", path: String = "") {
        (self.project, self.tool, self.version, self.os) = (project, tool, version, os)
        (self.model, self.isolation, self.capture, self.path) = (model, isolation, capture, path)
    }
}

/// One run of a job: free space when it started, the lowest seen while it ran, when it ended and after cleanup.
public struct StorageJobRun: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let key: StorageJobKey
    public let start: UInt64
    public internal(set) var lowest: UInt64
    public internal(set) var end: UInt64?
    public internal(set) var after: UInt64?
    /// What the job's own folders grew by, when the job reports it.
    public internal(set) var allocated: UInt64?
    /// What was expected when it started, kept so that runs going at once are not counted twice.
    public let expected: UInt64?
    /// The process that runs it, so a run whose process is gone is not counted as still running.
    public var pid: Int32?
    /// Started although the check said it may not fit or nothing was known.
    public var forced = false
    /// How often free space was read while it ran; a shorter dip than this can be missed.
    public var every: TimeInterval?
    public var exitCode: Int32?
    public var startedAt: Date?
    public internal(set) var endedAt: Date?

    /// The most it used: the drop from start to its lowest, or what its folders grew by, whichever is more.
    public var peak: UInt64 { max(start - min(lowest, start), allocated ?? 0) }
}

/// Past and running jobs, to tell before a job starts whether it will fit.
public struct StorageJobs: Codable, Equatable, Sendable {
    public static let recent = 10

    public enum Check: Equatable, Sendable {
        /// It should fit: `need` is its expected peak plus the reserve plus what running jobs still expect.
        case fits(need: UInt64)
        /// It may not fit in what is free.
        case short(need: UInt64)
        /// No past run and no stated need: nothing to go on.
        case unknown

        /// For tools that start jobs: 0 go ahead, 3 may not fit, 4 unknown.
        public var exitCode: Int32 {
            switch self {
            case .fits: 0
            case .short: 3
            case .unknown: 4
            }
        }
    }

    /// The format this version writes; a file with another is read but never written over.
    public static let format = 1
    public private(set) var version = StorageJobs.format
    public private(set) var done: [StorageJobRun] = []
    public private(set) var running: [StorageJobRun] = []
    /// Runs whose process went away before they ended. They are not used to expect anything.
    public private(set) var abandoned: [StorageJobRun] = []

    public init() {}

    private enum CodingKeys: String, CodingKey { case version, done, running, abandoned }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.format
        done = try container.decode([StorageJobRun].self, forKey: .done)
        running = try container.decode([StorageJobRun].self, forKey: .running)
        abandoned = try container.decodeIfPresent([StorageJobRun].self, forKey: .abandoned) ?? []
    }

    /// The expected peak: the most of the last ten finished runs under the same conditions and what was stated. Only a
    /// run that succeeded sets it: a run that failed early may have used nothing, so failed runs alone leave it unknown.
    /// Once a run succeeded, a failed run that used more still counts, since it shows what the job can take.
    public func expected(_ key: StorageJobKey, stated: UInt64? = nil) -> UInt64? {
        let recent = done.filter { $0.key == key && $0.end != nil }.suffix(Self.recent)
        let succeeded = recent.contains { $0.exitCode == nil || $0.exitCode == 0 }
        let peaks = succeeded ? recent.map(\.peak) : []
        return (peaks + [stated].compactMap { $0 }).max()
    }

    /// What running jobs still expect to use beyond what they already have. Jobs on one volume share its free space,
    /// so a drop seen by several of them is counted once: from the free space when the first of them started down to the
    /// lowest any of them saw.
    public var reserved: UInt64 {
        let expected = running.reduce(0) { $0 + ($1.expected ?? 0) }
        guard let first = running.min(by: { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }),
              let lowest = running.map(\.lowest).min() else { return expected }
        let used = first.start - min(lowest, first.start)
        return expected - min(used, expected)
    }

    /// A job is running with nothing known about how much it will use.
    public var runningUnknown: Bool { running.contains { $0.expected == nil } }

    /// Whether a job would fit in `free` with `reserve` to spare. While a job runs with nothing known about it, what
    /// is left for another is unknown too, not everything that is free.
    public func check(_ key: StorageJobKey, stated: UInt64? = nil, free: UInt64, reserve: UInt64) -> Check {
        guard !runningUnknown, let peak = expected(key, stated: stated) else { return .unknown }
        let need = peak + reserve + reserved
        return need >= free ? .short(need: need) : .fits(need: need)
    }

    @discardableResult
    public mutating func start(_ key: StorageJobKey, free: UInt64, stated: UInt64? = nil, pid: Int32? = nil,
                               forced: Bool = false, every: TimeInterval? = nil, date: Date = Date()) -> UUID {
        var run = StorageJobRun(id: UUID(), key: key, start: free, lowest: free, expected: expected(key, stated: stated))
        run.pid = pid
        run.forced = forced
        run.every = every
        run.startedAt = date
        running.append(run)
        return run.id
    }

    /// A reading while jobs run: each keeps the lowest free space it saw.
    public mutating func observe(free: UInt64) {
        for i in running.indices { running[i].lowest = min(running[i].lowest, free) }
    }

    /// A reading for one run only, from the tool that runs it.
    public mutating func observe(_ id: UUID, free: UInt64) {
        guard let i = running.firstIndex(where: { $0.id == id }) else { return }
        running[i].lowest = min(running[i].lowest, free)
    }

    public mutating func end(_ id: UUID, free: UInt64, allocated: UInt64? = nil, exitCode: Int32? = nil, date: Date = Date()) {
        guard let i = running.firstIndex(where: { $0.id == id }) else { return }
        var run = running.remove(at: i)
        run.lowest = min(run.lowest, free)
        run.end = free
        run.allocated = allocated
        run.exitCode = exitCode
        run.endedAt = date
        done.append(run)
        if done.count > 200 { done.removeFirst(done.count - 200) }
    }

    /// Free space once the job's leftovers were cleaned up.
    public mutating func cleaned(_ id: UUID, free: UInt64) {
        guard let i = done.lastIndex(where: { $0.id == id }) else { return }
        done[i].after = free
    }

    /// Runs whose process is gone stop counting as running; they are kept apart, not as finished runs.
    public mutating func prune(alive: (Int32) -> Bool) {
        let gone = running.filter { run in run.pid.map { !alive($0) } ?? false }
        guard !gone.isEmpty else { return }
        running.removeAll { run in gone.contains { $0.id == run.id } }
        abandoned.append(contentsOf: gone)
        if abandoned.count > 50 { abandoned.removeFirst(abandoned.count - 50) }
    }
}
