import AppKit
import Foundation
import SwiftUI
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
        XCTAssertTrue(lines.contains("현재 측정이 없어 감소율과 소진 시각을 알리지 않음"))
        XCTAssertTrue(lines.contains("현재 여유 측정이 없어 다음 작업 여유는 미상"))
        // A reading now, but nothing before it and no run of the job.
        let first = StorageAnswer.make(trend: StorageTrend(), now: 0, free: 50_000_000_000, total: total, target: nil, jobs: StorageJobs(),
                                       next: StorageJobKey(project: "app", tool: "xcodebuild")).lines(korean: true)
        XCTAssertTrue(first.contains("이전 측정이 없음 · 감소율과 소진 시간은 미상"), first.joined(separator: " | "))
        XCTAssertTrue(first.contains("다음 작업은 이력과 명시한 필요량이 없어 미상"))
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

    /// The supervisor's case: an hour falling 120 → 60 GB, then another volume with no reading. No time from the old
    /// volume is given, and why each part is unknown is said apart.
    func testAnotherVolumeWithoutAReadingGivesNoOldTime() {
        var trend = StorageTrend()
        for i in 0...60 { trend.add(StorageSample(volume: "a", total: total, free: UInt64(120 - i) * 1_000_000_000, now: Double(i * 60))) }
        let key = StorageJobKey(project: "fixture", tool: "demo")
        func lines(_ now: Double, _ free: UInt64?, _ jobs: StorageJobs?, _ volume: String) -> [String] {
            StorageAnswer.make(trend: trend, now: now, free: free, total: total, target: 150_000_000_000, jobs: jobs, next: key,
                               stated: 20_000_000_000, volume: volume).lines(korean: true)
        }
        XCTAssertTrue(lines(3600, 60_000_000_000, StorageJobs(), "a").contains { $0.contains("시간 뒤 소진") })
        // A reading missing on the same volume: no time either.
        let missing = lines(3660, nil, StorageJobs(), "a")
        XCTAssertFalse(missing.contains { $0.contains("소진") && !$0.contains("알리지 않음") }, missing.joined(separator: " | "))
        XCTAssertTrue(missing.contains("현재 측정이 없어 감소율과 소진 시각을 알리지 않음"))
        XCTAssertTrue(missing.contains("현재 측정이 없어 1시간 전과 비교할 수 없음"))
        XCTAssertTrue(missing.contains("현재 여유 측정이 없어 다음 작업 여유는 미상 (명시한 필요량 20.00GB)"))
        // Another volume, not read yet.
        trend.add(StorageSample(volume: "b", total: total, free: nil, now: 3660))
        let switched = lines(3660, nil, StorageJobs(), "b")
        XCTAssertFalse(switched.contains { $0.contains("시간 뒤 소진") }, switched.joined(separator: " | "))
        // Then read: too short to compare, and said why.
        trend.add(StorageSample(volume: "b", total: total, free: 200_000_000_000, now: 5460))
        let fresh = lines(5460, 200_000_000_000, StorageJobs(), "b")
        XCTAssertTrue(fresh.contains("볼륨이 바뀐 뒤 측정이 짧음 (가장 오래된 측정 0분 전) · 1시간 전과 비교할 수 없음"), fresh.joined(separator: " | "))
        XCTAssertTrue(fresh.contains("목표 150.00GB보다 50.00GB 많음"))
        // With the trend of the old volume given for the new one: not used.
        XCTAssertEqual(StorageAnswer.make(trend: trend, now: 5460, free: 1, total: total, target: nil, jobs: nil, volume: "c").outlook, .unknown)
        print("S08 volume switch:", switched.joined(separator: " | "))
    }

    /// A stated need does not hide why the room is unknown: a running job of unknown need, or no job record.
    func testWhyTheNextJobIsUnknownIsSaidApart() {
        let key = StorageJobKey(project: "fixture", tool: "demo")
        var running = StorageJobs()
        _ = running.start(StorageJobKey(project: "other", tool: "unknown"), free: 60_000_000_000)
        func line(_ jobs: StorageJobs?, _ stated: UInt64?) -> [String] {
            StorageAnswer.make(trend: StorageTrend(), now: 0, free: 60_000_000_000, total: total, target: nil, jobs: jobs, next: key,
                               stated: stated).lines(korean: true)
        }
        XCTAssertTrue(line(running, 20_000_000_000).contains("필요량을 모르는 작업이 진행 중이라 다음 작업 여유는 미상 (명시한 필요량 20.00GB)"))
        XCTAssertTrue(line(nil, 20_000_000_000).contains("작업 기록을 읽을 수 없어 진행 중 작업을 몰라 다음 작업 여유는 미상 (명시한 필요량 20.00GB)"))
        XCTAssertTrue(line(StorageJobs(), nil).contains("다음 작업은 이력과 명시한 필요량이 없어 미상"))
        XCTAssertTrue(line(StorageJobs(), 20_000_000_000).contains("다음 작업 예상 필요 30.00GB (예비 포함) · 끝난 뒤 여유 약 30.00GB"))
    }

    /// The goal is none by default, and is kept and cleared with the saved pressure state.
    func testTheGoalIsOffByDefaultAndSavedWithThePressure() throws {
        var pressure = StoragePressure()
        XCTAssertNil(pressure.policy.target)
        pressure.policy.target = 150_000_000_000
        var back = try JSONDecoder().decode(StoragePressure.self, from: JSONEncoder().encode(pressure))
        XCTAssertEqual(back.policy.target, 150_000_000_000)
        back.policy.target = nil
        let cleared = try JSONDecoder().decode(StoragePressure.self, from: JSONEncoder().encode(back))
        XCTAssertNil(cleared.policy.target)
        XCTAssertNil(DiskNowPanel.bytes(gigabytes: "abc"))
        XCTAssertNil(DiskNowPanel.bytes(gigabytes: "0"))
        XCTAssertEqual(DiskNowPanel.bytes(gigabytes: " 20 "), 20_000_000_000)
    }

    /// The supervisor's inputs: 60 GB free, a past peak of 10 GB, 10 GB reserve. Typed needs are read with their unit,
    /// a wrong one gives no judgement, and jobs that differ only by recording are named apart.
    func testTypedNeedsAndJobsThatDifferOnlyByRecording() {
        let gb: UInt64 = 1_000_000_000
        var jobs = StorageJobs()
        let off = StorageJobKey(project: "fixture", tool: "xcodebuild", version: "26", capture: "off")
        let on = StorageJobKey(project: "fixture", tool: "xcodebuild", version: "26", capture: "on")
        for (k, cost) in [(off, 10 * gb), (on, 90 * gb)] {
            let id = jobs.start(k, free: 200 * gb)
            jobs.observe(id, free: 200 * gb - cost)
            jobs.end(id, free: 200 * gb)
        }
        func last(_ key: StorageJobKey, _ typed: String) -> String {
            let need = DiskNowPanel.need(typed)
            var stated: UInt64?
            if case let .bytes(n) = need { stated = n }
            return StorageAnswer.make(trend: StorageTrend(), now: 0, free: 60 * gb, total: total, target: nil, jobs: jobs, next: key,
                                      stated: stated, statedInvalid: need == .invalid, statedAmbiguous: need == .ambiguous)
                .lines(korean: true).last!
        }
        XCTAssertEqual(DiskNowPanel.need(""), .empty)
        XCTAssertEqual(DiskNowPanel.need("80"), .bytes(80 * gb))
        XCTAssertEqual(DiskNowPanel.need("80GB"), .bytes(80 * gb))
        XCTAssertEqual(DiskNowPanel.need(" 80 gb "), .bytes(80 * gb))
        XCTAssertEqual(DiskNowPanel.need("80,5"), .bytes(80_500_000_000))
        XCTAssertEqual(DiskNowPanel.need("1.5TB"), .bytes(1_500 * gb))
        for bad in ["-2", "0", "abc", "80MB", "GB", "8,a"] { XCTAssertEqual(DiskNowPanel.need(bad), .invalid, bad) }
        XCTAssertEqual(last(off, ""), "다음 작업 예상 필요 20.00GB (예비 포함) · 끝난 뒤 여유 약 40.00GB")
        XCTAssertEqual(last(off, "80"), "다음 작업 예상 필요 90.00GB (예비 포함) · 30.00GB 부족할 수 있음")
        XCTAssertEqual(last(off, "80GB"), "다음 작업 예상 필요 90.00GB (예비 포함) · 30.00GB 부족할 수 있음")
        XCTAssertEqual(last(off, "-2"), "필요량 입력을 해석할 수 없어 다음 작업 여유를 판단하지 않음 (예: 80, 80GB, 1.5TB)")
        XCTAssertEqual(last(on, ""), "다음 작업 예상 필요 100.00GB (예비 포함) · 40.00GB 부족할 수 있음")
        // A first job with no history, checked by its need alone.
        XCTAssertEqual(last(.firstRun, "20"), "다음 작업 예상 필요 30.00GB (예비 포함) · 끝난 뒤 여유 약 30.00GB")
        XCTAssertEqual(last(.firstRun, ""), "새 작업은 필요량을 입력해야 여유를 판단할 수 있음")
        // The plan's own way of writing a thousand: asked to be written plainly, not read as 1 GB.
        for unclear in ["1,000GB", "1,000", "1,000,000", "8,0,0"] { XCTAssertEqual(DiskNowPanel.need(unclear), .ambiguous, unclear) }
        XCTAssertEqual(DiskNowPanel.need("1000GB"), .bytes(1_000 * gb))
        XCTAssertEqual(DiskNowPanel.need("1TB"), .bytes(1_000 * gb))
        XCTAssertEqual(DiskNowPanel.need("80,50"), .bytes(80_500_000_000))
        XCTAssertEqual(DiskNowPanel.need("0.0000000001GB"), .invalid)
        XCTAssertEqual(DiskNowPanel.need("0.001GB"), .bytes(1_000_000))
        XCTAssertEqual(last(.firstRun, "1000GB"), "다음 작업 예상 필요 1010.00GB (예비 포함) · 950.00GB 부족할 수 있음")
        XCTAssertEqual(last(.firstRun, "1TB"), "다음 작업 예상 필요 1010.00GB (예비 포함) · 950.00GB 부족할 수 있음")
        XCTAssertEqual(last(.firstRun, "1,000GB"), "필요량의 쉼표를 천 단위로 볼지 소수점으로 볼지 알 수 없어 판단을 보류함 (1000GB나 1TB처럼 적어 주세요)")
        XCTAssertEqual(last(.firstRun, "0.0000000001GB"), "필요량 입력을 해석할 수 없어 다음 작업 여유를 판단하지 않음 (예: 80, 80GB, 1.5TB)")
        let names = DiskNowPanel.labels([off, on, StorageJobKey(project: "other", tool: "swift")], korean: true)
        XCTAssertEqual(names[off], "fixture · xcodebuild · 26 (녹화 끔)")
        XCTAssertEqual(names[on], "fixture · xcodebuild · 26 (녹화 켬)")
        XCTAssertEqual(names[StorageJobKey(project: "other", tool: "swift")], "other · swift")
        let byPath = DiskNowPanel.labels([StorageJobKey(project: "a", tool: "t", path: "/Users/x/secret/one"),
                                          StorageJobKey(project: "a", tool: "t", path: "/Users/x/secret/two")], korean: true)
        XCTAssertEqual(Set(byPath.values), ["a · t (위치 1)", "a · t (위치 2)"])
        XCTAssertFalse(byPath.values.contains { $0.contains("secret") })
    }

    /// Draws the panel as the Mac settings show it, from synthetic lines, when MACLOUNGE_PICTURES names a folder.
    @MainActor func testDrawsDiskNow() throws {
        guard let out = ProcessInfo.processInfo.environment["MACLOUNGE_PICTURES"] else { throw XCTSkip("set MACLOUNGE_PICTURES") }
        let gb: UInt64 = 1_000_000_000
        var jobs = StorageJobs()
        let off = StorageJobKey(project: "app", tool: "xcodebuild", version: "26", capture: "off")
        let on = StorageJobKey(project: "app", tool: "xcodebuild", version: "26", capture: "on")
        for (k, cost) in [(off, 10 * gb), (on, 90 * gb)] {
            let id = jobs.start(k, free: 200 * gb)
            jobs.observe(id, free: 200 * gb - cost)
            jobs.end(id, free: 200 * gb)
        }
        var trend = StorageTrend()
        for i in 0...60 { trend.add(StorageSample(volume: "a", total: total, free: UInt64(120 - i) * gb, now: Double(i * 60))) }
        for (name, korean, typed) in [("disk-now-ko", true, "80GB"), ("disk-now-en", false, "80GB"), ("disk-now-invalid-ko", true, "-2"),
                                      ("disk-now-ambiguous-ko", true, "1,000GB")] {
            let need = DiskNowPanel.need(typed)
            var stated: UInt64?
            if case let .bytes(n) = need { stated = n }
            let lines = StorageAnswer.make(trend: trend, now: 3600, free: 60 * gb, total: total, target: 150 * gb, jobs: jobs,
                                           next: off, stated: stated, statedInvalid: need == .invalid,
                                           statedAmbiguous: need == .ambiguous, volume: "a").lines(korean: korean)
            let view = DiskNowPanel(korean: korean, lines: lines, goal: .constant(150 * gb), jobs: [off, on], job: .constant(off),
                                    need: .constant(typed))
                .padding(20).frame(width: 640, height: 300, alignment: .topLeading).background(Color.white)
            // Drawn by AppKit offscreen, so the native stepper and text field show as they do in the settings.
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: .aqua)
            host.frame = NSRect(x: 0, y: 0, width: 640, height: 300)
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
    }
}
