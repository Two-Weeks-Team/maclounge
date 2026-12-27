import Foundation

extension CacheMoveBridge {
    /// Local reply only. The challenge distinguishes delayed replies, not callers or permissions.
    public struct Completed: Encodable, Sendable {
        public let challenge: UUID
        public let row: CacheMoveBridge
        public let proposedSeq: Int
        public let proposedAt: Int64
        public let startedAt: Int64
        public let seq: Int
        public let finishedAt: Int64
        public let through: Int
    }

    /// Use the original, locally pinned C4 mapping. The host must also verify the physical
    /// Mac, both grants, project binding and the volume alias on each request. Never infer a
    /// new mapping from paths in an old receipt. This function does not consume an answer.
    /// For the first reading only: nothing else may have been offered since this move.
    public static func completed(_ pin: PlanRow, challenge: UUID, scope: PhoneCacheOffer.Scope,
                                 target: String, original: String, fingerprint: String, volume: UUID,
                                 ledger: CacheLedger, current: () -> PhoneCacheDesk.Live?,
                                 read: CacheReceipt.VolumeReader) -> Completed? {
        withoutActuallyEscaping(read) { read in
            reply(pin, challenge: challenge, scope: scope, target: target, original: original,
                  fingerprint: fingerprint, volume: volume, ledger: ledger, current: current, read: read)
        }
    }

    /// For a later task that cites this finished move. Reads the saved ledger only: it moves
    /// nothing and reads nothing on the volume again. Later offers may have taken newer numbers,
    /// but this row must still be the same successful move, neither put back nor given a second
    /// choice, under the same chosen project and registration.
    public static func cited(_ pin: PlanRow, challenge: UUID, scope: PhoneCacheOffer.Scope,
                             target: String, original: String, fingerprint: String, volume: UUID,
                             ledger: CacheLedger, current: () -> PhoneCacheDesk.Live?) -> Completed? {
        reply(pin, challenge: challenge, scope: scope, target: target, original: original,
              fingerprint: fingerprint, volume: volume, ledger: ledger, current: current, read: nil)
    }

    private static func reply(_ pin: PlanRow, challenge: UUID, scope: PhoneCacheOffer.Scope,
                              target: String, original: String, fingerprint: String, volume: UUID,
                              ledger: CacheLedger, current: () -> PhoneCacheDesk.Live?,
                              read: CacheReceipt.VolumeReader?) -> Completed? {
        func millis(_ time: Date) -> Int64? {
            let value = time.timeIntervalSince1970 * 1000
            guard value.isFinite, value >= 0 else { return nil }
            return Int64(exactly: value.rounded(.down))
        }

        // returnSource requires the stored affirmative answer, a complete move and no recovery.
        guard scope.projectBinding?.isEmpty == false, current()?.scope(scope.root) == scope,
              let record = try? ledger.read(),
              PhoneCacheOffer.recordedPlan(in: record, id: pin.offer) == pin,
              let saved = PhoneCacheOffer.returnSource(in: record, id: pin.offer, target: target,
                  revision: scope.revision, registration: scope.registration),
              saved.scope == scope, let stamps = record.hostStamps?[pin.offer.uuidString],
              stamps.restored?[pin.index] == nil,
              let proposal = stamps.proposed, let move = stamps.moved, let through = record.hostSequence,
              proposal.sequence > 0, move.sequence > proposal.sequence,
              move.sequence - 1 == proposal.sequence, read == nil ? through >= move.sequence : through == move.sequence,
              through < Int.max,
              let proposedAt = millis(proposal.at), let startedAt = millis(saved.receipt.at),
              let finishedAt = millis(move.at), proposedAt <= startedAt,
              startedAt / 1000 <= finishedAt / 1000,
              let row = row(closeID: pin.closeID, offer: pin.offer, target: target, scope: scope,
                  index: pin.index, original: original, fingerprint: fingerprint, volume: volume,
                  ledger: ledger, current: current, read: read),
              row.selection == pin.selection, current()?.scope(scope.root) == scope,
              (try? ledger.read()) == record else { return nil }
        return Completed(challenge: challenge, row: row, proposedSeq: proposal.sequence,
                         proposedAt: proposedAt, startedAt: startedAt, seq: move.sequence,
                         finishedAt: finishedAt, through: through)
    }
}
