import Foundation

/// One local capacity attempt. Only the byte fields go into Metrics. A missing
/// attempt, a missing value and a thrown capacity error have different meanings.
public struct DiskReading: Sendable {
    public let volumeID: UUID?
    public let total: UInt64?
    public let result: ReadGapConsent.Reading?

    public static let notCollected = DiskReading(volumeID: nil, total: nil, result: nil)

    public var free: UInt64? {
        if case let .bytes(bytes) = result { return bytes }
        return nil
    }

    public static func read(volume: () throws -> String?,
                            capacity: () throws -> [FileAttributeKey: Any]) -> Self {
        let id = (try? volume()).flatMap { raw in
            raw == "00000000-0000-0000-0000-000000000000" ? nil : UUID(uuidString: raw)
        }
        do {
            let values = try capacity()
            func bytes(_ key: FileAttributeKey) -> UInt64? {
                guard let number = values[key] as? NSNumber else { return nil }
                return UInt64(number.stringValue)
            }
            return Self(volumeID: id, total: bytes(.systemSize),
                        result: bytes(.systemFreeSize).map(ReadGapConsent.Reading.bytes) ?? .unknown)
        } catch is CancellationError {
            return .notCollected
        } catch CocoaError.userCancelled {
            return .notCollected
        } catch {
            return Self(volumeID: id, total: nil, result: .failed)
        }
    }
}

/// One owner per Mac. Feed every tick, including skips. A revocation between
/// ticks invalidates the run without manufacturing a measurement or timestamp.
public struct ReadGapSamples: Codable {
    private struct Scope: Equatable, Codable {
        let phone: ReadGapConsent.Phone
        let volume: UUID
        let agent: String
        let count: Int
    }

    private var scope: Scope?
    // Keep only ordering across a reset, never a revoked sample or identity.
    private var lastSequence: UInt64?
    private var lastTime: TimeInterval?
    private var rows: [ReadGapConsent.Sample] = []

    private let intervals: Bool

    /// Opt in together with ReadGapConsent for the POC comparison.
    public init(comparingIntervals: Bool = false) { intervals = comparingIntervals }

    public mutating func invalidate() {
        rows.removeAll()
        scope = nil
    }

    /// Use host sequence numbers (including missing slots), not a count of errors.
    /// Supply the current pending offer so later failures don't evict its evidence.
    public mutating func record(_ reading: DiskReading, sequence: UInt64, measuredAt: TimeInterval,
                                current: ReadGapConsent.Context,
                                pending: ReadGapConsent.Proposal?,
                                holdUntilConnected: Bool = false) -> ReadGapConsent.Context {
        var context = current
        context.comparingIntervals = intervals
        context.samples = []
        if let lastSequence {
            if intervals, sequence == lastSequence, measuredAt == lastTime, reading.result == .failed,
               current.canRead, current.canPropose || current.alreadyListed,
               current.now.isFinite, measuredAt <= current.now, let scope,
               scope.phone == current.phone, scope.phone.mac == current.mac,
               scope.agent == current.agent, current.agentMac == current.mac,
               scope.volume == reading.volumeID, scope.volume == UUID(uuidString: current.volume),
               current.requiredFailures == scope.count {
                context.samples = rows
                return context
            }
            guard sequence > lastSequence else {
                invalidate()
                return context
            }
            if sequence - lastSequence != 1 { rows.removeAll() }
        }
        lastSequence = sequence
        guard measuredAt.isFinite, current.now.isFinite, measuredAt <= current.now,
              lastTime.map({ measuredAt > $0 }) ?? true else {
            invalidate()
            return context
        }
        lastTime = measuredAt
        guard current.canRead, current.canPropose || current.alreadyListed,
              let phone = current.phone, !phone.mac.isEmpty, phone.mac == current.mac,
              !phone.registration.isEmpty, !phone.generation.isEmpty,
              current.agentMac == current.mac, !current.agent.isEmpty,
              let id = reading.volumeID, id == UUID(uuidString: current.volume),
              current.requiredFailures > 0, reading.result == .failed else {
            invalidate()
            return context
        }
        let key = Scope(phone: phone, volume: id, agent: current.agent, count: current.requiredFailures)
        if scope != key { rows.removeAll() }
        scope = key
        let row = ReadGapConsent.Sample(mac: current.mac, volume: current.volume, sequence: sequence,
                                        measuredAt: measuredAt, result: .failed)
        if pending?.phone != phone || pending?.finding.samples != rows {
            if intervals {
                // One continuing run cannot become a new detection simply because the user
                // accepted the suggestion. Keep the first complete proof until the run breaks.
                if let first = rows.first, let last = rows.last, rows.count >= 3,
                   last.measuredAt - first.measuredAt >= 120 {
                    // A phone may be offline at the first complete span. Keep it only
                    // while the same failures continue and its original deadline is live.
                    if current.alreadyListed || (holdUntilConnected && current.now < last.measuredAt + 900) {
                        context.samples = rows
                        return context
                    }
                    rows.removeAll()
                }
            } else if rows.count == key.count { rows.removeFirst() }
            rows.append(row)
        }
        context.samples = rows
        return context
    }
}
