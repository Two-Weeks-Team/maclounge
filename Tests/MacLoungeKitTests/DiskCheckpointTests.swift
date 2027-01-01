import XCTest
@testable import MacLoungeKit

final class DiskCheckpointTests: XCTestCase {
    private let gb: UInt64 = 1_000_000_000
    private let encoder = JSONEncoder()

    private func load(_ data: Data) throws -> DiskCheckpoint {
        try .load(combined: data, legacyWatch: { XCTFail(); return nil }, legacyPressure: { XCTFail(); return nil })
    }

    func testOnlyMigrateWhenAbsentAndNeverCombineGenerations() throws {
        let watch = StorageWatch(threshold: 25 * gb)
        var pressure = StoragePressure(policy: .init(target: 32 * gb))
        for version in 1...3 {
            pressure.policy.version = version
            let state = try DiskCheckpoint.load(combined: nil, legacyWatch: { try self.encoder.encode(watch) },
                                                legacyPressure: { try self.encoder.encode(pressure) })
            XCTAssertEqual(state.watch.threshold, 25 * gb)
            XCTAssertEqual(state.pressure.policy.target, 32 * gb)
            XCTAssertEqual(try load(encoder.encode(state)).pressure, pressure)
        }
        pressure.policy.target = 47 * gb
        let combined = try encoder.encode(DiskCheckpoint(watch: watch, pressure: pressure))
        pressure.policy.target = 51 * gb
        let reopened = try load(combined)
        XCTAssertEqual(reopened.pressure.policy.target, 47 * gb)
        XCTAssertNotEqual(reopened.pressure.policy.target, pressure.policy.target)
        XCTAssertThrowsError(try load(Data()))
    }

    func testDoNotReplaceUnrecognizedPreferencesWithDefaults() throws {
        let pressure = StoragePressure(policy: .init(target: 32 * gb))
        for watch in ["{}", #"{"threshold":18446744073709551615}"#, #"{"threshold":31}"#, #"{"threshold":25000000000,"notice":"bad"}"#] {
            XCTAssertThrowsError(try DiskCheckpoint.load(combined: nil, legacyWatch: { Data(watch.utf8) },
                                                          legacyPressure: { nil }), watch)
        }
        let bytes = try encoder.encode(DiskCheckpoint(watch: StorageWatch(), pressure: pressure))
        var next = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        next["version"] = 4
        XCTAssertThrowsError(try load(JSONSerialization.data(withJSONObject: next)))
        var future = pressure
        future.policy.version = 4
        XCTAssertThrowsError(try load(encoder.encode(DiskCheckpoint(watch: StorageWatch(), pressure: future))))
        XCTAssertThrowsError(try DiskCheckpoint.load(combined: nil, legacyWatch: { nil },
                                                      legacyPressure: { try self.encoder.encode(future) }))
    }

    func testRestartCannotProveAnUnsavedChoiceFromTheLastGoodBytes() throws {
        let state = DiskCheckpoint(watch: .init(threshold: 25 * gb), pressure: .init(policy: .init(target: 32 * gb)))
        let checkpoint = try encoder.encode(state)
        let saved = DiskSettingsSave.current(goal: 32 * gb, threshold: 25 * gb)
        XCTAssertEqual(saved.afterFailure(goal: nil, threshold: 25 * gb),
                       .retrying(previousGoal: 32 * gb, previousThreshold: 25 * gb))
        XCTAssertEqual(try load(checkpoint).pressure.policy.target, 32 * gb)
    }
}
