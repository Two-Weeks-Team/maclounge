import Foundation

/// How close the Mac's own disk is to running out, from lowest to highest.
public enum StorageStage: Int, Codable, Comparable, Sendable, CaseIterable {
    case clear, attention, caution, warning, urgent

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Why a stage was reached. Every reason that holds is kept, not only the highest.
public enum StorageReason: Codable, Hashable, Sendable {
    /// Below the user's own target (bytes short of it).
    case belowTarget(short: UInt64)
    /// Free space at or under a share of the volume.
    case ratio(stage: StorageStage, limit: Double)
    /// The user's alert level held long enough (the existing `StorageWatch`).
    case absolute(threshold: UInt64)
    /// A trustworthy forecast runs out within this many hours.
    case runsOut(hours: Double)
    /// The next planned job may need this much, at or above what is free.
    case jobNeeds(bytes: UInt64)
    /// The next planned job has no history and no stated need.
    case jobUnknown

    var stage: StorageStage {
        switch self {
        case .belowTarget: .attention
        case let .ratio(stage, _): stage
        case .absolute: .warning
        case .runsOut: .warning
        case .jobNeeds: .urgent
        case .jobUnknown: .attention
        }
    }
}

/// The starting policy. Each value can be changed; the version goes with every judgement it made.
public struct StoragePolicy: Codable, Equatable, Sendable {
    public var version = 2
    /// Free share that starts a local investigation in the combined disk policy.
    public static let quiet = 0.30
    public var attention = 0.15
    public var caution = 0.10
    public var warning = 0.05
    public var urgent = 0.02
    /// The user's own goal for free space, if they set one. Not a default for other Macs.
    public var target: UInt64?
    /// A forecast this short raises at least a warning.
    public var runsOutWithin: TimeInterval = 24 * 3600
    /// Caution is shown once it held this long.
    public var cautionHold: TimeInterval = 120
    /// A ratio warning is confirmed by two valid readings this close together.
    public var confirmWithin: TimeInterval = 5
    /// A ratio stage comes down only once free space is this far above its line for `recoveryHold`.
    public var recoveryMargin = 0.01
    public var recoveryHold: TimeInterval = 120
    /// Kept free beyond what a job is expected to need.
    public var jobReserve: UInt64 = 10_000_000_000

    public init(target: UInt64? = nil) { self.target = target }

    func line(_ stage: StorageStage) -> Double? {
        switch stage {
        case .attention: attention
        case .caution: caution
        case .warning: warning
        case .urgent: urgent
        case .clear: nil
        }
    }
}

/// One reading of the volume the home folder is on, total and free taken together.
public struct StorageSample: Codable, Equatable, Sendable {
    public let volume: String
    public let total: UInt64?
    public let free: UInt64?
    /// Seconds on a clock that does not jump (uptime); wall time is kept apart for the record.
    public let now: TimeInterval
    public let date: Date

    public init(volume: String, total: UInt64?, free: UInt64?, now: TimeInterval, date: Date = Date()) {
        self.volume = volume
        self.total = total
        self.free = free
        self.now = now
        self.date = date
    }

    /// The free share, compared before any rounding. None when the total is missing or zero.
    public var ratio: Double? {
        guard let total, total > 0, let free else { return nil }
        return Double(free) / Double(total)
    }
}

/// What the Mac tells the user once, for one stretch of pressure on one volume, at one stage.
public struct StorageAlert: Codable, Equatable, Sendable {
    public let episode: UUID
    public let volume: String
    public let stage: StorageStage
    public let reasons: [StorageReason]
    public let policy: Int
    public let free: UInt64
    public let total: UInt64?
    public let date: Date

    public init(episode: UUID, volume: String, stage: StorageStage, reasons: [StorageReason], policy: Int,
                free: UInt64, total: UInt64?, date: Date) {
        self.episode = episode
        self.volume = volume
        self.stage = stage
        self.reasons = reasons
        self.policy = policy
        self.free = free
        self.total = total
        self.date = date
    }
}

extension StorageAlert {
    // In v3 the first question covers 90%, the absolute watch and the forecast.
    // A confirmed 5% ratio or an urgent stage still has its own escalation.
    public var cueStage: StorageStage {
        guard policy == 3, stage == .warning else { return stage }
        for case .ratio(let level, _) in reasons where level >= .warning { return stage }
        return .caution
    }

    public var cueID: UUID { Self.cueID(episode: episode, stage: cueStage) }

    /// The cues of the stages above this one in the same episode: one already announced means this lower stage
    /// is the episode easing off, which updates the card and brings no visit.
    public var higherCueIDs: [UUID] {
        StorageStage.allCases.filter { $0 > cueStage }.map { Self.cueID(episode: episode, stage: $0) }
    }

    public static func cueID(episode: UUID, stage: StorageStage) -> UUID {
        var bytes = episode.uuid
        bytes.15 ^= 0xA0 | UInt8(stage.rawValue)
        return UUID(uuid: bytes)
    }

    private static func gigabytes(_ bytes: UInt64) -> String {
        String(format: "%.2f GB", Double(bytes) / 1e9)
    }

    /// The stage in words, the same on the Mac and the phone.
    public var name: String {
        switch stage {
        case .urgent: "Disk Space Critical"
        case .warning: "Disk Space Warning"
        case .caution: "Disk Space Running Low"
        case .attention, .clear: "Disk Space Note"
        }
    }

    /// One line for the Mac's menu: the stage, what is free and its share.
    public var title: String {
        guard let total, total > 0 else { return "\(name): \(Self.gigabytes(free)) Free" }
        return "\(name): \(Self.gigabytes(free)) Free (\(String(format: "%.1f", Double(free) * 100 / Double(total)))%)"
    }

    /// Why, in the order the reasons were found.
    public var why: [String] {
        reasons.map { reason in
            switch reason {
            case let .belowTarget(short): "\(Self.gigabytes(short)) short of your goal"
            case let .ratio(_, limit): "At or under \(Int((limit * 100).rounded()))% of the disk"
            case let .absolute(threshold): "Under your alert level of \(Self.gigabytes(threshold))"
            case let .runsOut(hours): "Runs out in about \(hours < 1 ? "an hour" : "\(Int(hours.rounded())) hours") at the current rate"
            case let .jobNeeds(bytes): "The next job may need \(Self.gigabytes(bytes)) with room to spare"
            case .jobUnknown: "The next job's needs are unknown"
            }
        }
    }
}

/// Watches one volume for pressure, independent of the model and the phone. It raises an alert once per stage in a
/// stretch of pressure (an episode), only when the stage goes up; more reasons at the same stage update the card
/// instead. A ratio stage comes down after free space has stayed a margin above its line; when nothing holds any
/// more the episode ends and what it allowed is withdrawn.
public struct StoragePressure: Codable, Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        /// A new alert to deliver once.
        case raised(StorageAlert)
        /// The same stage with other reasons: update the card, do not alert again.
        case updated(StorageAlert)
        /// The stage came down; nothing is delivered.
        case lowered(StorageAlert)
        /// Nothing holds any more: withdraw what the episode allowed.
        case ended(episode: UUID)
    }

    public var policy: StoragePolicy
    public private(set) var volume: String?
    public private(set) var episode: UUID?
    public private(set) var stage: StorageStage = .clear
    public private(set) var reasons: [StorageReason] = []
    /// What the Mac shows now: the latest reading, the stage and its reasons. It is saved, so a relaunch shows it again
    /// without alerting again; nil once nothing holds.
    public private(set) var alert: StorageAlert?
    /// Stages already delivered in this episode.
    public private(set) var delivered: Set<Int> = []
    /// The stage the share of the disk holds. Only this stage waits for a margin before it comes down; a forecast or a
    /// job that is withdrawn takes its reason away at once.
    public private(set) var ratioLevel: StorageStage = .clear
    private var cautionSince: TimeInterval?
    private var lastWarning: TimeInterval?
    private var recoveredSince: TimeInterval?
    private var lastAt: TimeInterval?
    private var lastClearAt: TimeInterval?
    private var dropSince: TimeInterval?
    // Optional so saved v1/v2 pressure still decodes.
    private var investigating: Bool?
    private var quietRecovery: TimeInterval?

    /// A sudden drop is visible on the Mac at once. Do not consume the phone's
    /// once-per-stage cue until the drop is confirmed.
    public var confirmedAlert: StorageAlert? { delivered.isEmpty ? nil : alert }

    public init(policy: StoragePolicy = StoragePolicy()) { self.policy = policy }

    /// The stage the ratio alone gives, with no holding or confirming.
    public func ratioStage(_ ratio: Double) -> StorageStage {
        for stage in [StorageStage.urgent, .warning, .caution, .attention] where ratio <= policy.line(stage)! {
            return stage
        }
        return .clear
    }

    /// Every count that needs readings in a row starts again.
    private mutating func breakRun() {
        cautionSince = nil
        lastWarning = nil
        recoveredSince = nil
        lastClearAt = nil
        dropSince = nil
    }

    public struct DiskChange: Sendable {
        /// Start a local investigation only. This grants no authority to change files.
        public let investigate: Bool
        /// Housekeeping only. Deliver only a raised pressure change, never a second watch cue.
        public let watch: StorageWatch.Change?
        public let pressure: Change?
        /// Withdraw the previous volume's episode even if this reading raises a new one.
        public let replacedEpisode: UUID?
        /// Includes silent start/rearm and a new volume even if neither has a visible stage.
        public let needsSave: Bool
    }

    /// v3 entry point. Feed each sample once and save both states, including quiet-only changes.
    public mutating func observeDisk(
        _ sample: StorageSample, watch: inout StorageWatch, runsOut: TimeInterval? = nil, job: UInt64?? = nil
    ) -> DiskChange {
        let previousVolume = volume
        let previousQuiet = investigating
        let previousVersion = policy.version
        var replaced: UUID?
        if let volume, volume != sample.volume {
            replaced = episode
            self = StoragePressure(policy: policy)
            // A nil notice means "no update" to StorageFlow. Retire the old ID until
            // another notice supersedes it, including across a missed poll or relaunch.
            let retired = watch.notice.map {
                StorageNotice(id: $0.id, threshold: $0.threshold, resolved: true, openedAt: $0.openedAt)
            }
            watch = StorageWatch(threshold: watch.threshold, notice: retired)
        }
        if policy.version < 3 {
            if delivered.contains(StorageStage.warning.rawValue) { delivered.insert(StorageStage.caution.rawValue) }
            policy.version = 3
        }
        let investigate = beginInvestigation(sample)
        let watched = watch.observe(free: sample.free, now: sample.now, date: sample.date)
        let change = observe(sample, absolute: watch.openSuggestion == nil ? nil : watch.threshold,
                             runsOut: runsOut, job: job)
        let quiet = investigate && stage < .caution
        let save = watched != nil || change != nil || previousQuiet != investigating
            || previousVolume != volume || previousVersion != policy.version
        return DiskChange(investigate: quiet, watch: watched, pressure: change,
                          replacedEpisode: replaced, needsSave: save)
    }

    private mutating func beginInvestigation(_ sample: StorageSample) -> Bool {
        if let last = lastAt, sample.now < last || sample.now - last > StorageLimits.longestSampleGap {
            quietRecovery = nil
        }
        guard let ratio = sample.ratio, ratio <= 1 else {
            quietRecovery = nil
            return false
        }
        if ratio <= StoragePolicy.quiet {
            quietRecovery = nil
            guard investigating != true else { return false }
            investigating = true
            return true
        }
        // Reuse the configured recovery margin and duration, not a separate timer policy.
        if investigating == true, ratio >= StoragePolicy.quiet + policy.recoveryMargin {
            let start = quietRecovery ?? sample.now
            quietRecovery = start
            if sample.now - start >= policy.recoveryHold {
                investigating = nil
                quietRecovery = nil
            }
        } else {
            quietRecovery = nil
        }
        return false
    }

    /// Handles one reading. `absolute` is whether the user's alert level (the old 15 GB / 120 s watch) holds now;
    /// `runsOut` a trustworthy forecast in seconds; `job` what the next planned job may need, or nil when none is
    /// planned (`.some(nil)` when one is planned with nothing known about it).
    public mutating func observe(
        _ sample: StorageSample, absolute: UInt64? = nil, runsOut: TimeInterval? = nil, job: UInt64?? = nil
    ) -> Change? {
        if let volume, volume != sample.volume {
            // Another volume: what was seen on the old one does not carry over.
            let ended = episode
            self = StoragePressure(policy: policy)
            if let ended { return .ended(episode: ended) }
        }
        volume = sample.volume
        defer { lastAt = sample.free == nil ? nil : sample.now }
        guard let free = sample.free else {
            // A missing reading breaks every count; the stage stays as it was.
            breakRun()
            return nil
        }
        let wasProvisional = dropSince != nil
        if let last = lastAt, sample.now - last > StorageLimits.longestSampleGap || sample.now < last { breakRun() }
        var visibleLevel = ratioLevel
        if let ratio = sample.ratio {
            if policy.version == 1 { policy.version = 2 }
            let raw = ratioStage(ratio)
            if raw == .clear { lastClearAt = sample.now }
            // A very fast allocation from healthy space can be temporary. Never wait on
            // a cold start, a thin absolute reserve, an independent risk or a broken run.
            let sudden = lastClearAt.map { sample.now - $0 <= 30 } ?? false
            let forecast = runsOut.map { $0 <= policy.runsOutWithin } ?? false
            // Two similar warning readings still confirm a stable low-water mark.
            // An urgent trough can have a flat bottom before temporary space returns.
            let confirmingDrop = policy.version == 3 && dropSince != nil
            let stableWarning = raw == .warning && (stage == .warning || confirmingDrop) && lastWarning != nil &&
                alert.map { abs(Double($0.free) - Double(free)) <= Double(free) * 0.01 } == true
            if raw >= .warning, (ratioLevel < .caution && delivered.isEmpty) || confirmingDrop, free > 10_000_000_000,
               absolute == nil, !forecast, job == nil, !stableWarning, sudden || dropSince != nil {
                dropSince = dropSince ?? sample.now
            } else {
                dropSince = nil
            }
            if let start = dropSince, sample.now - start < 45 {
                // Ask at 90% now. Keep the existing confirmation window for a higher sudden drop.
                if policy.version == 3 {
                    ratioLevel = .caution
                    recoveredSince = nil
                }
                visibleLevel = policy.version == 3 ? ratioLevel : raw
                lastWarning = sample.now
            } else {
                dropSince = nil
                judgeRatio(ratio, now: sample.now)
                visibleLevel = ratioLevel
            }
        } else {
            // No usable total: the share is unknown, which is neither better nor worse. The share's stage stays, and
            // readings on either side of this one are not in a row.
            breakRun()
        }
        var found: [StorageReason] = []
        if let target = policy.target, free < target { found.append(.belowTarget(short: target - free)) }
        if visibleLevel > .clear, let line = policy.line(visibleLevel) { found.append(.ratio(stage: visibleLevel, limit: line)) }
        if let absolute { found.append(.absolute(threshold: absolute)) }
        if let runsOut, runsOut <= policy.runsOutWithin { found.append(.runsOut(hours: runsOut / 3600)) }
        if let job {
            if let need = job {
                if need + policy.jobReserve >= free { found.append(.jobNeeds(bytes: need + policy.jobReserve)) }
            } else {
                found.append(.jobUnknown)
            }
        }
        let next = found.map(\.stage).max() ?? .clear
        let before = stage
        let reasonsBefore = reasons
        stage = next
        reasons = found
        if next == .clear {
            alert = nil
            guard let ended = episode else { return nil }
            episode = nil
            delivered = []
            return .ended(episode: ended)
        }
        if episode == nil { episode = UUID() }
        let current = StorageAlert(episode: episode!, volume: sample.volume, stage: next, reasons: reasons,
                                   policy: policy.version, free: free, total: sample.total, date: sample.date)
        let previousCue = alert?.cueStage ?? .clear
        alert = current
        if dropSince == nil || policy.version == 3, next >= .caution,
           current.cueStage > previousCue || wasProvisional || delivered.isEmpty,
           delivered.insert(current.cueStage.rawValue).inserted { return .raised(current) }
        if next < before { return .lowered(current) }
        if next != before || Set(reasons) != Set(reasonsBefore) { return .updated(current) }
        return nil
    }

    /// Moves the share's stage: up as soon as a reading holds long enough or is confirmed, down only after free space
    /// has stayed a margin above the line for a while.
    private mutating func judgeRatio(_ ratio: Double, now: TimeInterval) {
        let raw = ratioStage(ratio)
        cautionSince = raw >= .caution ? (cautionSince ?? now) : nil
        let heldLong = policy.version == 3 || (cautionSince.map { now - $0 >= policy.cautionHold } ?? false)
        var held = raw
        switch raw {
        case .urgent:
            held = .urgent
        case .warning:
            // Two valid readings in a row, close together, confirm it; until then it counts as caution.
            let confirmed = lastWarning.map { now - $0 <= policy.confirmWithin } ?? false
            held = confirmed ? .warning : (heldLong ? .caution : .attention)
        case .caution:
            held = heldLong ? .caution : .attention
        default:
            break
        }
        lastWarning = raw >= .warning ? now : nil
        if held >= ratioLevel {
            ratioLevel = held
            recoveredSince = nil
        } else if let line = policy.line(ratioLevel), ratio >= line + policy.recoveryMargin {
            recoveredSince = recoveredSince ?? now
            if now - recoveredSince! >= policy.recoveryHold {
                ratioLevel = held
                recoveredSince = nil
            }
        } else {
            recoveredSince = nil
        }
    }
}
