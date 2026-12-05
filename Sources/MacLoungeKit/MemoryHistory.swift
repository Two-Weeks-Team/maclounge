import Foundation

public enum MemoryPressure: String, Codable, CaseIterable, Sendable {
    case normal, warning, critical

    // XNU returns the same flags as Dispatch's memory-pressure source.
    public init?(systemFlags: UInt) {
        guard systemFlags & ~UInt(7) == 0 else { return nil }
        if systemFlags & 4 != 0 {
            self = .critical
        } else if systemFlags & 2 != 0 {
            self = .warning
        } else if systemFlags & 1 != 0 {
            self = .normal
        } else {
            return nil
        }
    }

    public var displayName: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
}

public enum HistoryRange: Int, CaseIterable, Identifiable, Sendable {
    case tenMinutes = 600
    case thirtyMinutes = 1_800
    case oneHour = 3_600

    public static let defaultRange: Self = .tenMinutes
    public var id: Self { self }
    public var seconds: TimeInterval { TimeInterval(rawValue) }

    public var displayName: String {
        switch self {
        case .tenMinutes: "10 min"
        case .thirtyMinutes: "30 min"
        case .oneHour: "1 hr"
        }
    }
}

public struct MetricsHistory {
    public struct Sample {
        public let receivedAt: TimeInterval
        public let cpuPercent: Double?
        public let usage: Double?
        public let pressure: MemoryPressure?
        public let breakBefore: Bool
    }

    private static let maximumSamples = HistoryRange.oneHour.rawValue + 1
    private var readings: [Sample] = []
    private var needsSegment = true

    public init() {}

    public mutating func record(_ metrics: Metrics, at time: TimeInterval) {
        guard time.isFinite, time >= 0 else { return }
        let previous = readings.last
        if let previous, time < previous.receivedAt { return }
        let cpu = metrics.cpuPercent.flatMap { (0...100).contains($0) ? $0 : nil }
        let usage = metrics.memoryUsed.flatMap { used in
            metrics.memoryTotal > 0 && used <= metrics.memoryTotal ? Double(used) / Double(metrics.memoryTotal) : nil
        }
        let coalesces = !needsSegment && previous.map { floor($0.receivedAt) == floor(time) } == true
        let breakBefore = coalesces
            ? previous?.breakBefore ?? true
            : needsSegment || previous.map { ConnectionStatus.resolve(lastReceivedAt: $0.receivedAt, now: time) == .stale } == true
        if coalesces { readings.removeLast() }
        readings.append(Sample(receivedAt: time, cpuPercent: cpu, usage: usage,
                               pressure: metrics.memoryPressure, breakBefore: breakBefore))
        needsSegment = false

        let oldest = time - HistoryRange.oneHour.seconds
        let expired = readings.prefix { $0.receivedAt < oldest }.count
        let overflow = readings.count - Self.maximumSamples
        readings.removeFirst(max(expired, overflow))
    }

    public mutating func endSegment() {
        needsSegment = true
    }

    public func samples(in range: HistoryRange, at now: TimeInterval) -> [Sample] {
        let start = now - range.seconds
        return readings.filter { $0.receivedAt >= start && $0.receivedAt <= now }
    }
}

public typealias MemoryHistory = MetricsHistory
