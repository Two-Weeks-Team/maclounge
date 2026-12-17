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
    public var version = 1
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
}

extension StorageAlert {
    private static func gigabytes(_ bytes: UInt64) -> String {
        String(format: "%.2f GB", Double(bytes) / 1e9)
    }

    /// One line for the Mac's menu: the stage, what is free and its share.
    public var title: String {
        let name: String
        switch stage {
        case .urgent: name = "Disk Space Critical"
        case .warning: name = "Disk Space Warning"
        case .caution: name = "Disk Space Running Low"
        case .attention, .clear: name = "Disk Space Note"
        }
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
    /// Stages already delivered in this episode.
    public private(set) var delivered: Set<Int> = []
    private var cautionSince: TimeInterval?
    private var lastWarning: TimeInterval?
    private var recoveredSince: TimeInterval?
    private var lastAt: TimeInterval?

    public init(policy: StoragePolicy = StoragePolicy()) { self.policy = policy }

    /// The stage the ratio alone gives, with no holding or confirming.
    public func ratioStage(_ ratio: Double) -> StorageStage {
        for stage in [StorageStage.urgent, .warning, .caution, .attention] where ratio <= policy.line(stage)! {
            return stage
        }
        return .clear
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
            cautionSince = nil
            lastWarning = nil
            recoveredSince = nil
            return nil
        }
        if let last = lastAt, sample.now - last > StorageLimits.longestSampleGap || sample.now < last {
            cautionSince = nil
            lastWarning = nil
            recoveredSince = nil
        }
        var found: [StorageReason] = []
        if let target = policy.target, free < target { found.append(.belowTarget(short: target - free)) }
        if let ratio = sample.ratio {
            let raw = ratioStage(ratio)
            cautionSince = raw >= .caution ? (cautionSince ?? sample.now) : nil
            let heldLong = cautionSince.map { sample.now - $0 >= policy.cautionHold } ?? false
            var held = raw
            switch raw {
            case .urgent:
                held = .urgent
            case .warning:
                // Two valid readings in a row, close together, confirm it; until then it counts as caution.
                let confirmed = lastWarning.map { sample.now - $0 <= policy.confirmWithin } ?? false
                held = confirmed ? .warning : (heldLong ? .caution : .attention)
            case .caution:
                held = heldLong ? .caution : .attention
            default:
                break
            }
            lastWarning = raw >= .warning ? sample.now : nil
            if held > .clear, let line = policy.line(held) { found.append(.ratio(stage: held, limit: line)) }
        }
        if let absolute { found.append(.absolute(threshold: absolute)) }
        if let runsOut, runsOut <= policy.runsOutWithin { found.append(.runsOut(hours: runsOut / 3600)) }
        if let job {
            if let need = job {
                if need + policy.jobReserve >= free { found.append(.jobNeeds(bytes: need + policy.jobReserve)) }
            } else {
                found.append(.jobUnknown)
            }
        }
        let wanted = found.map(\.stage).max() ?? .clear
        var next = wanted
        let fromRatio = reasons.contains { if case .ratio = $0 { true } else { false } }
        if wanted < stage, fromRatio, let ratio = sample.ratio, let line = policy.line(stage) {
            // A ratio stage comes down only after free space has stayed a margin above its line for a while.
            if ratio >= line + policy.recoveryMargin {
                recoveredSince = recoveredSince ?? sample.now
                if sample.now - recoveredSince! < policy.recoveryHold { next = stage }
            } else {
                recoveredSince = nil
                next = stage
            }
        } else {
            recoveredSince = nil
        }
        let before = stage
        let reasonsBefore = reasons
        stage = next
        // Held up by the margin, the card keeps the reasons it was raised with.
        reasons = next == wanted ? found : reasonsBefore
        if next == .clear {
            guard let ended = episode else { return nil }
            episode = nil
            delivered = []
            return .ended(episode: ended)
        }
        if episode == nil { episode = UUID() }
        let alert = StorageAlert(episode: episode!, volume: sample.volume, stage: next, reasons: reasons,
                                 policy: policy.version, free: free, total: sample.total, date: sample.date)
        if next > before, next >= .caution, delivered.insert(next.rawValue).inserted { return .raised(alert) }
        if next < before { return .lowered(alert) }
        if next != before || Set(reasons) != Set(reasonsBefore) { return .updated(alert) }
        return nil
    }
}
