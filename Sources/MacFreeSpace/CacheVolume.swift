import Foundation

extension CacheReceipt {
    /// One synchronous Mac reading of the exact object, never a project or phone estimate.
    /// Return nil unless all fields describe that same observation on a stable volume.
    public struct Reading: Codable, Equatable, Sendable {
        public let path: String
        public let fingerprint: String
        public let volume: UUID
        public let freeBytes: Int64

        public init(path: String, fingerprint: String, volume: UUID, freeBytes: Int64) {
            self.path = path
            self.fingerprint = fingerprint
            self.volume = volume
            self.freeBytes = freeBytes
        }

        func matches(_ path: String, _ item: ResultReceipt.Moved) -> Bool {
            self.path.utf8.elementsEqual(path.utf8) && !item.fingerprint.isEmpty
                && fingerprint == item.fingerprint && freeBytes >= 0
        }
    }

    public typealias VolumeReader = (String) -> Reading?

    /// Historical observations only. A change can be negative or zero and is not space reclaimed.
    public struct MoveVolume: Codable, Equatable, Sendable {
        let offer: UUID
        let index: Int
        public let before: Reading
        public let after: Reading

        public var change: Int64 { after.freeBytes - before.freeBytes }

        func matches(_ id: UUID, _ row: Int, _ item: ResultReceipt.Moved) -> Bool {
            offer == id && index == row && before.volume == after.volume
                && before.matches(item.original, item) && after.matches(item.trashed, item)
        }
    }

    /// Only materialize matched pairs. Never fill a gap with the home volume or sum per-row deltas.
    func recordingVolumes(offer: UUID, pairs: [(Reading?, Reading?)]) -> Self {
        guard !pairs.isEmpty else { return self }
        var rows = [Int: MoveVolume]()
        for (i, pair) in pairs.enumerated() where moved.indices.contains(i) {
            guard let before = pair.0, let after = pair.1 else { continue }
            let row = MoveVolume(offer: offer, index: i, before: before, after: after)
            if row.matches(offer, i, moved[i]) { rows[i] = row }
        }
        let single = moved.count == 1 ? rows[0] : nil
        return Self(cache: cache, planned: planned, moved: moved, allocated: allocated,
                    regenerated: regenerated, freeBefore: single?.before.freeBytes,
                    freeAfter: single?.after.freeBytes, at: at, volumeEvidence: rows.isEmpty ? nil : rows)
    }

    public func measurement(offer: UUID, index: Int) -> MoveVolume? {
        guard moved.indices.contains(index), planned.indices.contains(index),
              planned[index] == moved[index].original, let row = volumeEvidence?[index],
              row.matches(offer, index, moved[index]) else { return nil }
        return row
    }
}

extension CacheRecord {
    /// Look up an outstanding row in a fresh, authorized Mac snapshot. This grants no authority.
    public func currentMoveVolume(offer: UUID, target: String, revision: Int, registration: String,
                                  index: Int, item: ResultReceipt.Moved,
                                  read: CacheReceipt.VolumeReader) -> UUID? {
        let progress = phoneReturns?[offer.uuidString]
        guard progress?.finished.contains(index) != true, progress?.inFlight.contains(index) != true,
              let source = PhoneCacheOffer.returnSource(in: self, id: offer, target: target,
                                                        revision: revision, registration: registration),
              let row = source.receipt.measurement(offer: offer, index: index),
              source.receipt.moved[index] == item,
              let live = read(row.after.path), live.matches(row.after.path, item),
              live.volume == row.after.volume else { return nil }
        return live.volume
    }
}
