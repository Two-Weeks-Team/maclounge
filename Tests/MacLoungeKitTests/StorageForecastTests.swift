import Foundation
import XCTest
@testable import MacLoungeKit

/// The S08 cases on a synthetic clock (one reading a minute): nothing here reads or writes the real disk.
final class StorageForecastTests: XCTestCase {
    let total: UInt64 = 994_662_416_384
    let gb = 1_000_000_000.0

    private func sample(_ free: Double, _ now: TimeInterval) -> StorageSample {
        StorageSample(volume: "synthetic", total: total, free: UInt64(max(free, 0)), now: now)
    }

    /// Feeds readings and returns, for each minute, the outlook; also the stage the pressure reached.
    private func run(_ freeAt: (TimeInterval) -> Double, minutes: Int, target: UInt64? = nil)
        -> (outlooks: [(TimeInterval, StorageTrend.Outlook)], trend: StorageTrend, pressure: StoragePressure) {
        var trend = StorageTrend()
        var pressure = StoragePressure(policy: StoragePolicy(target: target))
        var out: [(TimeInterval, StorageTrend.Outlook)] = []
        for m in 0...minutes {
            let now = TimeInterval(m * 60) + 1_000
            let s = sample(freeAt(now - 1_000), now)
            trend.add(s)
            let o = trend.outlook(now: now)
            var runsOut: TimeInterval?
            if case let .runsOut(seconds, _, _) = o { runsOut = seconds }
            _ = pressure.observe(s, runsOut: runsOut)
            out.append((now, o))
        }
        return (out, trend, pressure)
    }

    /// 133.57 GB falling steadily to 19.96 GB over three hours: a time is given within the hour, and it lands close.
    func testASharpSteadyDropGivesATimeThatLandsClose() throws {
        let start = 133.57 * gb, end = 19.96 * gb, span = 3.0 * 3600
        let perSecond = (start - end) / span
        let truth = start / perSecond  // seconds from the start until nothing is free
        let r = run({ start - perSecond * $0 }, minutes: 180)
        let forecasts = r.outlooks.compactMap { now, o -> (TimeInterval, Double)? in
            if case let .runsOut(seconds, _, _) = o { return (now - 1_000, now - 1_000 + seconds) }
            return nil
        }
        let first = try XCTUnwrap(forecasts.first)
        XCTAssertLessThanOrEqual(first.0, 3600, "a time within the first hour of readings")
        let worst = forecasts.map { abs($0.1 - truth) / truth }.max() ?? 1
        XCTAssertLessThan(worst, 0.05, "every time given is within 5% of when it would really run out")
        // 19.96 GB of 994.66 GB is 2.007%: just above the 2% line, so a warning (raised by the share and the forecast).
        XCTAssertEqual(r.pressure.alert?.stage, .warning)
        let answer = StorageAnswer.make(trend: r.trend, now: r.outlooks.last!.0, free: UInt64(end), total: total, target: nil, jobs: StorageJobs())
        print(String(format: "S08 sharp drop: first forecast after %.0f min, worst error %.2f%%, %d forecasts", first.0 / 60, worst * 100, forecasts.count))
        print(answer.lines(korean: true).joined(separator: " | "))
        XCTAssertTrue(answer.lines(korean: true).contains { $0.hasPrefix("60분 전 ") && $0.contains("감소") })
        XCTAssertTrue(answer.lines(korean: true).contains { $0.contains("시간 뒤 소진") && $0.contains("중앙값") })
    }

    /// Use that stays level with small noise for a day: no time close enough to warn about, and no trend warning.
    /// A slope the noise leaves can still give a far-off time; that is counted and shown, not hidden.
    func testLevelUseNeverWarns() {
        let r = run({ 133.57 * self.gb + sin($0 / 97) * 0.3 * self.gb }, minutes: 26 * 60)
        let times = r.outlooks.compactMap { o -> TimeInterval? in if case let .runsOut(s, _, _) = o.1 { return s } else { return nil } }
        let alarms = times.filter { $0 < StoragePolicy().runsOutWithin }.count
        XCTAssertEqual(alarms, 0)
        XCTAssertFalse(r.pressure.alert?.reasons.contains { if case .runsOut = $0 { return true } else { return false } } ?? false)
        let answer = StorageAnswer.make(trend: r.trend, now: r.outlooks.last!.0, free: UInt64(133.57 * gb), total: total, target: nil, jobs: nil)
        XCTAssertFalse(answer.lines(korean: true).contains { $0.contains("시간 뒤 소진") }, answer.lines(korean: true).joined(separator: " | "))
        print(String(format: "S08 level use: %d far-off times (nearest %.0f h), %d within 24 h, in 26 h", times.count,
                     (times.min() ?? 0) / 3600, alarms))
    }

    /// A drop, then a cleanup that frees 60 GB, then level: the time from before the cleanup is not carried over.
    func testARecoveryStartsOver() {
        let r = run({ t in
            t < 7200 ? 133.57 * self.gb - 20 * self.gb * t / 3600 : 153.57 * self.gb - 40 * self.gb + 0  // 113.57 after a 60 GB cleanup
        }, minutes: 5 * 60)
        let after = r.outlooks.filter { $0.0 - 1_000 > 7200 }
        let alarms = after.filter { if case .runsOut = $0.1 { return true } else { return false } }.count
        XCTAssertEqual(alarms, 0)
        if case .runsOut = r.outlooks.first(where: { $0.0 - 1_000 > 7200 })!.1 { XCTFail("carried over") }
        print("S08 recovery: \(alarms) forecasts after the cleanup")
    }

    /// No readings, no jobs known: every part says it cannot tell instead of guessing.
    func testNoHistorySaysUnknown() {
        let answer = StorageAnswer.make(trend: StorageTrend(), now: 0, free: nil, total: total, target: nil, jobs: nil,
                                        next: StorageJobKey(project: "app", tool: "xcodebuild"))
        let lines = answer.lines(korean: true)
        XCTAssertEqual(answer.outlook, .unknown)
        XCTAssertEqual(answer.next, .unknown)
        XCTAssertTrue(lines.contains("지금 여유: 측정 없음"))
        XCTAssertTrue(lines.contains("측정이 부족해 감소율과 소진 시간은 미상"))
        XCTAssertTrue(lines.contains("다음 작업은 이력과 명시한 필요량이 없어 미상"))
    }

    /// The person's own goal of 150 GB: how far below it is said, and it is a reason of its own.
    func testTheirGoalIsComparedAndGivesAReason() {
        let goal: UInt64 = 150_000_000_000
        let r = run({ _ in 133.57 * self.gb }, minutes: 10, target: goal)
        XCTAssertTrue(r.pressure.alert?.reasons.contains(.belowTarget(short: goal - UInt64(133.57 * gb))) ?? false)
        let answer = StorageAnswer.make(trend: r.trend, now: r.outlooks.last!.0, free: UInt64(133.57 * gb), total: total, target: goal, jobs: nil)
        XCTAssertTrue(answer.lines(korean: true).contains("목표 150.00GB까지 16.43GB 부족"), answer.lines(korean: true).joined(separator: " | "))
        let above = StorageAnswer.make(trend: r.trend, now: r.outlooks.last!.0, free: 160_000_000_000, total: total, target: goal, jobs: nil)
        XCTAssertTrue(above.lines(korean: false).contains("Goal 150.00GB: 10.00GB above"))
    }

    /// Two jobs running at once on the volume: the drop they both saw counts once, and the next job is judged against
    /// what they still expect.
    func testJobsRunningTogetherAndTheNextOne() {
        var jobs = StorageJobs()
        let key = StorageJobKey(project: "app", tool: "xcodebuild", version: "26")
        let past = jobs.start(key, free: 200_000_000_000)
        jobs.observe(past, free: 170_000_000_000)
        jobs.end(past, free: 195_000_000_000)
        let other = StorageJobKey(project: "lib", tool: "swift")
        let a = jobs.start(other, free: 133_570_000_000, stated: 40_000_000_000)
        let b = jobs.start(StorageJobKey(project: "web", tool: "npm"), free: 133_570_000_000, stated: 40_000_000_000)
        jobs.observe(a, free: 113_570_000_000)
        jobs.observe(b, free: 113_570_000_000)
        XCTAssertEqual(jobs.reserved, 60_000_000_000, "80 GB expected, 20 GB already used, counted once")
        let answer = StorageAnswer.make(trend: StorageTrend(), now: 0, free: 113_570_000_000, total: total, target: nil, jobs: jobs, next: key)
        // 30 GB past peak + 10 GB reserve + 60 GB still expected = 100 GB of 113.57 GB.
        XCTAssertEqual(answer.next, .fits(need: 100_000_000_000))
        let lines = answer.lines(korean: true)
        XCTAssertTrue(lines.contains("진행 중 작업이 더 쓸 것으로 예상: 60.00GB"), lines.joined(separator: " | "))
        XCTAssertTrue(lines.contains("다음 작업 예상 필요 100.00GB (예비 포함) · 끝난 뒤 여유 약 13.57GB"))
        let tight = StorageAnswer.make(trend: StorageTrend(), now: 0, free: 90_000_000_000, total: total, target: nil, jobs: jobs, next: key)
        XCTAssertEqual(tight.next, .short(need: 100_000_000_000))
        XCTAssertTrue(tight.lines(korean: true).contains("다음 작업 예상 필요 100.00GB (예비 포함) · 10.00GB 부족할 수 있음"))
    }
}
