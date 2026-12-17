import Foundation
import XCTest
@testable import MacLoungeKit

final class StorageTrendTests: XCTestCase {
    private func feed(_ trend: inout StorageTrend, from start: TimeInterval, to end: TimeInterval, every step: TimeInterval = 60,
                      volume: String = "data", free: (TimeInterval) -> UInt64) {
        for t in stride(from: start, through: end, by: step) {
            trend.add(StorageSample(volume: volume, total: 994_660_000_000, free: free(t), now: t))
        }
    }

    func testASteadyDropForTwoHoursGivesATime() {
        var trend = StorageTrend()
        // 133.57 GB falling 5 GB an hour.
        feed(&trend, from: 0, to: 7200) { t in UInt64(133_570_000_000 - 5_000_000_000 * t / 3600) }
        guard case let .runsOut(seconds, perHour, window) = trend.outlook(now: 7200) else { return XCTFail() }
        XCTAssertEqual(perHour, 5_000_000_000, accuracy: 50_000_000)
        XCTAssertEqual(window, 3600)
        XCTAssertEqual(seconds / 3600, 123.57 / 5, accuracy: 0.2)
    }

    func testTooFewOrTooSparseReadingsSayNothing() {
        var short = StorageTrend()
        feed(&short, from: 0, to: 1200) { t in UInt64(100_000_000_000 - 1_000_000 * t) }
        XCTAssertEqual(short.outlook(now: 1200), .unknown, "20 minutes")
        var two = StorageTrend()
        two.add(StorageSample(volume: "data", total: 1, free: 133_570_000_000, now: 0))
        two.add(StorageSample(volume: "data", total: 1, free: 19_960_000_000, now: 600))
        XCTAssertEqual(two.outlook(now: 600), .unknown, "two readings set no time")
        var sparse = StorageTrend()
        // One reading every 10 minutes covers half the 5-minute buckets.
        feed(&sparse, from: 0, to: 3600, every: 600) { t in UInt64(100_000_000_000 - 1_000_000 * t) }
        XCTAssertEqual(sparse.outlook(now: 3600), .unknown)
    }

    func testAShortDipThatRecoversIsNotAForecast() {
        var small = StorageTrend()
        feed(&small, from: 0, to: 3600) { t in (1500...1800).contains(t) ? 99_500_000_000 : 100_000_000_000 }
        XCTAssertEqual(small.outlook(now: 3600), .steady)
        // A large dip that comes back reads as a cleanup: the stretch after it is too short to say anything.
        var large = StorageTrend()
        feed(&large, from: 0, to: 3600) { t in (1500...1800).contains(t) ? 80_000_000_000 : 100_000_000_000 }
        XCTAssertEqual(large.outlook(now: 3600), .unknown)
    }

    func testACleanupGapClockOrVolumeChangeStartsANewStretch() {
        var cleaned = StorageTrend()
        feed(&cleaned, from: 0, to: 3600) { t in UInt64(50_000_000_000 - 2_000_000 * t) }
        feed(&cleaned, from: 3660, to: 4800) { _ in 90_000_000_000 }
        XCTAssertEqual(cleaned.outlook(now: 4800), .unknown, "only the readings after the cleanup count")
        var slept = StorageTrend()
        feed(&slept, from: 0, to: 3600) { t in UInt64(50_000_000_000 - 2_000_000 * t) }
        feed(&slept, from: 7200, to: 8400) { t in UInt64(40_000_000_000 - 2_000_000 * (t - 7200)) }
        XCTAssertEqual(slept.outlook(now: 8400), .unknown)
        var other = StorageTrend()
        feed(&other, from: 0, to: 3600) { t in UInt64(50_000_000_000 - 2_000_000 * t) }
        feed(&other, from: 3660, to: 3720, volume: "external") { _ in 10_000_000_000 }
        XCTAssertEqual(other.outlook(now: 3720), .unknown)
    }

    func testAnHourDroppingInADayRisingGivesNoTime() {
        var trend = StorageTrend()
        // A day of slow growth, then a sharp drop in the last hour.
        feed(&trend, from: 0, to: 86_400, every: 120) { t in
            t < 82_800 ? UInt64(60_000_000_000 + 200_000 * t) : UInt64(60_000_000_000 + 200_000 * 82_800 - 6_000_000 * (t - 82_800))
        }
        guard case .dropping = trend.outlook(now: 86_400) else { return XCTFail("\(trend.outlook(now: 86_400))") }
    }
}

final class StorageJobsTests: XCTestCase {
    private let key = StorageJobKey(project: "maclounge", tool: "xcodebuild", version: "26", os: "18.5", model: "iPhone 16")

    func testNoHistoryAndNothingStatedIsUnknown() {
        XCTAssertEqual(StorageJobs().check(key, free: 500_000_000_000, reserve: 10_000_000_000), .unknown)
    }

    func testTheLargestOfTheLastTenPlusTheReserveAndWhatRunningJobsStillNeed() {
        var jobs = StorageJobs()
        for peak in [3, 8, 5] as [UInt64] {
            let id = jobs.start(key, free: 100_000_000_000)
            jobs.observe(free: 100_000_000_000 - peak * 1_000_000_000)
            jobs.end(id, free: 99_000_000_000)
        }
        XCTAssertEqual(jobs.expected(key), 8_000_000_000)
        XCTAssertEqual(jobs.check(key, free: 100_000_000_000, reserve: 10_000_000_000), .fits(need: 18_000_000_000))
        XCTAssertEqual(jobs.check(key, free: 18_000_000_000, reserve: 10_000_000_000), .short(need: 18_000_000_000))
        // A stated need above the history wins.
        XCTAssertEqual(jobs.check(key, stated: 1_000_000_000_000, free: 400_000_000_000, reserve: 10_000_000_000),
                       .short(need: 1_010_000_000_000))
        // A run under way still expects 8 GB of which it used 2.
        _ = jobs.start(key, free: 90_000_000_000)
        jobs.observe(free: 88_000_000_000)
        XCTAssertEqual(jobs.check(key, free: 100_000_000_000, reserve: 10_000_000_000), .fits(need: 24_000_000_000))
    }

    func testOnlyTheLastTenCountAndAllocationGrowthCounts() {
        var jobs = StorageJobs()
        let big = jobs.start(key, free: 100_000_000_000)
        jobs.end(big, free: 100_000_000_000, allocated: 40_000_000_000)
        XCTAssertEqual(jobs.expected(key), 40_000_000_000, "folders grew though free space came back")
        for _ in 0..<10 {
            let id = jobs.start(key, free: 100_000_000_000)
            jobs.observe(free: 99_000_000_000)
            jobs.end(id, free: 99_500_000_000)
        }
        XCTAssertEqual(jobs.expected(key), 1_000_000_000)
    }
}

final class StorageJobLedgerTests: XCTestCase {
    private let key = StorageJobKey(project: "maclounge", tool: "swift-build")

    private func ledger() throws -> StorageJobLedger {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return StorageJobLedger(url: dir.appendingPathComponent("StorageJobs.json"))
    }

    func testTheCheckSaysGoMayNotFitOrUnknownByExitCode() {
        XCTAssertEqual(StorageJobs.Check.fits(need: 1).exitCode, 0)
        XCTAssertEqual(StorageJobs.Check.short(need: 1).exitCode, 3)
        XCTAssertEqual(StorageJobs.Check.unknown.exitCode, 4)
        var jobs = StorageJobs()
        // As measured on this Mac: a stated 1,000 GB with 10 GB spare against 54.24 GB free.
        XCTAssertEqual(jobs.check(key, stated: 1_000_000_000_000, free: 54_240_000_000, reserve: 10_000_000_000),
                       .short(need: 1_010_000_000_000))
        jobs.start(key, free: 54_240_000_000, forced: true)
        XCTAssertTrue(jobs.runningUnknown)
    }

    func testARunSavedByOneHandleIsSeenAndReservedByAnother() throws {
        let first = try ledger()
        let second = StorageJobLedger(url: first.url)
        try first.update { jobs in
            let id = jobs.start(key, free: 100_000_000_000, stated: 20_000_000_000, pid: getpid())
            jobs.observe(id, free: 95_000_000_000)
        }
        let seen = try second.read()
        XCTAssertEqual(seen.running.count, 1)
        XCTAssertEqual(seen.reserved, 15_000_000_000, "20 GB expected, 5 GB already used")
        XCTAssertEqual(seen.check(key, stated: 20_000_000_000, free: 95_000_000_000, reserve: 10_000_000_000),
                       .fits(need: 45_000_000_000))
    }

    func testTwoJobsOnOneVolumeShareTheDropTheyBothSaw() {
        // 50 GB free; two jobs expected to use 15 GB each start together and free space falls to 45 GB: 5 GB used in
        // all, so 25 GB is still reserved, not 20.
        var jobs = StorageJobs()
        let start = Date(timeIntervalSince1970: 0)
        jobs.start(key, free: 50_000_000_000, stated: 15_000_000_000, date: start)
        jobs.start(key, free: 50_000_000_000, stated: 15_000_000_000, date: start.addingTimeInterval(1))
        jobs.observe(free: 45_000_000_000)
        XCTAssertEqual(jobs.reserved, 25_000_000_000)
        let other = StorageJobKey(project: "other", tool: "xcodebuild")
        XCTAssertEqual(jobs.check(other, stated: 12_000_000_000, free: 45_000_000_000, reserve: 10_000_000_000),
                       .short(need: 47_000_000_000))
        // Started one after the other: the first saw the whole drop, the second only its own part.
        var staggered = StorageJobs()
        let a = staggered.start(key, free: 50_000_000_000, stated: 15_000_000_000, date: start)
        staggered.observe(a, free: 45_000_000_000)
        let b = staggered.start(key, free: 45_000_000_000, stated: 15_000_000_000, date: start.addingTimeInterval(60))
        staggered.observe(a, free: 40_000_000_000)
        staggered.observe(b, free: 40_000_000_000)
        XCTAssertEqual(staggered.reserved, 20_000_000_000, "30 GB expected, 10 GB used since the first started")
    }

    func testARunWhoseProcessIsGoneIsNeitherRunningNorHistory() throws {
        let file = try ledger()
        try file.update { jobs in
            jobs.start(key, free: 100_000_000_000, stated: 50_000_000_000, pid: 999_999)
            let id = jobs.start(key, free: 100_000_000_000, pid: getpid())
            jobs.end(id, free: 99_000_000_000)
        }
        let jobs = try file.read()
        XCTAssertTrue(jobs.running.isEmpty)
        XCTAssertEqual(jobs.abandoned.count, 1)
        XCTAssertEqual(jobs.reserved, 0)
        XCTAssertEqual(jobs.expected(key), 1_000_000_000, "only the finished run counts")
    }

    func testACutShortOrUnknownFileIsLeftAsItIsAndStopsTheChange() throws {
        for body in [Data("{\"done\":[".utf8), Data("{\"version\":99,\"history\":[\"preserve-me\"]}".utf8)] {
            let file = try ledger()
            try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: file.url)
            XCTAssertThrowsError(try file.read())
            XCTAssertThrowsError(try file.update { $0.start(key, free: 1, pid: getpid()) })
            XCTAssertEqual(try Data(contentsOf: file.url), body, "the bytes stay")
        }
        // No file yet is simply no jobs.
        XCTAssertEqual(try ledger().read(), StorageJobs())
    }

    func testFieldsThisVersionDoesNotKnowAreNeverWrittenOver() throws {
        let file = try ledger()
        try file.update { jobs in
            let id = jobs.start(key, free: 60_000_000_000, stated: 1_000_000_000, pid: getpid())
            jobs.end(id, free: 59_000_000_000, exitCode: 0)
        }
        // A change that changes nothing (a check, a refused job) leaves the bytes as they were.
        let saved = try Data(contentsOf: file.url)
        try file.update { _ in }
        XCTAssertEqual(try Data(contentsOf: file.url), saved)
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        var nested = plain
        var run = try XCTUnwrap((plain["done"] as? [[String: Any]])?.first)
        run["otherRunData"] = "preserve-me"
        nested["done"] = [run]
        for changed in [plain.merging(["version": 99]) { $1 }, plain.merging(["otherData": "preserve-me"]) { $1 }, nested] {
            let body = try JSONSerialization.data(withJSONObject: changed)
            try body.write(to: file.url)
            XCTAssertNoThrow(try file.read(), "still read for a check")
            try file.update { _ in }
            XCTAssertEqual(try Data(contentsOf: file.url), body, "nothing changed, nothing written")
            XCTAssertThrowsError(try file.update { $0.start(key, free: 1, pid: getpid()) })
            XCTAssertEqual(try Data(contentsOf: file.url), body, "a real change stops instead of dropping the field")
        }
    }

    func testAJobRunningWithNothingKnownLeavesTheNextCheckUnknown() {
        var jobs = StorageJobs()
        jobs.start(key, free: 50_000_000_000, pid: getpid(), forced: true)
        XCTAssertEqual(jobs.reserved, 0)
        XCTAssertEqual(jobs.check(key, stated: 1_000_000_000, free: 50_000_000_000, reserve: 10_000_000_000), .unknown)
    }

    func testFailedRunsAloneDoNotSetTheExpectedNeed() {
        var jobs = StorageJobs()
        let failed = jobs.start(key, free: 50_000_000_000, forced: true)
        jobs.end(failed, free: 50_000_000_000, exitCode: 7)
        XCTAssertNil(jobs.expected(key), "an early failure says nothing about what a full run needs")
        XCTAssertEqual(jobs.check(key, free: 50_000_000_000, reserve: 10_000_000_000), .unknown)
        XCTAssertEqual(jobs.done.first?.exitCode, 7, "kept in the history")
        let ok = jobs.start(key, free: 50_000_000_000)
        jobs.observe(ok, free: 48_000_000_000)
        jobs.end(ok, free: 49_000_000_000, exitCode: 0)
        let big = jobs.start(key, free: 50_000_000_000)
        jobs.observe(big, free: 40_000_000_000)
        jobs.end(big, free: 50_000_000_000, exitCode: 65)
        XCTAssertEqual(jobs.expected(key), 10_000_000_000, "with a success on record, a failed run that used more counts")
    }

    func testDatesAndRunDetailsSurviveSaving() throws {
        let file = try ledger()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try file.update { jobs in
            let id = jobs.start(key, free: 80_000_000_000, pid: getpid(), forced: true, every: 1, date: start)
            jobs.end(id, free: 79_000_000_000, exitCode: 65, date: start.addingTimeInterval(30))
        }
        let run = try XCTUnwrap(try file.read().done.first)
        XCTAssertEqual(run.startedAt, start)
        XCTAssertEqual(run.endedAt, start.addingTimeInterval(30))
        XCTAssertEqual(run.exitCode, 65)
        XCTAssertTrue(run.forced)
        XCTAssertEqual(run.every, 1)
    }
}
