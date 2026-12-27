import Foundation

/// Local input to C5. No paths, device secrets or claims about an independent read.
public struct CacheMoveBridge: Encodable, Equatable, Sendable {
    public let closeID: UUID
    public let offer: UUID
    public let index: Int
    public let movedBytes: Int64
    public let beforeBytes: Int64
    public let afterBytes: Int64

    /// The host must have bound the committed close_plan ID to this exact Mac, execution
    /// and row before moving. Return nil from current if that binding, session, selected
    /// project or either permission is no longer verified. Never derive it from a receipt.
    public static func project(closeID: UUID, offer: UUID, target: String, scope: PhoneCacheOffer.Scope,
                               index: Int, original: String, fingerprint: String, volume: UUID,
                               ledger: CacheLedger, current: () -> PhoneCacheDesk.Live?,
                               read: CacheReceipt.VolumeReader) -> Self? {
        func source(_ record: CacheRecord) -> CacheReceipt? {
            let progress = record.phoneReturns?[offer.uuidString]
            guard current()?.scope(scope.root) == scope,
                  progress?.finished.contains(index) != true, progress?.inFlight.contains(index) != true,
                  progress?.secondChoices?.values.contains(where: { $0.index == index && $0.attempted }) != true,
                  let saved = PhoneCacheOffer.returnSource(in: record, id: offer, target: target,
                      revision: scope.revision, registration: scope.registration),
                  saved.scope == scope, saved.root == PhoneCacheOffer.Root(scope.root),
                  BuildCaches.inside(original, root: saved.root.path, last: false) else { return nil }
            return saved.receipt
        }

        guard !scope.registration.isEmpty, !target.isEmpty, !fingerprint.isEmpty,
              current()?.scope(scope.root) == scope, let record = try? ledger.read(),
              let receipt = source(record), let pair = receipt.measurement(offer: offer, index: index),
              pair.before.path.utf8.elementsEqual(original.utf8), pair.before.fingerprint == fingerprint,
              pair.before.volume == volume,
              record.currentMoveVolume(offer: offer, target: target, revision: scope.revision,
                  registration: scope.registration, index: index, item: receipt.moved[index], read: read) == volume,
              current()?.scope(scope.root) == scope, let latest = try? ledger.read(),
              source(latest) == receipt, let bytes = allocation(receipt, index, latest) else { return nil }
        return Self(closeID: closeID, offer: offer, index: index, movedBytes: bytes,
                    beforeBytes: pair.before.freeBytes, afterBytes: pair.after.freeBytes)
    }

    // C4 atomically appends these rows with the phone result. v1 cleaned dates have
    // whole-second precision. Reject collisions rather than dividing a batch total.
    private static func allocation(_ receipt: CacheReceipt, _ index: Int, _ record: CacheRecord) -> Int64? {
        let second = receipt.at.timeIntervalSinceReferenceDate.rounded(.down)
        let batch = record.cleaned.filter { $0.at.timeIntervalSinceReferenceDate == second }
        var total: Int64 = 0
        var selected: Int64?
        for (i, path) in receipt.planned.enumerated() {
            let matches = batch.filter { $0.folder.utf8.elementsEqual(path.utf8) }
            guard matches.count == 1, let bytes = matches.first?.allocated,
                  bytes >= 0, bytes <= Int64.max - total else { return nil }
            total += bytes
            if i == index { selected = bytes }
        }
        return total == receipt.allocated ? selected : nil
    }
}
