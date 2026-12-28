import Foundation

/// A local, read-only view. The authenticated host must still bind the original
/// device/registration and supply an independent D3 decision. Never send to a phone.
public struct CacheMetricReceipt: Encodable, Sendable {
    struct Stamp: Encodable, Sendable {
        let at: Int
        let seq: Int

        init?(_ stamp: CacheHostStamp?, through: Int?) {
            guard let stamp, let through, through < Int.max, stamp.sequence > 0, stamp.sequence <= through,
                  let seconds = Int(exactly: stamp.at.timeIntervalSince1970) else { return nil }
            at = seconds
            seq = stamp.sequence
        }
    }

    struct Empty: Encodable, Sendable {
        let decision, operation, volume: UUID
        let index: Int
        let decidedAt, completedAt, measuredAt: Double
        let beforeBytes, afterBytes: Int64
    }

    let sample: CacheReceiptSample
    let proposed, moved: Stamp?
    let restored: [Int: Stamp]?
    let secondState: String?
    let empty: Empty?
    let unresolved: Bool
}

extension CacheRecord {
    /// current must recheck the original project binding, registration and read consent.
    /// Do not probe live files to reconstruct past outcomes.
    public func metricReceipt(offer: UUID, target: String,
                              current: () -> PhoneCacheOffer.Scope?) -> CacheMetricReceipt? {
        typealias Stamp = CacheMetricReceipt.Stamp
        guard let scope = current(), scope.projectBinding?.isEmpty == false,
              let sample = sample(offer: offer, target: target, current: scope),
              let times = hostTimes(offer: offer, target: target, revision: scope.revision,
                                    registration: scope.registration),
              let source = PhoneCacheOffer.returnSource(in: self, id: offer, target: target,
                  revision: scope.revision, registration: scope.registration) else { return nil }
        let move = Stamp(times.moved, through: hostSequence)
        let proposal = Stamp(times.proposed, through: hostSequence)
        // The saved v1 ledger has whole-second precision. A malformed present
        // value cannot be dropped or rounded to look like a missing legacy stamp.
        guard (times.moved == nil) == (move == nil), (times.proposed == nil) == (proposal == nil) else { return nil }
        if let move, let proposal, proposal.seq >= move.seq || proposal.at > move.at { return nil }

        let progress = phoneReturns?[offer.uuidString] ?? .init()
        var returns = [Int: Stamp]()
        for (index, time) in times.restored ?? [:] {
            guard let move, let restored = Stamp(time, through: hostSequence),
                  restored.seq > move.seq, restored.at >= move.at,
                  source.receipt.moved.indices.contains(index), progress.finished.contains(index),
                  !progress.inFlight.contains(index) else { return nil }
            returns[index] = restored
        }

        // PhoneCacheExactItem supports only one original item, one claim, generation one.
        let choices = progress.secondChoices ?? [:]
        let attempted = choices.filter { $0.value.attempted }
        var state: String?
        var empty: CacheMetricReceipt.Empty?
        if let move, sample.rows == 1, choices.count == 1,
           let (key, result) = choices.first, result.decision == key, result.offer == offer,
           result.index == 0, result.decidedAt >= Double(move.at),
           let pair = source.receipt.measurement(offer: offer, index: 0),
           pair.after.volume.uuidString == result.volume {
            if !result.attempted {
                state = result.state.rawValue
            } else if progress.generation == 1, progress.finished == [0], progress.inFlight.isEmpty,
                      returns.isEmpty, let completed = result.completedAt, result.state == .completed,
                      completed >= result.decidedAt {
                state = result.state.rawValue
                if result.deltaBytes != nil, let before = result.before, let after = result.after {
                    empty = .init(decision: key, operation: result.operation, volume: pair.after.volume,
                                  index: 0, decidedAt: result.decidedAt, completedAt: completed,
                                  measuredAt: after.at, beforeBytes: before.bytes, afterBytes: after.bytes)
                }
            }
        }
        if !choices.isEmpty && state == nil { state = "unknown" }
        let uncertain = !progress.inFlight.isEmpty || (empty == nil &&
            (!attempted.isEmpty || progress.finished != Set(returns.keys)))
        guard current() == scope else { return nil }
        return CacheMetricReceipt(sample: sample, proposed: proposal, moved: move,
                                  restored: returns.isEmpty || !attempted.isEmpty ? nil : returns,
                                  secondState: state, empty: empty, unresolved: uncertain)
    }
}
