import Foundation
import XCTest
@testable import MacLoungeKit

final class MemoryHistoryTests: XCTestCase {
    func testLegacyMetricWithoutPressureDecodesAsUnavailable() throws {
        let json = Data(#"{"cpuPercent":4,"memoryUsed":5,"memoryTotal":10,"diskFree":40}"#.utf8)
        let metrics = try JSONDecoder().decode(Metrics.self, from: json)
        XCTAssertNil(metrics.memoryPressure)
        XCTAssertEqual(metrics.memoryUsed, 5)
        XCTAssertEqual(metrics.diskFree, 40)
        XCTAssertNil(metrics.diskTotal)
    }

    func testDiskTotalIsOptionalOnTheWireAndBothSizesFollowSharing() throws {
        struct LegacyMetrics: Decodable {
            let diskFree: UInt64?
        }
        let metrics = Metrics(cpuPercent: 37, memoryUsed: 5, memoryTotal: 10,
                              diskFree: 40, memoryPressure: .warning, diskTotal: 100)
        let encoded = try JSONEncoder().encode(metrics)
        XCTAssertEqual(try JSONDecoder().decode(Metrics.self, from: encoded), metrics)
        XCTAssertEqual(try JSONDecoder().decode(LegacyMetrics.self, from: encoded).diskFree, 40)

        let hidden = metrics.withoutDiskSpace()
        XCTAssertNil(hidden.diskFree)
        XCTAssertNil(hidden.diskTotal)
        XCTAssertEqual(hidden.cpuPercent, metrics.cpuPercent)
        XCTAssertEqual(hidden.memoryUsed, metrics.memoryUsed)
        XCTAssertEqual(hidden.memoryPressure, metrics.memoryPressure)
        let hiddenFields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(hidden)) as? [String: Any])
        XCTAssertNil(hiddenFields["diskFree"])
        XCTAssertNil(hiddenFields["diskTotal"])
    }

    func testCPUHistoryKeepsValidPercentagesAndGaps() {
        var history = MetricsHistory()
        let readings: [(TimeInterval, Double?)] = [
            (10, 0), (11, nil), (12, 100), (13, -1), (14, 101), (15, .infinity), (20, 37),
        ]
        for (time, cpu) in readings {
            history.record(Metrics(cpuPercent: cpu, memoryUsed: 5, memoryTotal: 10, diskFree: nil), at: time)
        }
        history.endSegment()
        history.record(Metrics(cpuPercent: 58, memoryUsed: nil, memoryTotal: 10, diskFree: nil), at: 21)

        let samples = history.samples(in: .tenMinutes, at: 21)
        XCTAssertEqual(samples.map(\.cpuPercent), [0, nil, 100, nil, nil, nil, 37, 58])
        XCTAssertEqual(samples.map(\.breakBefore), [true, false, false, false, false, false, true, true])
    }

    func testDispatchPressureFlagsMapToReportedStages() {
        XCTAssertNil(MemoryPressure(systemFlags: 0))
        XCTAssertNil(MemoryPressure(systemFlags: 8))
        XCTAssertNil(MemoryPressure(systemFlags: 9))
        XCTAssertEqual(MemoryPressure(systemFlags: 1), .normal)
        XCTAssertEqual(MemoryPressure(systemFlags: 2), .warning)
        XCTAssertEqual(MemoryPressure(systemFlags: 4), .critical)
        XCTAssertEqual(MemoryPressure(systemFlags: 7), .critical)
    }

    func testChangingPressureAndMissingSamplesKeepUnobservedIntervalsBlank() {
        var history = MemoryHistory()
        history.record(metrics(.normal), at: 10)
        history.record(metrics(.warning), at: 11)
        history.record(metrics(nil, used: nil), at: 12)
        history.record(metrics(.critical), at: 13)
        history.record(metrics(.normal), at: 18)
        history.endSegment()
        history.record(metrics(.warning), at: 19)

        let samples = history.samples(in: .tenMinutes, at: 20)
        XCTAssertEqual(samples.map(\.pressure), [.normal, .warning, nil, .critical, .normal, .warning])
        XCTAssertNil(samples[2].usage)
        XCTAssertEqual(samples.map(\.breakBefore), [true, false, false, false, true, true])
    }

    func testRetentionAndRangeSelectionUseOneHourAndBoundTheSampleCount() {
        var history = MemoryHistory()
        for second in 1...7_200 {
            history.record(metrics(.normal), at: Double(second))
            history.record(metrics(.warning), at: Double(second) + 0.5)
        }

        let now = 7_200.5
        XCTAssertEqual(history.samples(in: .tenMinutes, at: now).count, 601)
        XCTAssertEqual(history.samples(in: .thirtyMinutes, at: now).count, 1_801)
        XCTAssertEqual(history.samples(in: .oneHour, at: now).count, 3_601)
        XCTAssertEqual(history.samples(in: .oneHour, at: now).first?.receivedAt, 3_600.5)
        XCTAssertTrue(history.samples(in: .oneHour, at: 12_000).isEmpty)
        XCTAssertEqual(HistoryRange.defaultRange, .tenMinutes)
    }

    private func metrics(_ pressure: MemoryPressure?, used: UInt64? = 5) -> Metrics {
        Metrics(cpuPercent: nil, memoryUsed: used, memoryTotal: 10, diskFree: nil, memoryPressure: pressure)
    }
}
