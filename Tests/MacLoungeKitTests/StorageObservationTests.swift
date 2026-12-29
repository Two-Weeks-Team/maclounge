import Foundation
import XCTest
@testable import MacLoungeKit

final class StorageObservationTests: XCTestCase {
    private var watch = StorageWatch()
    private var pressure = StoragePressure()
    private var phone = StorageFlow()
    private let gb: UInt64 = 1_000_000_000

    @discardableResult
    private func feed(_ t: Int, _ free: UInt64?, volume: String = "A",
                      total: UInt64? = 100_000_000_000) throws -> StoragePressure.DiskChange {
        let sample = StorageSample(volume: volume, total: total, free: free, now: Double(t),
                                   date: Date(timeIntervalSince1970: Double(t)))
        let change = pressure.observeDisk(sample, watch: &watch)
        let alert = pressure.confirmedAlert.flatMap { $0.stage >= .caution ? $0 : nil }
        let frame = MacStorage(notice: watch.notice, reply: nil, pressure: alert)
        let data = try JSONEncoder().encode(frame)
        phone.receive(try JSONDecoder().decode(MacStorage.self, from: data), now: sample.now)
        return change
    }

    func testReplacementWithdrawsTheOldNoticeEvenIfFirstReadFailed() throws {
        for t in 0...120 { try feed(t, 10 * gb) }
        let old = try XCTUnwrap(phone.openSuggestion)
        let episode = try XCTUnwrap(phone.pressure?.episode)
        let swap = try feed(121, nil, volume: "B")
        XCTAssertEqual(swap.replacedEpisode, episode)
        XCTAssertNil(phone.pressure)
        XCTAssertNil(phone.openSuggestion)
        XCTAssertEqual(phone.notice?.id, old.id)
        XCTAssertEqual(phone.notice?.resolved, true)
        try feed(122, 30 * gb, volume: "B")
        XCTAssertNil(phone.openSuggestion)
        XCTAssertNil(phone.pressure)
    }

    func testLaterAbsoluteReasonAndReconnectKeepOneQuestion() throws {
        let change = try feed(0, 10 * gb)
        guard case let .raised(first) = change.pressure else { return XCTFail() }
        for t in 1...120 {
            let next = try feed(t, 10 * gb)
            if case .raised = next.pressure { XCTFail("repeated question") }
        }
        XCTAssertEqual(phone.pressure?.cueID, first.cueID)
        XCTAssertEqual(phone.pressure?.higherCueIDs, first.higherCueIDs)
        XCTAssertEqual(phone.pressure?.reasons, [.ratio(stage: .caution, limit: 0.10),
                                                  .absolute(threshold: watch.threshold)])
        try feed(121, nil)
        XCTAssertEqual(phone.pressure?.cueID, first.cueID)
        phone.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 122)
        XCTAssertNil(phone.pressure)
        XCTAssertNil(phone.openSuggestion)
        try feed(123, 10 * gb)
        XCTAssertEqual(phone.pressure?.cueID, first.cueID)
    }

    func testQuietRearmPersistsWithoutAVisiblePressureChange() throws {
        let start = try feed(0, 30 * gb)
        XCTAssertTrue(start.investigate && start.needsSave)
        XCTAssertNil(start.pressure)
        let repeated = try feed(1, 30 * gb)
        XCTAssertFalse(repeated.investigate || repeated.needsSave)
        XCTAssertNil(phone.pressure)
        for t in 2...121 { try feed(t, 31 * gb) }
        let recovered = try feed(122, 31 * gb)
        XCTAssertTrue(recovered.needsSave)
        XCTAssertNil(recovered.pressure)
        pressure = try JSONDecoder().decode(StoragePressure.self, from: JSONEncoder().encode(pressure))
        watch = try JSONDecoder().decode(StorageWatch.self, from: JSONEncoder().encode(watch))
        XCTAssertTrue(try feed(123, 30 * gb).investigate)
    }

    func testAbsoluteFirstThenConfirmedHigherRiskHaveDistinctCueStages() throws {
        for t in 0...120 { try feed(t, 14 * gb) }
        let initial = try XCTUnwrap(phone.pressure)
        XCTAssertEqual(initial.stage, .warning)
        XCTAssertEqual(initial.cueStage, .caution)
        try feed(121, 10 * gb)
        XCTAssertEqual(phone.pressure?.cueID, initial.cueID)
        try feed(122, 5 * gb)
        guard case let .raised(higher) = try feed(123, 5 * gb).pressure else { return XCTFail() }
        XCTAssertEqual(higher.stage, initial.stage)
        XCTAssertEqual(higher.cueStage, .warning)
        XCTAssertNotEqual(higher.cueID, initial.cueID)
        XCTAssertEqual(higher.cueID, phone.pressure?.cueID)
    }
}
