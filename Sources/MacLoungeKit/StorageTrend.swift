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

    /// Why the readings kept now started afresh, if they did.
    public enum Reset: String, Codable, Sendable { case volume, gap, clock, cleanup }

    public private(set) var volume: String?
    public private(set) var reset: Reset?
    var points: [Point] = []

    public init() {}

    public mutating func add(_ sample: StorageSample) {
        if volume != sample.volume {
            // Another volume, read or not: nothing from the old one says anything about this one.
            volume = sample.volume
            points = []
            reset = .volume
        }
        guard let free = sample.free else { return }
        if let last = points.last {
            let why: Reset? = sample.now < last.now ? .clock : sample.now - last.now > Self.longestGap ? .gap
                : free >= last.free + Self.cleanup ? .cleanup : nil
            if let why {
                points = []
                reset = why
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

    /// Free space about `age` ago in this stretch (the reading nearest to it, within one bucket), and how long ago that was.
    public func earlier(_ age: TimeInterval, now: TimeInterval) -> (free: UInt64, age: TimeInterval)? {
        guard let point = points.min(by: { abs(now - $0.now - age) < abs(now - $1.now - age) }),
              abs(now - point.now - age) <= Self.bucket, point.now < now else { return nil }
        return (point.free, now - point.now)
    }

    /// How long ago the oldest reading kept was taken.
    public func span(now: TimeInterval) -> TimeInterval? { points.first.map { now - $0.now } }

    /// What a forecast rests on: the window it was judged over and how many 5-minute medians it had.
    public func basis(now: TimeInterval) -> (window: TimeInterval, medians: Int)? {
        for window in Self.windows where rate(window: window, now: now) != nil {
            return (window, medians(window: window, now: now).count)
        }
        return nil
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

    /// A job with no past run, checked only against the need stated for it.
    public static let firstRun = StorageJobKey(project: "", tool: "")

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


/// The answer to "how is the disk doing?", asked at any moment: what is free now and an hour ago, the person's own
/// goal, how fast it is going and when it would run out, and what the next job leaves. Each part says when it cannot
/// be worked out, and why, instead of guessing.
public struct StorageAnswer: Equatable, Sendable {
    /// Why the next job's room cannot be worked out.
    public enum NextUnknown: Equatable, Sendable {
        /// No reading of free space now.
        case noReading
        /// The job record could not be read, so what runs is unknown.
        case ledgerUnreadable
        /// A job runs with nothing known about how much it will use.
        case runningUnknown
        /// No finished run of this job and no need stated.
        case noHistory
        /// A need was typed but could not be read as an amount: no judgement is made from it.
        case invalidNeed
        /// A need was typed with a comma that may group thousands or mark decimals.
        case ambiguousNeed
        /// A new job with no need typed yet.
        case needToType
    }

    public let free: UInt64?
    public let total: UInt64?
    public let earlier: UInt64?
    public let earlierAge: TimeInterval?
    public let target: UInt64?
    /// Unknown whenever there is no reading now: an earlier trend is not carried over a missing reading or a change of volume.
    public let outlook: StorageTrend.Outlook
    public let window: TimeInterval?
    public let medians: Int?
    /// Why the readings kept started afresh, and how far back they go.
    public let reset: StorageTrend.Reset?
    public let span: TimeInterval?
    /// What jobs under way still expect to use; nil when none runs.
    public let reserved: UInt64?
    public let runningUnknown: Bool
    public let ledgerRead: Bool
    /// The next job asked about, judged against what is free; nil when none was named.
    public let next: StorageJobs.Check?
    public let nextUnknown: NextUnknown?
    public let stated: UInt64?

    public static func make(trend: StorageTrend, now: TimeInterval, free: UInt64?, total: UInt64?, target: UInt64?,
                            jobs: StorageJobs?, next: StorageJobKey? = nil, stated: UInt64? = nil, statedInvalid: Bool = false, statedAmbiguous: Bool = false,
                            volume: String? = nil, reserve: UInt64 = StoragePolicy().jobReserve) -> StorageAnswer {
        // Readings of another volume, or none now, give no rate for this one.
        let sameVolume = volume == nil || trend.volume == volume
        let usable = free != nil && sameVolume
        let before = usable ? trend.earlier(3600, now: now) : nil
        let basis = usable ? trend.basis(now: now) : nil
        var check: StorageJobs.Check?
        var why: NextUnknown?
        if let next {
            if statedAmbiguous { why = .ambiguousNeed }
            else if statedInvalid { why = .invalidNeed }
            else if next == .firstRun && stated == nil { why = .needToType }
            else if free == nil { why = .noReading }
            else if jobs == nil { why = .ledgerUnreadable }
            else if jobs!.runningUnknown { why = .runningUnknown }
            if why == nil, let jobs, let free {
                check = jobs.check(next, stated: stated, free: free, reserve: reserve)
                if check == .unknown { why = .noHistory }
            } else { check = .unknown }
        }
        let running = jobs.map { !$0.running.isEmpty } ?? false
        return StorageAnswer(free: free, total: total, earlier: before?.free, earlierAge: before?.age, target: target,
                             outlook: usable ? trend.outlook(now: now) : .unknown, window: basis?.window, medians: basis?.medians,
                             reset: sameVolume ? trend.reset : .volume, span: usable ? trend.span(now: now) : nil,
                             reserved: running ? jobs?.reserved : nil, runningUnknown: jobs?.runningUnknown ?? false,
                             ledgerRead: jobs != nil, next: check, nextUnknown: why, stated: stated)
    }

    static func gb(_ n: UInt64) -> String { String(format: "%.2fGB", Double(n) / 1e9) }
    static func gb(_ n: Double) -> String { String(format: "%.2fGB", n / 1e9) }

    /// Why there is nothing from an hour ago, or no rate, while there is a reading now.
    func shortHistory(_ k: Bool) -> String {
        func t(_ ko: String, _ en: String) -> String { k ? ko : en }
        let since = span.map { t(" (가장 오래된 측정 \(Int($0 / 60))분 전)", " (oldest reading \(Int($0 / 60)) min ago)") } ?? ""
        switch reset {
        case .volume?: return t("볼륨이 바뀐 뒤 측정이 짧음", "Readings since the volume changed are short") + since
        case .gap?: return t("측정이 15분 넘게 끊긴 뒤 측정이 짧음", "Readings since a gap of over 15 min are short") + since
        case .clock?: return t("시계가 되돌아간 뒤 측정이 짧음", "Readings since the clock went back are short") + since
        case .cleanup?: return t("정리로 여유가 늘어난 뒤 측정이 짧음", "Readings since a cleanup are short") + since
        case nil: return (span == nil ? t("이전 측정이 없음", "No earlier readings") : t("측정 기록이 짧음", "Readings are short")) + since
        }
    }

    /// Plain lines, each with its figures and what they rest on.
    public func lines(korean k: Bool) -> [String] {
        func t(_ ko: String, _ en: String) -> String { k ? ko : en }
        var out: [String] = []
        if let free {
            let share = total.map { $0 > 0 ? String(format: " (%.1f%%)", Double(free) / Double($0) * 100) : "" } ?? ""
            out.append(t("지금 여유 ", "Free now ") + Self.gb(free) + share)
        } else {
            out.append(t("지금 여유: 측정 없음", "Free now: no reading"))
        }
        if let free, let earlier, let age = earlierAge {
            let minutes = Int((age / 60).rounded())
            let change = Int64(free) - Int64(earlier)
            out.append(t("\(minutes)분 전 ", "\(minutes) min ago ") + Self.gb(earlier) + " → "
                       + (change < 0 ? t("감소 ", "down ") : t("증가 ", "up ")) + Self.gb(UInt64(abs(change))))
        } else if free == nil {
            out.append(t("현재 측정이 없어 1시간 전과 비교할 수 없음", "No reading now to compare with an hour ago"))
        } else {
            out.append(shortHistory(k) + t(" · 1시간 전과 비교할 수 없음", " · cannot compare with an hour ago"))
        }
        if let target {
            if let free {
                out.append(free < target ? t("목표 ", "Goal ") + Self.gb(target) + t("까지 ", ": ") + Self.gb(target - free) + t(" 부족", " short")
                                         : t("목표 ", "Goal ") + Self.gb(target) + t("보다 ", ": ") + Self.gb(free - target) + t(" 많음", " above"))
            } else {
                out.append(t("목표 ", "Goal ") + Self.gb(target) + t(" · 현재 측정이 없어 비교할 수 없음", " · no reading now to compare"))
            }
        } else {
            out.append(t("개인 목표 없음", "No goal set"))
        }
        let basis = window.map { w in
            t("최근 \(Int(w / 3600))시간, 5분 중앙값 \(medians ?? 0)개 기준", "over the last \(Int(w / 3600)) h, \(medians ?? 0) five-minute medians")
        } ?? ""
        switch outlook {
        case .unknown where free == nil:
            out.append(t("현재 측정이 없어 감소율과 소진 시각을 알리지 않음", "No reading now: no rate or time to run out"))
        case .unknown:
            out.append(shortHistory(k) + t(" · 감소율과 소진 시간은 미상", " · rate and time to run out unknown"))
        case .steady: out.append(t("줄지 않음 · ", "Not shrinking · ") + basis)
        case let .dropping(perHour):
            out.append(t("시간당 ", "Down ") + Self.gb(perHour) + t(" 감소 중이지만 구간이 서로 달라 소진 시간은 미상 · ", " an hour, but the windows disagree: no time · ") + basis)
        case let .runsOut(seconds, perHour, _) where seconds > 7 * 24 * 3600:
            // A slope so slight that small ups and downs leave it: no time that far out is worth stating.
            out.append(t("시간당 ", "Down ") + Self.gb(perHour) + t(" 감소 · 이대로면 1주 안에는 소진되지 않음 · ", " an hour · does not run out within a week · ") + basis)
        case let .runsOut(seconds, perHour, _):
            out.append(t("시간당 ", "Down ") + Self.gb(perHour) + t(" 감소 · 이대로면 약 ", " an hour · at this rate it runs out in about ")
                       + String(format: "%.1f", seconds / 3600) + t("시간 뒤 소진 · ", " h · ") + basis)
        }
        if let reserved {
            out.append(runningUnknown ? t("진행 중 작업 중 필요량을 모르는 작업이 있음", "A running job's need is unknown")
                                      : t("진행 중 작업이 더 쓸 것으로 예상: ", "Running jobs still expect: ") + Self.gb(reserved))
        }
        let said = stated.map { t(" (명시한 필요량 ", " (stated need ") + Self.gb($0) + ")" } ?? ""
        switch nextUnknown {
        case .noReading?: out.append(t("현재 여유 측정이 없어 다음 작업 여유는 미상", "No reading now: room for the next job unknown") + said)
        case .ledgerUnreadable?: out.append(t("작업 기록을 읽을 수 없어 진행 중 작업을 몰라 다음 작업 여유는 미상", "The job record cannot be read: room for the next job unknown") + said)
        case .runningUnknown?: out.append(t("필요량을 모르는 작업이 진행 중이라 다음 작업 여유는 미상", "A job of unknown need is running: room for the next job unknown") + said)
        case .noHistory?: out.append(t("다음 작업은 이력과 명시한 필요량이 없어 미상", "Next job: no history or stated need, unknown"))
        case .ambiguousNeed?: out.append(t("필요량의 쉼표를 천 단위로 볼지 소수점으로 볼지 알 수 없어 판단을 보류함 (1000GB나 1TB처럼 적어 주세요)", "The comma in the need is unclear: no judgement (write 1000GB or 1TB)"))
        case .needToType?: out.append(t("새 작업은 필요량을 입력해야 여유를 판단할 수 있음", "Type the new job's need to check its room"))
        case .invalidNeed?: out.append(t("필요량 입력을 해석할 수 없어 다음 작업 여유를 판단하지 않음 (예: 80, 80GB, 1.5TB)", "The need typed cannot be read: no judgement of room (e.g. 80, 80GB, 1.5TB)"))
        case nil: break
        }
        switch next {
        case let .fits(need)?:
            out.append(t("다음 작업 예상 필요 ", "Next job needs about ") + Self.gb(need) + t(" (예비 포함) · 끝난 뒤 여유 약 ", " (with reserve) · leaves about ")
                       + Self.gb(UInt64(clamping: Int64(free ?? 0) - Int64(need))))
        case let .short(need)?:
            out.append(t("다음 작업 예상 필요 ", "Next job needs about ") + Self.gb(need) + t(" (예비 포함) · ", " (with reserve) · ")
                       + Self.gb(UInt64(clamping: Int64(need) - Int64(free ?? 0))) + t(" 부족할 수 있음", " may be missing"))
        default: break
        }
        return out
    }
}
