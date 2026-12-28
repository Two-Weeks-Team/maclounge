import Foundation
import MacLoungeKit
import XCTest

final class UsageGraphTests: XCTestCase {
    private var history = MetricsHistory()

    private func record(_ time: TimeInterval, cpu: Double? = nil, used: UInt64? = nil,
                        total: UInt64 = 10, pressure: MemoryPressure? = nil) {
        history.record(Metrics(cpuPercent: cpu, memoryUsed: used, memoryTotal: total, diskFree: nil,
                               memoryPressure: pressure), at: time)
    }

    private func screen(_ time: TimeInterval, memory: Bool = false, range: HistoryRange = .tenMinutes,
                        status: ConnectionStatus = .live) -> UsageHistory {
        UsageHistory(history: history, range: range, memory: memory, now: time, status: status)
    }

    func testWaitingCollectingAndMissingHaveNoScaleOrReading() {
        let waiting = screen(100, status: .waiting)
        XCTAssertTrue(waiting.isStarting)
        XCTAssertEqual(waiting.caption, "Waiting for Mac")
        XCTAssertEqual(waiting.accessibilityValue, "10 min, 0 readings, Waiting for Mac")
        XCTAssertEqual(screen(100).caption, "Collecting readings…")
        record(101, cpu: 0)
        record(102, cpu: 37)
        let memory = screen(102, memory: true)
        XCTAssertEqual(memory.caption, "No memory readings")
        XCTAssertEqual(memory.accessibilityValue, "10 min, 0 readings, unavailable")
        XCTAssertFalse(memory.isStarting)
        XCTAssertNil(memory.percent)
        XCTAssertTrue(memory.points.isEmpty)
        XCTAssertEqual(screen(703, status: .stale).caption, "No CPU readings")
    }

    func testZeroIsOneReadingAndAnActualPointAtTheRightEdge() throws {
        record(101, cpu: 0)
        let first = screen(101)
        XCTAssertEqual(first.caption, "Current")
        XCTAssertEqual(first.percent, 0)
        XCTAssertEqual(first.accessibilityValue, "10 min, 0 to 100 percent, 1 reading, now 0 percent")
        XCTAssertEqual(first.points.count, 1)
        let point = try XCTUnwrap(first.points.first)
        XCTAssertTrue(point.startsSegment)
        XCTAssertEqual(point.position(in: CGSize(width: 160, height: 60)), CGPoint(x: 156, y: 56))
        record(102, cpu: 37)
        record(103, used: 0)
        let memory = screen(103, memory: true)
        XCTAssertEqual(memory.points.count, 1)
        XCTAssertEqual(memory.accessibilityValue, first.accessibilityValue)
        let cpu = screen(103)
        XCTAssertEqual(cpu.caption, "Previous")
        XCTAssertEqual(cpu.accessibilityValue,
                       "10 min, 0 to 100 percent, 2 readings, last 37 percent, current unavailable")
        XCTAssertLessThan(try XCTUnwrap(cpu.points.last).timeFraction, 1)
    }

    func testFreshnessNeedsTheLinkAndTheLatestSampleForTheSelectedMetric() {
        record(100, cpu: 50, used: 0, pressure: .warning)
        XCTAssertTrue(screen(104.999).isCurrent)
        XCTAssertEqual(screen(104.999).recent?.pressure, .warning)
        for stale in [screen(105), screen(101, status: .stale), screen(101, status: .waiting)] {
            XCTAssertFalse(stale.isCurrent)
            XCTAssertNil(stale.recent)
            XCTAssertEqual(stale.caption, "Previous")
            XCTAssertFalse(stale.accessibilityValue.contains("now"))
        }
        record(106, cpu: 0)
        XCTAssertTrue(screen(106).isCurrent)
        XCTAssertEqual(screen(106, memory: true).caption, "Previous")
        XCTAssertEqual(screen(106, memory: true).percent, 0)
        XCTAssertNil(screen(106, memory: true).recent?.usage)
    }

    func testGapsAndReconnectsStartNewSegmentsWithoutBridging() {
        record(1, cpu: 11, used: 1)
        record(2, used: 2)
        record(3, cpu: 33, used: 3)
        record(4, cpu: 44, used: 4)
        history.endSegment()
        record(5, cpu: 55, used: 5)
        record(10, cpu: 66, used: 6)
        XCTAssertEqual(screen(10).points.map(\.startsSegment), [true, true, false, true, true])
        XCTAssertEqual(screen(10, memory: true).points.map(\.startsSegment), [true, false, false, false, true, true])
        XCTAssertTrue(screen(10).isCurrent)
        XCTAssertEqual(screen(10).percent, 66)
    }

    func testSelectionUsesOnlySamplesInTheChosenWindowAtThatInstant() throws {
        record(0, cpu: 100)
        record(1_800, cpu: 20)
        record(3_000, cpu: 30)
        record(3_600, cpu: 40, used: 9)
        let early = screen(3_599)
        XCTAssertEqual(early.percent, 30)
        XCTAssertTrue(screen(3_599, memory: true).points.isEmpty)
        let hour = screen(3_600, range: .oneHour)
        XCTAssertEqual(hour.points.count, 4)
        XCTAssertEqual(try XCTUnwrap(hour.points.first).position(in: CGSize(width: 160, height: 60)),
                       CGPoint(x: 4, y: 4))
        XCTAssertTrue(hour.accessibilityValue.hasPrefix("1 hr, 0 to 100 percent, 4 readings,"))
        let halfHour = screen(3_600, range: .thirtyMinutes)
        XCTAssertTrue(halfHour.accessibilityValue.hasPrefix("30 min, 0 to 100 percent, 3 readings,"))
        XCTAssertEqual(screen(3_600).points.count, 2)
        XCTAssertEqual(screen(3_600.01).points.count, 1)
        XCTAssertEqual(screen(3_600, memory: true).percent, 90)
    }

    func testInvalidOrReplacedValuesCannotFillAnEmptyMetric() {
        record(1, cpu: 100, used: 9)
        record(1.5, cpu: -1, used: 11)
        record(2, cpu: .infinity, used: 0, total: 0)
        for memory in [false, true] {
            let series = screen(2, memory: memory)
            XCTAssertTrue(series.points.isEmpty)
            XCTAssertNil(series.percent)
            XCTAssertEqual(series.accessibilityValue, "10 min, 0 readings, unavailable")
        }
    }
}
