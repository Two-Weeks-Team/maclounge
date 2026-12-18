import Foundation
import XCTest
@testable import MacLoungeKit

/// The phone shows the stage the Mac judged, from the same card, and only while disk space is shared.
final class StorageStageSyncTests: XCTestCase {
    private let episode = UUID()

    private func alert(_ stage: StorageStage) -> StorageAlert {
        StorageAlert(episode: episode, volume: "v", stage: stage,
                     reasons: [.ratio(stage: stage, limit: 0.05), .absolute(threshold: 15_000_000_000)],
                     policy: 1, free: 19_960_000_000, total: 994_660_000_000, date: Date(timeIntervalSince1970: 0))
    }

    func testEachStageOfAnEpisodeHasItsOwnStableCue() {
        XCTAssertEqual(alert(.warning).cueID, alert(.warning).cueID)
        XCTAssertNotEqual(alert(.warning).cueID, alert(.urgent).cueID)
        XCTAssertNotEqual(alert(.warning).cueID, episode)
        let other = StorageAlert(episode: UUID(), volume: "v", stage: .warning, reasons: [], policy: 1,
                                 free: 1, total: nil, date: Date())
        XCTAssertNotEqual(other.cueID, alert(.warning).cueID)
    }

    func testAStageKnowsTheCuesAboveItInItsOwnEpisode() {
        XCTAssertEqual(alert(.warning).higherCueIDs, [alert(.urgent).cueID])
        XCTAssertEqual(alert(.caution).higherCueIDs, [alert(.warning).cueID, alert(.urgent).cueID])
        XCTAssertEqual(alert(.urgent).higherCueIDs, [])
    }

    func testTheStageArrivesWithEveryPollAndLeavesWhenTheMacEndsIt() {
        var flow = StorageFlow()
        flow.receive(MacStorage(notice: nil, reply: nil, pressure: alert(.warning), pressureAge: 3), now: 0)
        XCTAssertEqual(flow.pressure, alert(.warning))
        XCTAssertEqual(flow.pressureAge, 3)
        flow.receive(MacStorage(notice: nil, reply: nil, pressure: alert(.urgent), pressureAge: 0), now: 1)
        XCTAssertEqual(flow.pressure?.stage, .urgent)
        flow.receive(MacStorage(notice: nil, reply: nil), now: 2)
        XCTAssertNil(flow.pressure)
        XCTAssertNil(flow.pressureAge)
    }

    func testTurningSharingOffLeavesNoNumbersOnThePhone() {
        var flow = StorageFlow()
        flow.receive(MacStorage(notice: nil, reply: nil, pressure: alert(.warning), pressureAge: 3), now: 0)
        flow.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 1)
        XCTAssertNil(flow.pressure)
        XCTAssertNil(flow.pressureAge)
    }

    func testAnOlderMacSendsNoStageAndAnOlderPhoneIgnoresIt() throws {
        let old = #"{"notice":null,"reply":null}"#
        let decoded = try JSONDecoder().decode(MacStorage.self, from: Data(old.utf8))
        XCTAssertNil(decoded.pressure)
        XCTAssertNil(decoded.pressureAge)
        let sent = try JSONEncoder().encode(MacStorage(notice: nil, reply: nil, pressure: alert(.caution), pressureAge: 1))
        let back = try JSONDecoder().decode(MacStorage.self, from: sent)
        XCTAssertEqual(back.pressure, alert(.caution))
        XCTAssertTrue(back.pressure!.name == "Disk Space Running Low")
    }

    func testSimulatorCountsArriveWhileSharedAndLeaveWithoutSharing() throws {
        var flow = StorageFlow()
        let summary = SimulatorSummary(candidates: 3, candidateBytes: 7_200_000_000, kept: 5)
        flow.receive(MacStorage(notice: nil, reply: nil, simulators: summary), now: 0)
        XCTAssertEqual(flow.simulators, summary)
        flow.receive(MacStorage(notice: nil, reply: nil), now: 1)
        XCTAssertNil(flow.simulators, "a Mac that stops sending them clears them")
        flow.receive(MacStorage(notice: nil, reply: nil, simulators: summary), now: 2)
        flow.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 3)
        XCTAssertNil(flow.simulators)
        let old = #"{"notice":null,"reply":null}"#
        XCTAssertNil(try JSONDecoder().decode(MacStorage.self, from: Data(old.utf8)).simulators)
        let wire = String(decoding: try JSONEncoder().encode(summary), as: UTF8.self)
        let keys = Set((try JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [String: Any] ?? [:]).keys)
        XCTAssertEqual(keys, ["candidates", "candidateBytes", "kept"], "counts only: no names or paths")
    }
}
