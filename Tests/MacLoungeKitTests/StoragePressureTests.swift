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

    func testAbruptDropShowsImmediatelyButOnlyInterruptsIfItPersists() throws {
        var pressure = StoragePressure()
        _ = pressure.observe(sample(250_000_000_000, at: 0))
        for second in 1...45 {
            let change = pressure.observe(sample(14_000_000_000, at: Double(second)))
            if case .raised = change { XCTFail("unconfirmed rapid change"); break }
            XCTAssertEqual(pressure.alert?.stage, .urgent)
            XCTAssertTrue(pressure.delivered.isEmpty)
            XCTAssertNil(pressure.confirmedAlert)
        }
        var restored = try JSONDecoder().decode(StoragePressure.self, from: JSONEncoder().encode(pressure))
        guard case let .raised(alert) = restored.observe(sample(14_000_000_000, at: 46)) else {
            return XCTFail("persistent pressure must interrupt")
        }
        XCTAssertEqual(alert.stage, .urgent)
        XCTAssertEqual(restored.confirmedAlert, alert)
        XCTAssertNil(restored.observe(sample(14_000_000_000, at: 47)))
    }

    func testIndependentRisksAndBrokenContinuityEndTheShortConfirmation() {
        var initial = StoragePressure()
        _ = initial.observe(sample(250_000_000_000, at: 0))
        _ = initial.observe(sample(14_000_000_000, at: 1))
        for check in 0...5 {
            var pressure = initial
            if check == 5 { _ = pressure.observe(sample(nil, at: 2)) }
            let change = pressure.observe(sample(check == 0 ? 9_000_000_000 : 14_000_000_000, at: check == 4 ? 60 : 3),
                                          absolute: check == 1 ? 15_000_000_000 : nil,
                                          runsOut: check == 2 ? 120 : nil, job: check == 3 ? 20_000_000_000 : nil)
            guard case .raised = change else { return XCTFail("missed risk \(check)") }
        }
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

    func testARelaunchShowsTheSavedStageWithNewNumbersAndDoesNotAlertAgain() throws {
        var pressure = StoragePressure()
        _ = pressure.observe(sample(found, at: 0))
        _ = pressure.observe(sample(found, at: 1))
        var restored = try JSONDecoder().decode(StoragePressure.self, from: JSONEncoder().encode(pressure))
        XCTAssertEqual(restored.alert?.title, "Disk Space Warning: 19.96 GB Free (2.0%)", "shown before any new reading")
        for second in stride(from: 605.0, through: 905, by: 1) {
            if case .raised = restored.observe(sample(22_000_000_000, at: second)) { XCTFail("alerted again at \(second)") }
        }
        XCTAssertEqual(restored.stage, .warning)
        XCTAssertEqual(restored.alert?.free, 22_000_000_000, "the same stage shows the latest reading")
    }

    func testAReadingWithoutATotalIsNeitherRecoveryNorPartOfARun() {
        // Warning, no total, warning: the two warnings are not in a row.
        var gap = StoragePressure()
        _ = gap.observe(sample(found, at: 0))
        XCTAssertNil(gap.observe(sample(found, at: 1, total: nil)))
        XCTAssertNotEqual(gap.observe(sample(found, at: 2)).map(stage), .raised(.warning))
        XCTAssertLessThan(gap.stage, .warning)
        guard case .raised = gap.observe(sample(found, at: 3)) else { return XCTFail("confirmed by the next valid reading") }

        // Once raised, a reading with a zero total does not end the episode, so the same warning is not sent again.
        var raised = StoragePressure()
        _ = raised.observe(sample(found, at: 0))
        _ = raised.observe(sample(found, at: 1))
        let episode = raised.episode
        XCTAssertNil(raised.observe(sample(found, at: 2, total: 0)))
        for second in stride(from: 3.0, through: 10, by: 1) {
            if case .raised = raised.observe(sample(found, at: second)) { XCTFail("sent again at \(second)") }
        }
        XCTAssertEqual(raised.episode, episode)
        XCTAssertEqual(raised.stage, .warning)
    }

    func testAWithdrawnForecastTakesItsWarningAwayAtOnce() {
        // 12 % free is attention by share; a 30-minute forecast lifts it to a warning only while it holds.
        var pressure = StoragePressure()
        let twelve: UInt64 = 119_360_000_000
        guard case .raised = pressure.observe(sample(twelve, at: 0), runsOut: 1800) else { return XCTFail() }
        guard case let .lowered(lower) = pressure.observe(sample(twelve, at: 1)) else { return XCTFail("lowered") }
        XCTAssertEqual(lower.stage, .attention)
        XCTAssertEqual(lower.reasons, [.ratio(stage: .attention, limit: 0.15)])
        // A job that no longer needs the space goes just as fast.
        var job = StoragePressure()
        _ = job.observe(sample(400_000_000_000, at: 0), job: 1_000_000_000_000)
        _ = job.observe(sample(400_000_000_000, at: 1))
        XCTAssertEqual(job.stage, .clear)
    }

    func testTheMenuSaysTheStageWhatIsFreeAndWhy() {
        var pressure = StoragePressure()
        _ = pressure.observe(sample(found, at: 0))
        guard case let .raised(alert) = pressure.observe(sample(found, at: 1), runsOut: 4.6 * 3600) else { return XCTFail() }
        XCTAssertEqual(alert.title, "Disk Space Warning: 19.96 GB Free (2.0%)")
        XCTAssertEqual(alert.why, ["At or under 5% of the disk", "Runs out in about 5 hours at the current rate"])
    }

    func testTheLoungeReadsNumbersAndReasonsButNoPaths() {
        var pressure = StoragePressure()
        _ = pressure.observe(sample(found, at: 0))
        guard case let .raised(alert) = pressure.observe(sample(found, at: 1), runsOut: 4.6 * 3600) else { return XCTFail() }
        let text = StorageEvidence.pressure(alert, outlook: .runsOut(seconds: 4.6 * 3600, bytesPerHour: 5e9, window: 3600))
        XCTAssertTrue(text.contains("단계: 경고"))
        XCTAssertTrue(text.contains("여유: 19.96GB / 전체 994.66GB (2.0%)"))
        XCTAssertTrue(text.contains("사유: 여유가 전체의 5% 이하 (경고)"))
        XCTAssertTrue(text.contains("사유: 지금 속도면 약 4.6시간 뒤 소진"))
        XCTAssertTrue(text.contains("추세: 최근 1시간 기준 시간당 5.00GB 감소, 약 4.6시간 뒤 소진 예상"))
        var jobs = StorageJobs()
        let key = StorageJobKey(project: "maclounge", tool: "xcodebuild", version: "26", path: "/Users/someone/secret")
        let id = jobs.start(key, free: 30_000_000_000, stated: 15_000_000_000)
        jobs.observe(id, free: 25_000_000_000)
        let listed = StorageEvidence.jobs(jobs)
        XCTAssertTrue(listed.contains("진행 중: maclounge · xcodebuild · 26, 예상 15.00GB, 지금까지 5.00GB 사용"))
        XCTAssertTrue(listed.contains("남은 예상 사용량: 10.00GB"))
        XCTAssertFalse(listed.contains("/Users"), "no working path")
        XCTAssertFalse(text.contains("/Users") || text.contains("/Volumes"), "no path in the pressure text")

        // Anything that is not a short plain word stays on the Mac.
        var odd = StorageJobs()
        let strange = StorageJobKey(project: "/Users/fixture/PrivateProject", tool: "/opt/bin/example",
                                    version: "1\n2", os: "macOS")
        let run = odd.start(strange, free: 30_000_000_000, stated: 1_000_000_000)
        odd.end(run, free: 30_000_000_000, exitCode: 0)
        _ = odd.start(strange, free: 30_000_000_000, stated: 1_000_000_000)
        let safe = StorageEvidence.jobs(odd)
        XCTAssertFalse(safe.contains("/Users") || safe.contains("/opt") || safe.contains("PrivateProject"))
        XCTAssertFalse(safe.contains("1\n2"))
        XCTAssertTrue(safe.contains("진행 중: macOS (일부 이름 생략)"))
        XCTAssertTrue(safe.contains("완료: macOS (일부 이름 생략), 최대 0.00GB 사용, 성공"))
        XCTAssertEqual(StorageEvidence.jobsUnknown, "작업 기록: 읽지 못함 (진행 중 작업과 이력 모두 미상)")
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
