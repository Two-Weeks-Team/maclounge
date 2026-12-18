import Foundation
import XCTest
@testable import MacLoungeKit

/// T07: the fixed 15 GB watch and the stepwise share-and-trend pressure read the same synthetic disk records
/// (lounge/quality/storage_series.json), sampled every 5 seconds. What each raised, when, and the run-out it forecast is written for the
/// lounge's scorer (lounge.storage_compare) to STORAGE_COMPARE_OUT, or a temporary file. No real disk is read.
final class StoragePolicyComparisonTests: XCTestCase {
    struct Case: Decodable {
        let id: String
        let total: UInt64
        let points: [[Double]]
    }

    struct Series: Decodable { let cases: [Case] }

    struct Mark: Encodable {
        let t: Double
        let change: String
        let stage: String?
        let runsOut: Double?
        let free: UInt64
        var policy: Int?
    }

    struct Result: Encodable {
        let id: String
        let fixed: [Mark]
        let stepwise: [Mark]
    }

    static var fixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lounge/quality/storage_series.json")
    }

    func run(_ c: Case, interval: Double = 5) -> Result {
        var watch = StorageWatch()
        var pressure = StoragePressure()
        var trend = StorageTrend()
        var fixed: [Mark] = [], stepwise: [Mark] = []
        // A fixed 5-second sample for this comparison. The Mac app reads free space on every poll (about once a second,
        // MacLink.run) and re-reads its job record every 5 seconds; a 1-second sample can raise and end at other times
        // so the short-lived drop is also checked at the app's usual cadence.
        // Between two recorded points the free space moves in a straight line.
        var readings: [(Double, UInt64)] = []
        for (i, point) in c.points.enumerated() {
            let next = i + 1 < c.points.count ? c.points[i + 1] : [point[0] + 30, point[1]]
            for step in stride(from: 0.0, to: next[0] - point[0], by: interval) {
                let share = step / (next[0] - point[0])
                readings.append((point[0] + step, UInt64(point[1] + (next[1] - point[1]) * share)))
            }
        }
        for (now, free) in readings {
            switch watch.observe(free: free, now: now, date: Date(timeIntervalSince1970: now)) {
            case .opened?: fixed.append(Mark(t: now, change: "raised", stage: nil, runsOut: nil, free: free))
            case .resolved?: fixed.append(Mark(t: now, change: "ended", stage: nil, runsOut: nil, free: free))
            case nil: break
            }
            let sample = StorageSample(volume: "data", total: c.total, free: free, now: now,
                                       date: Date(timeIntervalSince1970: now))
            trend.add(sample)
            var runsOut: TimeInterval?
            if case let .runsOut(seconds, _, _) = trend.outlook(now: now) { runsOut = seconds }
            switch pressure.observe(sample, runsOut: runsOut) {
            case let .raised(alert)?:
                stepwise.append(Mark(t: now, change: "raised", stage: "\(alert.stage)", runsOut: runsOut, free: free,
                                     policy: alert.policy))
            case let .updated(alert)?:
                stepwise.append(Mark(t: now, change: "updated", stage: "\(alert.stage)", runsOut: runsOut, free: free))
            case let .lowered(alert)?:
                stepwise.append(Mark(t: now, change: "lowered", stage: "\(alert.stage)", runsOut: runsOut, free: free))
            case .ended?:
                stepwise.append(Mark(t: now, change: "ended", stage: nil, runsOut: runsOut, free: free))
            case nil: break
            }
        }
        return Result(id: c.id, fixed: fixed, stepwise: stepwise)
    }

    func testBothPoliciesReadTheSameRecordsAndAreWrittenForScoring() throws {
        let series = try JSONDecoder().decode(Series.self, from: Data(contentsOf: Self.fixture))
        XCTAssertEqual(series.cases.count, 7)
        let results = series.cases.map { run($0) }
        let dip = try XCTUnwrap(series.cases.first { $0.id == "dip" })
        for interval in [1.0, 5.0] {
            let changes = run(dip, interval: interval).stepwise
            XCTAssertTrue(changes.contains { $0.stage == "urgent" }, "show the current danger locally")
            XCTAssertFalse(changes.contains { $0.change == "raised" }, "short spike at \(interval)s")
            XCTAssertEqual(changes.last?.change, "ended")
        }
        let by = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
        // The Mac this was found on: the fixed watch stays silent at 19.96 GB of 994.66 GB; the share raises a warning.
        XCTAssertTrue(by["found"]!.fixed.isEmpty)
        XCTAssertEqual(by["found"]!.stepwise.first { $0.change == "raised" }?.stage, "warning")
        // Plenty of space: neither says anything.
        XCTAssertTrue(by["plenty"]!.fixed.isEmpty && by["plenty"]!.stepwise.filter { $0.change == "raised" }.isEmpty)
        let path = ProcessInfo.processInfo.environment["STORAGE_COMPARE_OUT"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("storage-compare.json").path
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(["spec": "lounge.storage_compare/v1"]).write(to: URL(fileURLWithPath: path + ".spec"))
        try encoder.encode(results).write(to: URL(fileURLWithPath: path))
    }
}
