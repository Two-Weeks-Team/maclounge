import Foundation

/// Keep the alert and its volume's pressure together. Only an absent checkpoint
/// permits migration from the two separate files.
public struct DiskCheckpoint: Encodable, Sendable {
    public let watch: StorageWatch
    public let pressure: StoragePressure

    public init(watch: StorageWatch, pressure: StoragePressure) {
        self.watch = watch
        self.pressure = pressure
    }

    public static func load(combined: Data?, legacyWatch: () throws -> Data?,
                            legacyPressure: () throws -> Data?) throws -> Self {
        let decoder = JSONDecoder()
        let saved: SavedWatch?
        let pressure: StoragePressure
        if let combined {
            let pair = try decoder.decode(Pair.self, from: combined)
            guard pair.version == nil else { throw CocoaError(.fileReadCorruptFile) }
            saved = pair.watch
            pressure = pair.pressure
        } else {
            saved = try legacyWatch().map { try decoder.decode(SavedWatch.self, from: $0) }
            pressure = try legacyPressure().map { try decoder.decode(StoragePressure.self, from: $0) }
                ?? StoragePressure()
        }
        guard (1...3).contains(pressure.policy.version) else { throw CocoaError(.fileReadCorruptFile) }
        let watch = try saved.map { try $0.restore() } ?? StorageWatch()
        return Self(watch: watch, pressure: pressure)
    }

    // The saved pair is unversioned. A future envelope must be explicitly migrated.
    private struct Pair: Decodable {
        let version: Int?
        let watch: SavedWatch
        let pressure: StoragePressure
    }

    // StorageWatch's general decoder can default a missing threshold or drop a bad
    // notice. Neither is safe when the next poll will replace the checkpoint.
    private struct SavedWatch: Decodable {
        let threshold: UInt64
        let notice: StorageNotice?

        func restore() throws -> StorageWatch {
            guard StorageLimits.thresholdRange.contains(threshold),
                  threshold.isMultiple(of: StorageLimits.thresholdStep) else { throw CocoaError(.fileReadCorruptFile) }
            return StorageWatch(threshold: threshold, notice: notice)
        }
    }
}
