import Foundation
import XCTest
@testable import MacLoungeKit

final class StorageDiskTests: XCTestCase {
    private var p = StoragePressure()
    private var w = StorageWatch()
    private let gb: UInt64 = 1_000_000_000
    private var total: UInt64 = 200_000_000_000

    private func read(_ t: Int, _ free: UInt64?, volume: String = "A",
                      forecast: Double? = nil) -> StoragePressure.DiskChange {
        let s = StorageSample(volume: volume, total: total, free: free, now: Double(t),
                              date: Date(timeIntervalSince1970: Double(t)))
        return p.observeDisk(s, watch: &w, runsOut: forecast)
    }

    private func reload() throws {
        p = try JSONDecoder().decode(StoragePressure.self, from: JSONEncoder().encode(p))
        w = try JSONDecoder().decode(StorageWatch.self, from: JSONEncoder().encode(w))
    }

    func testFirstValid90AndNoRepeatAfterReload() throws {
        XCTAssertTrue(read(0, 20 * gb + 1).investigate)
        guard case .raised(let a) = read(1, 20 * gb).pressure else { return XCTFail() }
        XCTAssertEqual(a.stage, .caution)
        XCTAssertEqual(a.policy, 3)
        for t in 2...121 { XCTAssertNil(read(t, t == 2 ? 20 * gb - 1 : 20 * gb).pressure) }
        try reload()
        for t in 122...124 { XCTAssertNil(read(t, t == 123 ? 21 * gb : 20 * gb).pressure) }
        XCTAssertEqual(p.confirmedAlert?.cueID, a.cueID)
    }

    func testWatchAndRatioEnterTogether() {
        total = 100 * gb
        for t in 0..<120 { XCTAssertNil(read(t, 14 * gb).watch) }
        let result = read(120, 10 * gb)
        guard case .opened = result.watch, case .raised(let a) = result.pressure else { return XCTFail() }
        XCTAssertEqual(a.reasons, [.ratio(stage: .caution, limit: 0.10), .absolute(threshold: 15 * gb)])
        XCTAssertFalse(result.investigate)
        XCTAssertNil(read(121, 10 * gb).pressure)
    }

    func testQuietBoundariesMissingGapRestartAndVolume() throws {
        XCTAssertFalse(read(0, 60 * gb + 1).investigate)
        XCTAssertTrue(read(1, 60 * gb).investigate)
        XCTAssertFalse(read(2, 60 * gb - 1).investigate)
        try reload()
        XCTAssertFalse(read(3, 60 * gb).investigate)
        XCTAssertFalse(read(4, 60 * gb + 1).investigate)
        XCTAssertFalse(read(5, 60 * gb).investigate)
        XCTAssertFalse(read(6, nil).investigate)
        XCTAssertFalse(read(13, 60 * gb).investigate)
        XCTAssertTrue(read(14, 60 * gb, volume: "B").investigate)
        XCTAssertFalse(read(15, 60 * gb, volume: "B").investigate)
        XCTAssertNil(p.confirmedAlert)
    }

    func testRecoveryRearmsQuietAndQuestionIndependently() {
        let first = read(0, 20 * gb - 1)
        XCTAssertFalse(first.investigate)
        guard case .raised(let a) = first.pressure else { return XCTFail() }
        for t in 1...120 { XCTAssertNil(read(t, 80 * gb).pressure) }
        XCTAssertEqual(read(121, 80 * gb).pressure, .ended(episode: a.episode))
        XCTAssertTrue(read(122, 60 * gb).investigate)
        guard case .raised(let b) = read(123, 20 * gb).pressure else { return XCTFail() }
        XCTAssertNotEqual(a.episode, b.episode)
        XCTAssertNil(read(124, 20 * gb).pressure)
    }

    func testUnknownTotalStillAllowsAbsoluteWarning() {
        total = 0
        XCTAssertNil(read(0, nil).watch)
        for t in 1...120 {
            let result = read(t, 12 * gb)
            XCTAssertFalse(result.investigate)
            XCTAssertNil(result.pressure)
        }
        guard case .raised(let a) = read(121, 12 * gb).pressure else { return XCTFail() }
        XCTAssertEqual(a.reasons, [.absolute(threshold: 15 * gb)])
    }

    func testIndependentForecastWhileQuiet() {
        XCTAssertTrue(read(0, 60 * gb).investigate)
        guard case .raised(let a) = read(1, 60 * gb, forecast: 3600).pressure else { return XCTFail() }
        XCTAssertEqual(a.reasons, [.runsOut(hours: 1)])
        XCTAssertNil(read(2, 60 * gb, forecast: 3600).pressure)
    }

    func testLaterReasonsUpdateOneQuestionEvenAcrossRelaunch() throws {
        total = 100 * gb
        guard case .raised(let first) = read(0, 10 * gb).pressure else { return XCTFail() }
        for t in 1...119 { XCTAssertNil(read(t, 10 * gb).pressure) }
        guard case .updated(let both) = read(120, 10 * gb, forecast: 1800).pressure else { return XCTFail() }
        XCTAssertEqual(both.reasons, [.ratio(stage: .caution, limit: 0.10),
                                      .absolute(threshold: 15 * gb), .runsOut(hours: 0.5)])
        XCTAssertEqual(both.cueID, first.cueID)
        try reload()
        guard case .updated(let last) = read(121, 10 * gb).pressure else { return XCTFail() }
        XCTAssertEqual(last.cueID, first.cueID)
        XCTAssertEqual(last.reasons.count, 2)
    }

    func testReplacingAnOpenVolumeDoesNotDropFirstReadingOrCarryTheOldWatch() {
        total = 100 * gb
        for t in 0...120 { _ = read(t, 10 * gb) }
        let old = p.episode
        XCTAssertNotNil(w.openSuggestion)
        let result = read(121, 10 * gb, volume: "B")
        XCTAssertEqual(result.replacedEpisode, old)
        guard case .raised(let b) = result.pressure else { return XCTFail() }
        XCTAssertEqual(b.volume, "B")
        XCTAssertNotEqual(b.episode, old)
        XCTAssertNil(w.openSuggestion)
        XCTAssertEqual(b.reasons, [.ratio(stage: .caution, limit: 0.10)])
    }

    func testAbsoluteWatchRespectsStrictLimitAndConfiguredRecovery() {
        for (limit, free, recovery) in [(15 * gb, 15 * gb - 1, 17 * gb), (45 * gb, 40 * gb, 49_500_000_000)] {
            p = StoragePressure()
            w = StorageWatch(threshold: limit)
            total = limit == 15 * gb ? 40 * gb : 100 * gb
            for t in 0...120 { XCTAssertNil(read(t, limit).watch) }
            for t in 121...240 { XCTAssertNil(read(t, free).watch) }
            let low = read(241, free)
            guard case .opened(let id) = low.watch, case .raised(let a) = low.pressure else { return XCTFail() }
            XCTAssertEqual(a.reasons, [.absolute(threshold: limit)])
            XCTAssertNil(read(242, recovery - 1).watch)
            XCTAssertEqual(read(243, recovery).watch, .resolved(id))
        }
    }

    func testQuietDoesNotMaskTheAbsoluteWatch() {
        total = 40 * gb
        XCTAssertTrue(read(0, 12 * gb).investigate)
        for t in 1..<120 { XCTAssertNil(read(t, 12 * gb).pressure) }
        guard case .raised(let a) = read(120, 12 * gb).pressure else { return XCTFail() }
        XCTAssertEqual(a.reasons, [.absolute(threshold: 15 * gb)])
        XCTAssertNil(read(121, 12 * gb).pressure)
    }

    func testForecastThenRatioPreservesCueAndRealEscalation() {
        guard case .raised(let first) = read(0, 60 * gb, forecast: 300).pressure else { return XCTFail() }
        guard case .updated(let combined) = read(1, 20 * gb, forecast: 300).pressure else { return XCTFail() }
        XCTAssertEqual(first.cueID, combined.cueID)
        XCTAssertEqual(combined.reasons, [.ratio(stage: .caution, limit: 0.10), .runsOut(hours: 300.0 / 3600)])
        _ = read(2, 10 * gb)
        guard case .raised(let warning) = read(3, 10 * gb).pressure else { return XCTFail() }
        XCTAssertEqual(warning.stage, .warning)
        XCTAssertNotEqual(first.cueID, warning.cueID)
        guard case .raised(let urgent) = read(4, 4 * gb).pressure else { return XCTFail() }
        XCTAssertEqual(urgent.stage, .urgent)
    }

    func testUnknownTotalCannotRearmAfterSuddenDrop() throws {
        total = 1_000 * gb
        _ = read(0, 400 * gb)
        guard case .raised(let first) = read(1, 14 * gb).pressure else { return XCTFail() }
        XCTAssertEqual(first.stage, .caution)
        try reload()
        total = 0
        XCTAssertNil(read(2, 14 * gb).pressure)
        total = 1_000 * gb
        XCTAssertNil(read(3, 100 * gb).pressure)
        XCTAssertEqual(p.episode, first.episode)
    }

    func testQuietRecoveryRequiresContinuousValidSamples() {
        p.policy.recoveryHold = 2
        XCTAssertTrue(read(0, 60 * gb).investigate)
        _ = read(1, 62 * gb)
        _ = read(2, nil)
        _ = read(3, 62 * gb)
        _ = read(10, 62 * gb)
        XCTAssertFalse(read(11, 60 * gb).investigate)
        for t in 12...14 { _ = read(t, 62 * gb) }
        XCTAssertTrue(read(15, 60 * gb).investigate)
    }

    func testUrgentConfirmationDoesNotRepeatFirstQuestion() throws {
        total = 1_000 * gb
        _ = read(0, 400 * gb)
        guard case .raised(let first) = read(1, 14 * gb).pressure else { return XCTFail() }
        XCTAssertEqual(first.stage, .caution)
        try reload()
        for t in 2...45 { XCTAssertNil(read(t, 14 * gb).pressure) }
        guard case .raised(let urgent) = read(46, 14 * gb).pressure else { return XCTFail() }
        XCTAssertEqual(urgent.stage, .urgent)
        XCTAssertEqual(urgent.episode, first.episode)
        XCTAssertNil(read(47, 14 * gb).pressure)
    }

    func testV2RestorationDoesNotReannounceAnActiveWarning() throws {
        let s = StorageSample(volume: "A", total: total, free: 20 * gb, now: 0, date: .distantPast)
        guard case .raised(let first) = p.observe(s, runsOut: 3600) else { return XCTFail() }
        XCTAssertEqual(first.policy, 2)
        try reload()
        guard case .updated(let current) = read(1, 20 * gb, forecast: 3600).pressure else { return XCTFail() }
        XCTAssertEqual(current.policy, 3)
        XCTAssertTrue(current.cueID == first.cueID || current.higherCueIDs.contains(first.cueID))
        XCTAssertEqual(current.episode, first.episode)
    }
}
