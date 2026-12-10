import Foundation
import XCTest
@testable import MacLoungeKit

/// A move the Mac could not settle yet, and what the person can do about it on the phone.
final class MoveFollowUpTests: XCTestCase {
    private func unresolvedMove() -> (StorageFlow, StorageRequest) {
        let request = StorageRequest(kind: .move(file: "f", destination: "d"))
        let record = StorageMoveRecord(request: request, file: StorageFile(id: "f", name: "Movie.mov", bytes: 10),
                                       destination: "Backup", folder: "Downloads")
        return (StorageFlow(restoring: record), request)
    }

    private func relaunched(_ flow: StorageFlow) throws -> StorageFlow {
        let saved = try XCTUnwrap(flow.move)
        return StorageFlow(restoring: try JSONDecoder().decode(StorageMoveRecord.self, from: JSONEncoder().encode(saved)))
    }

    func testAResultTheMacWillCheckAgainIsNotRecordedAsFinal() {
        var (flow, request) = unresolvedMove()
        XCTAssertEqual(flow.outbound(now: 0)?.lookup, request.id)
        let kept = StorageReply(request: request.id, outcome: .needsAttention,
                                detail: "Movie.mov is kept as a hidden file in Downloads.", settled: false)
        flow.receive(MacStorage(notice: nil, reply: kept), now: 1)
        XCTAssertNil(flow.move?.reply, "not settled on the Mac, so not finished on the phone")
        XCTAssertNotNil(flow.unresolvedMove)
        XCTAssertEqual(flow.pendingCheck, kept, "what the Mac said shows meanwhile")
        XCTAssertNil(flow.outbound(now: 2)?.lookup)
        XCTAssertEqual(flow.outbound(now: 40)?.lookup, request.id, "the same request is asked about again")
        let settled = StorageReply(request: request.id, outcome: .needsAttention, detail: "Both are on the Mac.")
        flow.receive(MacStorage(notice: nil, reply: settled), now: 41)
        XCTAssertEqual(flow.move?.reply, settled)
        XCTAssertNil(flow.outbound(now: 80)?.lookup)
    }

    func testRepliesFromEarlierMacsAreSettledAndWithheldRepliesKeepThatTheyAreNot() throws {
        let id = UUID()
        let earlier = Data(#"{"request":"\#(id.uuidString)","outcome":"moved"}"#.utf8)
        let reply = try JSONDecoder().decode(StorageReply.self, from: earlier)
        XCTAssertNil(reply.settled)
        XCTAssertTrue(reply.isFinal)
        XCTAssertFalse(StorageReply(request: id, outcome: .unknown).isFinal)
        let open = StorageReply(request: id, outcome: .needsAttention, file: StorageFile(id: "f", name: "Movie.mov", bytes: 1),
                                detail: "Movie.mov is kept as a hidden file.", settled: false)
        XCTAssertEqual(open.withheld.settled, false)
        XCTAssertNil(open.withheld.detail, "the file's name stays on the Mac")
    }

    func testAnAnswerAboutAnEarlierMoveDoesNotReplaceAListingInProgress() throws {
        var (flow, request) = unresolvedMove()
        flow.receive(MacStorage(notice: nil, reply: nil), now: 0)
        let scan = try XCTUnwrap(flow.submit(.scan, now: 1))
        let out = flow.outbound(now: 1)
        XCTAssertEqual(out?.request?.id, scan.id)
        XCTAssertEqual(out?.lookup, request.id)
        flow.receive(MacStorage(notice: nil, reply: StorageReply(request: request.id, outcome: .unknown)), now: 2)
        XCTAssertTrue(flow.isWaiting, "the listing is still awaited")
        let listed = StorageReply(request: scan.id, outcome: .listed, folder: "Downloads",
                                  files: [StorageFile(id: "a", name: "A.mov", bytes: 5)])
        flow.receive(MacStorage(notice: nil, reply: listed), now: 3)
        XCTAssertEqual(flow.listing?.files?.count, 1)
        XCTAssertNotNil(flow.unresolvedMove, "the earlier move is still being asked about")
    }

    func testStoppingChecksKeepsTheMoveUnconfirmedAcrossARelaunchAndNeverSendsItAgain() throws {
        var (flow, request) = unresolvedMove()
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: nil, reply: StorageReply(request: request.id, outcome: .unknown)), now: 1)
        XCTAssertTrue(flow.canStopChecking)
        flow.stopChecking()
        XCTAssertTrue(flow.checkingStopped)
        XCTAssertNil(flow.unresolvedMove)
        XCTAssertNil(flow.outbound(now: 100)?.lookup, "no more lookups")

        var restored = try relaunched(flow)
        XCTAssertTrue(restored.checkingStopped, "still shown as not confirmed after a relaunch")
        XCTAssertEqual(restored.result?.outcome, .unknown)
        XCTAssertNil(restored.outbound(now: 0)?.lookup)
        XCTAssertTrue(restored.canCheckAgain)
        restored.checkAgain()
        let out = restored.outbound(now: 1)
        XCTAssertEqual(out?.lookup, request.id, "checking again asks about the same request")
        XCTAssertNil(out?.request, "the move itself is never sent again")
        restored.receive(MacStorage(notice: nil, reply: StorageReply(request: request.id, outcome: .moved)), now: 2)
        XCTAssertEqual(restored.move?.reply?.outcome, .moved)
        XCTAssertFalse(restored.checkingStopped)
    }

    func testAFinalAnswerAfterStoppingStillSettlesTheMove() {
        var (flow, request) = unresolvedMove()
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: nil, reply: StorageReply(request: request.id, outcome: .unknown)), now: 1)
        flow.checkAgain()
        XCTAssertEqual(flow.outbound(now: 2)?.lookup, request.id, "asked again at once")
        flow.stopChecking()
        flow.receive(MacStorage(notice: nil, reply: StorageReply(request: request.id, outcome: .interrupted)), now: 3)
        XCTAssertEqual(flow.move?.reply?.outcome, .interrupted)
        XCTAssertFalse(flow.checkingStopped)
    }

    func testAFullResultStillDueWhenSharingResumesIsAskedForAfterARelaunch() throws {
        var (flow, request) = unresolvedMove()
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: nil, reply: StorageReply(request: request.id, outcome: .moved), withheld: true), now: 1)
        XCTAssertEqual(flow.move?.reply?.outcome, .moved)
        var restored = try relaunched(flow)
        restored.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 0)
        XCTAssertNil(restored.outbound(now: 1)?.lookup, "nothing is asked while sharing is off")
        XCTAssertEqual(restored.result?.outcome, .moved, "the general state still shows")
        restored.receive(MacStorage(notice: nil, reply: nil), now: 2)
        XCTAssertEqual(restored.outbound(now: 3)?.lookup, request.id, "the full result is asked for")
    }

    func testAFinishedMoveKeepsOnlyWhatHappenedWhileSharingIsOffAndIsAskedForAgainOnceItResumes() throws {
        var (flow, request) = unresolvedMove()
        _ = flow.outbound(now: 0)
        let full = StorageReply(request: request.id, outcome: .moved, file: StorageFile(id: "f", name: "Movie.mov", bytes: 10),
                                destination: "Backup", freeBefore: 9_000_000_000, freeAfter: 17_000_000_000)
        flow.receive(MacStorage(notice: nil, reply: full), now: 1)
        XCTAssertEqual(flow.result, full)
        XCTAssertNil(flow.outbound(now: 2)?.lookup)

        flow.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 3)
        let general = StorageReply(request: request.id, outcome: .moved)
        XCTAssertEqual(flow.result, general, "only the outcome stays on the phone")
        XCTAssertEqual(flow.move?.reply, general, "the saved record drops the names and measurements too")
        XCTAssertNil(flow.outbound(now: 4)?.lookup, "nothing is asked while sharing is off")

        var restored = try relaunched(flow)
        XCTAssertEqual(restored.result, general, "a relaunch shows the general state only")
        restored.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 0)
        XCTAssertNil(restored.outbound(now: 1)?.lookup)
        restored.receive(MacStorage(notice: nil, reply: nil), now: 2)
        XCTAssertEqual(restored.outbound(now: 3)?.lookup, request.id, "sharing resumed: the same move is looked up")
        restored.receive(MacStorage(notice: nil, reply: full), now: 4)
        XCTAssertEqual(restored.result, full, "the Mac's record shows in full again")
        XCTAssertEqual(restored.move?.reply, full)
        XCTAssertNil(restored.outbound(now: 40)?.lookup)
    }

    func testAMoveTheMacStillChecksIsNotChangedWhenSharingStops() {
        var (flow, request) = unresolvedMove()
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 1)
        XCTAssertNil(flow.move?.reply)
        XCTAssertNotNil(flow.unresolvedMove, "an unconfirmed move stays unconfirmed")
        XCTAssertEqual(flow.outbound(now: 2)?.lookup, request.id, "and is still looked up by its id")
    }

    func testARestoredMoveHidesItsNamesUntilTheMacSaysDiskSpaceIsShared() throws {
        var (flow, request) = unresolvedMove()
        _ = flow.outbound(now: 0)
        let full = StorageReply(request: request.id, outcome: .moved, file: StorageFile(id: "f", name: "Movie.mov", bytes: 10),
                                destination: "Backup", freeBefore: 1, freeAfter: 11)
        flow.receive(MacStorage(notice: nil, reply: full), now: 1)
        XCTAssertFalse(flow.hidesNames)

        // A relaunch before any poll: names stay hidden, also for a record that was never withdrawn.
        var restored = try relaunched(flow)
        XCTAssertTrue(restored.hidesNames, "nothing has said disk space is shared since the relaunch")
        XCTAssertFalse(restored.awaitingFullResult)
        restored.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 0)
        XCTAssertTrue(restored.hidesNames)
        restored.receive(nil, now: 1)
        XCTAssertTrue(restored.hidesNames, "a Mac without the storage field shares nothing")
        restored.receive(MacStorage(notice: nil, reply: nil), now: 2)
        XCTAssertFalse(restored.hidesNames, "the first answer that shares disk space shows them again")
        XCTAssertTrue(restored.awaitingFullResult, "it was withdrawn meanwhile, so the same move is asked for again")
        XCTAssertEqual(restored.outbound(now: 3)?.lookup, request.id)
        restored.receive(MacStorage(notice: nil, reply: full), now: 4)
        XCTAssertEqual(restored.result, full)

        // A relaunch whose first answer shares disk space shows the saved record again at once.
        var shared = try relaunched(flow)
        shared.receive(MacStorage(notice: nil, reply: nil), now: 0)
        XCTAssertFalse(shared.hidesNames)
        XCTAssertEqual(shared.result, full)
    }

    func testRecordsFromEarlierVersionsAndStoppedChecksAreHiddenAfterARelaunchToo() throws {
        let request = StorageRequest(kind: .move(file: "f", destination: "d"))
        let earlier = try JSONEncoder().encode(StorageMoveRecord(request: request, file: StorageFile(id: "f", name: "Movie.mov", bytes: 10),
                                                                 destination: "Backup", folder: "Downloads",
                                                                 reply: StorageReply(request: request.id, outcome: .moved)))
        var old = try JSONSerialization.jsonObject(with: earlier) as! [String: Any]
        old.removeValue(forKey: "fullResultPending")
        old.removeValue(forKey: "stoppedChecking")
        let record = try JSONDecoder().decode(StorageMoveRecord.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertTrue(StorageFlow(restoring: record).hidesNames)

        var (flow, _) = unresolvedMove()
        _ = flow.outbound(now: 0)
        flow.stopChecking()
        var stopped = try relaunched(flow)
        XCTAssertTrue(stopped.hidesNames)
        XCTAssertNil(stopped.outbound(now: 1)?.lookup, "a stopped move is still never asked about")
    }

    func testWaitingForTheFullResultIsNotTheSameAsNotMeasured() throws {
        var (flow, request) = unresolvedMove()
        _ = flow.outbound(now: 0)
        let full = StorageReply(request: request.id, outcome: .moved, file: StorageFile(id: "f", name: "Movie.mov", bytes: 10),
                                destination: "Backup", freeBefore: 1, freeAfter: 11)
        flow.receive(MacStorage(notice: nil, reply: full), now: 1)
        flow.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 2)
        XCTAssertFalse(flow.awaitingFullResult, "while sharing is off nothing is being asked for")
        flow.receive(MacStorage(notice: nil, reply: nil), now: 3)
        XCTAssertTrue(flow.awaitingFullResult)
        XCTAssertFalse(flow.result?.isMeasured ?? true)
        flow.receive(MacStorage(notice: nil, reply: full), now: 4)
        XCTAssertFalse(flow.awaitingFullResult)

        // A move the Mac really did not measure is not waiting for anything.
        var (plain, other) = unresolvedMove()
        _ = plain.outbound(now: 0)
        plain.receive(MacStorage(notice: nil, reply: StorageReply(request: other.id, outcome: .moved)), now: 1)
        XCTAssertFalse(plain.awaitingFullResult)
    }
}
