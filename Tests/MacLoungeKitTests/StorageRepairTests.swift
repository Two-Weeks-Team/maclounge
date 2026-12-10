import Foundation
import XCTest
@testable import MacLoungeKit

final class StorageRepairTests: XCTestCase {
    private func unresolvedMove() -> (StorageFlow, StorageRequest) {
        let request = StorageRequest(kind: .move(file: "f", destination: "d"))
        let record = StorageMoveRecord(request: request, file: StorageFile(id: "f", name: "Movie.mov", bytes: 10),
                                       destination: "Backup", folder: "Downloads")
        return (StorageFlow(restoring: record), request)
    }

    func testAnUnknownAnswerKeepsTheMoveUnresolvedAndIsAskedAgainLater() {
        var (flow, request) = unresolvedMove()
        XCTAssertEqual(flow.outbound(now: 0)?.lookup, request.id)
        flow.receive(MacStorage(notice: nil, reply: StorageReply(request: request.id, outcome: .unknown)), now: 1)
        XCTAssertNotNil(flow.unresolvedMove, "no record is not a result")
        XCTAssertNil(flow.move?.reply)
        XCTAssertNil(flow.outbound(now: 2)?.lookup, "the phone does not ask again at once")
        XCTAssertEqual(flow.outbound(now: 40)?.lookup, request.id, "it asks again later")
        flow.receive(MacStorage(notice: nil, reply: StorageReply(request: request.id, outcome: .moved)), now: 41)
        XCTAssertEqual(flow.move?.reply?.outcome, .moved)
    }

    func testAResultSettledWhileNotSharedIsAskedForAgainWhenSharingResumes() {
        var (flow, request) = unresolvedMove()
        _ = flow.outbound(now: 0)
        // While disk space is not shared only what happened arrives, without the file or measurements.
        flow.receive(MacStorage(notice: nil, reply: StorageReply(request: request.id, outcome: .moved), withheld: true), now: 1)
        XCTAssertEqual(flow.move?.reply?.outcome, .moved, "the general state is readable")
        XCTAssertNil(flow.outbound(now: 2)?.lookup, "nothing is asked while sharing is off")
        flow.receive(MacStorage(notice: nil, reply: nil), now: 3)
        XCTAssertEqual(flow.outbound(now: 4)?.lookup, request.id, "the full result is asked for once sharing resumes")
        let full = StorageReply(request: request.id, outcome: .moved, file: StorageFile(id: "f", name: "Movie.mov", bytes: 10),
                                destination: "Backup", freeBefore: 5, freeAfter: 15)
        flow.receive(MacStorage(notice: nil, reply: full), now: 5)
        XCTAssertEqual(flow.move?.reply, full)
        XCTAssertNil(flow.outbound(now: 6)?.lookup)
    }
}
