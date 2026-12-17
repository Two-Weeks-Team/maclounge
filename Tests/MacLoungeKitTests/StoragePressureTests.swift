import Foundation
import XCTest
@testable import MacLoungeKit

final class StoragePressureTests: XCTestCase {
    // The Mac this was found on: 994.66 GB in all, 19.96 GB free (1 GB = 10^9 bytes).
    private let total: UInt64 = 994_660_000_000
    private let found: UInt64 = 19_960_000_000

    private func sample(_ free: UInt64?, at now: TimeInterval, total: UInt64? = 994_660_000_000, volume: String = "data")
        -> StorageSample {
        StorageSample(volume: volume, total: total, free: free, now: now, date: Date(timeIntervalSince1970: now))
    }

    func testTheOldWatchMissesNearly20GBFreeOfAlmost1TB() {
        // Kept as found: the 15 GB / 120 s level never opens at 19.96 GB, however long it lasts.
        var watch = StorageWatch()
        for second in stride(from: 0.0, through: 600, by: 1) {
            XCTAssertNil(watch.observe(free: found, now: second))
        }
    }

    func testTheSameMacIsAWarningByShareNotYetUrgent() {
        var pressure = StoragePressure()
        let ratio = Double(found) / Double(total)
        XCTAssertGreaterThan(ratio, 0.02, "just over 2 % before rounding")
        XCTAssertEqual(pressure.ratioStage(ratio), .warning)
        // One reading is not enough; the second within 5 s confirms the warning and raises it once.
        XCTAssertEqual(pressure.observe(sample(found, at: 0)).map(stage), .updated(.attention))
        guard case let .raised(alert) = pressure.observe(sample(found, at: 1)) else { return XCTFail("raised") }
        XCTAssertEqual(alert.stage, .warning)
        XCTAssertEqual(alert.reasons, [.ratio(stage: .warning, limit: 0.05)])
        XCTAssertEqual(alert.free, found)
        for second in stride(from: 2.0, through: 300, by: 1) {
            XCTAssertNil(pressure.observe(sample(found, at: second)), "one alert per stage and episode")
        }
    }

    func testEachLineJustAboveOnAndJustBelow() {
        let pressure = StoragePressure()
        let lines: [(Double, StorageStage)] = [(0.15, .attention), (0.10, .caution), (0.05, .warning), (0.02, .urgent)]
        for (line, stage) in lines {
            XCTAssertEqual(pressure.ratioStage(line + 0.0001), StorageStage(rawValue: stage.rawValue - 1), "above \(line)")
            XCTAssertEqual(pressure.ratioStage(line), stage, "on \(line)")
            XCTAssertEqual(pressure.ratioStage(line - 0.0001), stage, "below \(line)")
        }
    }

    func testUrgentIsImmediateCautionWaitsTwoMinutes() {
        var urgent = StoragePressure()
        guard case let .raised(alert) = urgent.observe(sample(19_000_000_000, at: 0)) else { return XCTFail() }
        XCTAssertEqual(alert.stage, .urgent)

        var caution = StoragePressure()
        let free: UInt64 = 90_000_000_000 // 9 %
        XCTAssertEqual(caution.observe(sample(free, at: 0)).map(stage), .updated(.attention))
        for second in stride(from: 1.0, through: 119, by: 1) { XCTAssertNil(caution.observe(sample(free, at: second))) }
        guard case let .raised(held) = caution.observe(sample(free, at: 120)) else { return XCTFail("caution at 120 s") }
        XCTAssertEqual(held.stage, .caution)
    }

    func testAGapOrMissingReadingRestartsHoldingAndConfirming() {
        var pressure = StoragePressure()
        _ = pressure.observe(sample(found, at: 0))
        XCTAssertNil(pressure.observe(sample(nil, at: 1)))
        // The reading after the missing one is the first again.
        XCTAssertNil(pressure.observe(sample(found, at: 2)))
        guard case .raised = pressure.observe(sample(found, at: 3)) else { return XCTFail() }

        var slept = StoragePressure()
        _ = slept.observe(sample(found, at: 0))
        XCTAssertNil(slept.observe(sample(found, at: 60)), "readings a minute apart confirm nothing")
    }

    func testAZeroOrMissingTotalSkipsTheShareButKeepsOtherReasons() {
        var pressure = StoragePressure(policy: StoragePolicy(target: 150_000_000_000))
        guard case let .updated(alert) = pressure.observe(sample(found, at: 0, total: 0)) else { return XCTFail() }
        XCTAssertEqual(alert.reasons, [.belowTarget(short: 130_040_000_000)])
        guard case let .raised(abs) = pressure.observe(sample(found, at: 1, total: nil), absolute: 15_000_000_000)
        else { return XCTFail() }
        XCTAssertEqual(abs.stage, .warning)
    }

    func testComingDownNeedsAMarginHeldTwoMinutesThenTheEpisodeEnds() {
        var pressure = StoragePressure()
        _ = pressure.observe(sample(found, at: 0))
        _ = pressure.observe(sample(found, at: 1))
        let episode = pressure.episode
        // Just above 5 % is not enough to come down.
        let barely: UInt64 = 50_300_000_000
        for second in stride(from: 2.0, through: 200, by: 1) { XCTAssertNil(pressure.observe(sample(barely, at: second))) }
        XCTAssertEqual(pressure.stage, .warning)
        // 6 % and more, for two minutes.
        let six: UInt64 = 60_000_000_000
        for second in stride(from: 201.0, through: 320, by: 1) { XCTAssertNil(pressure.observe(sample(six, at: second))) }
        guard case let .lowered(lower) = pressure.observe(sample(six, at: 321)) else { return XCTFail("lowered") }
        XCTAssertEqual(lower.episode, episode)
        XCTAssertLessThan(lower.stage, .warning)
        // All clear: the episode ends, and a later dip opens a new one.
        var change: StoragePressure.Change?
        for second in stride(from: 322.0, through: 800, by: 1) {
            change = pressure.observe(sample(400_000_000_000, at: second)) ?? change
        }
        XCTAssertEqual(change, .ended(episode: episode!))
        _ = pressure.observe(sample(found, at: 801))
        guard case let .raised(again) = pressure.observe(sample(found, at: 802)) else { return XCTFail() }
        XCTAssertNotEqual(again.episode, episode)
    }

    func testARiseRaisesAgainButTheSameStageDoesNot() {
        var pressure = StoragePressure()
        _ = pressure.observe(sample(found, at: 0))
        guard case .raised = pressure.observe(sample(found, at: 1)) else { return XCTFail() }
        guard case let .raised(up) = pressure.observe(sample(15_000_000_000, at: 2)) else { return XCTFail("urgent") }
        XCTAssertEqual(up.stage, .urgent)
        // More reasons at the same stage update the card.
        guard case let .updated(more) = pressure.observe(sample(15_000_000_000, at: 3), absolute: 15_000_000_000)
        else { return XCTFail() }
        XCTAssertTrue(more.reasons.contains(.absolute(threshold: 15_000_000_000)))
    }

    func testAShortForecastAndAJobThatWillNotFit() {
        var pressure = StoragePressure()
        guard case let .raised(soon) = pressure.observe(sample(400_000_000_000, at: 0), runsOut: 23 * 3600)
        else { return XCTFail() }
        XCTAssertEqual(soon.stage, .warning)
        var job = StoragePressure()
        guard case let .raised(big) = job.observe(sample(400_000_000_000, at: 0), job: 1_000_000_000_000)
        else { return XCTFail() }
        XCTAssertEqual(big.stage, .urgent)
        XCTAssertEqual(big.reasons, [.jobNeeds(bytes: 1_010_000_000_000)])
        var unknown = StoragePressure()
        XCTAssertEqual(unknown.observe(sample(400_000_000_000, at: 0), job: .some(nil)).map(stage), .updated(.attention))
    }

    func testAnotherVolumeStartsOver() {
        var pressure = StoragePressure()
        _ = pressure.observe(sample(found, at: 0))
        _ = pressure.observe(sample(found, at: 1))
        let episode = pressure.episode!
        XCTAssertEqual(pressure.observe(sample(found, at: 2, volume: "other")), .ended(episode: episode))
        XCTAssertEqual(pressure.stage, .clear)
    }

    func testTheMenuSaysTheStageWhatIsFreeAndWhy() {
        var pressure = StoragePressure()
        _ = pressure.observe(sample(found, at: 0))
        guard case let .raised(alert) = pressure.observe(sample(found, at: 1), runsOut: 4.6 * 3600) else { return XCTFail() }
        XCTAssertEqual(alert.title, "Disk Space Warning: 19.96 GB Free (2.0%)")
        XCTAssertEqual(alert.why, ["At or under 5% of the disk", "Runs out in about 5 hours at the current rate"])
    }

    private func stage(_ change: StoragePressure.Change) -> StageChange {
        switch change {
        case let .raised(a): .raised(a.stage)
        case let .updated(a): .updated(a.stage)
        case let .lowered(a): .lowered(a.stage)
        case .ended: .ended
        }
    }

    enum StageChange: Equatable { case raised(StorageStage), updated(StorageStage), lowered(StorageStage), ended }
}
