import Foundation

/// The whole successful C4 receipt. No item paths, approval or claim about
/// regeneration. Keep this five-field projection available to C8 as well.
public struct CacheReceiptSample: Encodable, Sendable {
    public let offer: UUID
    public let selectionRevision: Int
    public let rows: Int
    public let allocatedBytes: Int64
    public let interrupted: Bool
}

/// Read from a committed v1 ledger. The stored times have whole-second
/// precision. Never infer order from a rounded time or from CacheReceipt.at.
public struct CacheTrialReceipt: Encodable, Sendable {
    struct Stamp: Encodable, Sendable {
        let at: Int
        let seq: Int

        init?(_ value: CacheHostStamp?, through: Int) {
            guard let value, value.sequence > 0, value.sequence <= through,
                  let seconds = Int(exactly: value.at.timeIntervalSince1970) else { return nil }
            at = seconds
            seq = value.sequence
        }
    }

    let sample: CacheReceiptSample
    let proposed, moved: Stamp
    let through: Int
}

extension CacheRecord {
    /// Share one approved multi-folder receipt between C7 and C8. The current
    /// project binding must still be the one saved by this Mac.
    public func sample(offer: UUID, target: String, current: PhoneCacheOffer.Scope?) -> CacheReceiptSample? {
        guard version == 1, let current, current.projectBinding?.isEmpty == false,
              !current.registration.isEmpty, current.revision >= 0, !target.isEmpty,
              let saved = PhoneCacheOffer.returnSource(in: self, id: offer, target: target,
                  revision: current.revision, registration: current.registration),
              saved.scope == current, saved.receipt.allocated >= 0 else { return nil }
        let progress = phoneReturns?[offer.uuidString] ?? .init()
        var interrupted = progress.generation != 0 || !progress.inFlight.isEmpty || !progress.finished.isEmpty
            || progress.secondChoices?.values.contains(where: { $0.attempted }) == true
            || hostStamps?[offer.uuidString]?.restored?.isEmpty == false
        // Only a single, fully stamped D2 return after the observation
        // window can leave a complete day intact. Never treat it as a hit.
        typealias Stamp = CacheTrialReceipt.Stamp
        if progress.generation == 1, let times = hostStamps?[offer.uuidString],
           let through = hostSequence, let moved = Stamp(times.moved, through: through),
           progress.inFlight.isEmpty, progress.secondChoices?.values.contains(where: { $0.attempted }) != true,
           let restored = times.restored, !restored.isEmpty, Set(restored.keys) == progress.finished {
            let stamps = restored.values.compactMap { Stamp($0, through: through) }
            let limit = moved.at.addingReportingOverflow(86_400)
            if !limit.overflow, stamps.count == restored.count, Set(stamps.map(\.seq)).count == stamps.count,
               restored.keys.allSatisfy({ saved.receipt.moved.indices.contains($0) }),
               stamps.allSatisfy({ $0.seq > moved.seq && $0.at >= limit.partialValue }) {
                interrupted = false
            }
        }
        return .init(offer: offer, selectionRevision: current.revision, rows: saved.receipt.moved.count,
                     allocatedBytes: saved.receipt.allocated, interrupted: interrupted)
    }

    /// The host supplies live consent and the original registration and
    /// project association on each read. No probing the former cache paths.
    public func trialReceipt(offer: UUID, target: String,
                             current: () -> PhoneCacheOffer.Scope?) -> CacheTrialReceipt? {
        typealias Stamp = CacheTrialReceipt.Stamp
        guard let scope = current(), let through = hostSequence, through < Int.max,
              let sample = sample(offer: offer, target: target, current: scope),
              let saved = PhoneCacheOffer.returnSource(in: self, id: offer, target: target,
                  revision: scope.revision, registration: scope.registration),
              let times = hostStamps?[offer.uuidString],
              let proposed = Stamp(times.proposed, through: through),
              let moved = Stamp(times.moved, through: through),
              proposed.seq < moved.seq, proposed.at <= moved.at,
              Double(proposed.at) <= saved.receipt.at.timeIntervalSince1970,
              saved.receipt.at.timeIntervalSince1970 < Double(moved.at) + 1 else { return nil }

        guard current() == scope else { return nil }
        return .init(sample: sample, proposed: proposed, moved: moved, through: through)
    }
}
