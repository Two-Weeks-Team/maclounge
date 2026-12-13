import Foundation
import XCTest
@testable import MacLoungeKit

final class StorageWatchTests: XCTestCase {
    private let low: UInt64 = 10_000_000_000

    func testDefaultLevelIs15GBAndASuggestionOpensOnceAfterTwoMinutesBelowIt() {
        var watch = StorageWatch()
        XCTAssertEqual(watch.threshold, 15_000_000_000)
        XCTAssertNil(watch.observe(free: 14_999_999_999, now: 0))
        for second in stride(from: 1.0, through: 119, by: 1) {
            XCTAssertNil(watch.observe(free: low, now: second), "still counting at \(second) s")
        }
        guard case let .opened(id) = watch.observe(free: low, now: 120) else { return XCTFail("opens at 120 s") }
        XCTAssertEqual(watch.openSuggestion, id)
        for second in stride(from: 121.0, through: 400, by: 1) {
            XCTAssertNil(watch.observe(free: low, now: second), "one suggestion per stretch")
        }
        XCTAssertEqual(watch.openSuggestion, id)
    }

    func testFreeSpaceAtOrAboveTheLevelRestartsTheCount() {
        var watch = StorageWatch()
        for second in stride(from: 0.0, through: 100, by: 1) { _ = watch.observe(free: low, now: second) }
        XCTAssertNil(watch.observe(free: 15_000_000_000, now: 101))
        for second in stride(from: 102.0, through: 221, by: 1) {
            XCTAssertNil(watch.observe(free: low, now: second))
        }
        XCTAssertNotNil(watch.observe(free: low, now: 222))
    }

    func testMissingOrLateReadingsRestartTheCount() {
        var watch = StorageWatch()
        for second in stride(from: 0.0, through: 100, by: 1) { _ = watch.observe(free: low, now: second) }
        XCTAssertNil(watch.observe(free: nil, now: 101))
        for second in stride(from: 102.0, through: 221, by: 1) { XCTAssertNil(watch.observe(free: low, now: second)) }
        XCTAssertNotNil(watch.observe(free: low, now: 222))

        var sleeper = StorageWatch()
        for second in stride(from: 0.0, through: 100, by: 1) { _ = sleeper.observe(free: low, now: second) }
        // The Mac slept for a minute: the readings before the gap do not count.
        for second in stride(from: 160.0, through: 279, by: 1) { XCTAssertNil(sleeper.observe(free: low, now: second)) }
        XCTAssertNotNil(sleeper.observe(free: low, now: 280))
    }

    func testOpenSuggestionResolvesOnlyAboveTheRecoveryLevelAndKeepsItsID() {
        var watch = StorageWatch()
        for second in stride(from: 0.0, through: 120, by: 1) { _ = watch.observe(free: low, now: second) }
        let id = watch.openSuggestion
        XCTAssertNotNil(id)
        let opened = watch.notice?.openedAt
        XCTAssertNotNil(opened, "the suggestion keeps when it opened, for its age after a restart")
        XCTAssertEqual(StorageLimits.recoveryLevel(for: 15_000_000_000), 17_000_000_000)
        XCTAssertNil(watch.observe(free: 15_500_000_000, now: 121), "just above the level is not recovery")
        XCTAssertNil(watch.observe(free: 16_999_999_999, now: 122))
        XCTAssertEqual(watch.observe(free: 17_000_000_000, now: 123), .resolved(id!))
        XCTAssertEqual(watch.notice, StorageNotice(id: id!, threshold: 15_000_000_000, resolved: true, openedAt: opened))
        XCTAssertNil(watch.observe(free: 30_000_000_000, now: 124))

        for second in stride(from: 125.0, through: 244, by: 1) { XCTAssertNil(watch.observe(free: low, now: second)) }
        guard case let .opened(next) = watch.observe(free: low, now: 245) else { return XCTFail("a new stretch") }
        XCTAssertNotEqual(next, id)
    }

    func testChangedLevelIsClampedAndAppliesToTheOpenSuggestion() {
        var watch = StorageWatch()
        watch.setThreshold(1)
        XCTAssertEqual(watch.threshold, StorageLimits.thresholdRange.lowerBound)
        watch.setThreshold(52_000_000_000)
        XCTAssertEqual(watch.threshold, 50_000_000_000)
        for second in stride(from: 0.0, through: 120, by: 1) { _ = watch.observe(free: 40_000_000_000, now: second) }
        let id = try? XCTUnwrap(watch.openSuggestion)
        let opened = watch.notice?.openedAt
        watch.setThreshold(30_000_000_000)
        XCTAssertEqual(watch.notice, StorageNotice(id: id!, threshold: 30_000_000_000, resolved: false, openedAt: opened))
        XCTAssertEqual(watch.observe(free: 40_000_000_000, now: 121), .resolved(id!))
    }

    func testSuggestionSavedBeforeItHadAnOpeningTimeStillLoads() throws {
        let id = UUID()
        let saved = Data(#"{"threshold":20000000000,"notice":{"id":"\#(id.uuidString)","threshold":20000000000,"resolved":false}}"#.utf8)
        let watch = try JSONDecoder().decode(StorageWatch.self, from: saved)
        XCTAssertEqual(watch.openSuggestion, id)
        XCTAssertNil(watch.notice?.openedAt)
    }

    func testRestartKeepsTheLevelAndTheOpenSuggestion() throws {
        var watch = StorageWatch(threshold: 20_000_000_000)
        for second in stride(from: 0.0, through: 120, by: 1) { _ = watch.observe(free: low, now: second) }
        let id = try XCTUnwrap(watch.openSuggestion)
        var restored = try JSONDecoder().decode(StorageWatch.self, from: JSONEncoder().encode(watch))
        XCTAssertEqual(restored.threshold, 20_000_000_000)
        XCTAssertEqual(restored.openSuggestion, id)
        for second in stride(from: 1000.0, through: 1300, by: 1) {
            XCTAssertNil(restored.observe(free: low, now: second), "the same stretch is not suggested again")
        }
        XCTAssertNotNil(try JSONDecoder().decode(StorageWatch.self, from: Data("{}".utf8)))
    }
}

final class StorageProtocolTests: XCTestCase {
    private let metrics = Metrics(cpuPercent: 12, memoryUsed: 1, memoryTotal: 2, diskFree: 3, diskTotal: 4)

    func testEarlierMessagesWithoutStorageStillDecode() throws {
        let poll = try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil)))
        XCTAssertNil(poll.storage)
        XCTAssertEqual(poll.metrics, metrics)
        let status = try JSONDecoder().decode(PhoneStatus.self, from: Data(#"{"action":null}"#.utf8))
        XCTAssertNil(status.storage)
    }

    func testStorageFromANewerAppIsIgnoredWithoutLosingReadings() throws {
        var poll = try JSONSerialization.jsonObject(with: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil))) as! [String: Any]
        poll["storage"] = ["notice": ["id": "not-a-uuid", "shape": "future"]]
        let decoded = try JSONDecoder().decode(MacPoll.self, from: JSONSerialization.data(withJSONObject: poll))
        XCTAssertEqual(decoded.metrics, metrics)
        XCTAssertNil(decoded.storage)

        let status = try JSONDecoder().decode(PhoneStatus.self, from: Data(#"{"storage":{"request":{"kind":{"vacuum":{}}}}}"#.utf8))
        XCTAssertNil(status.storage)
    }

    func testLargestStoragePollFitsInOneFrame() throws {
        let name = String(repeating: "🐈", count: 200)
        let files = (0..<8).map { _ in StorageFile(id: UUID().uuidString, name: name, bytes: .max) }
        let disks = (0..<4).map { StorageDestination(id: "\($0)-\(UInt64.max)", name: name, freeBytes: .max) }
        XCTAssertEqual(files[0].name.count, StorageFile.longestName)
        let reply = StorageReply(request: UUID(), outcome: .listed, folder: name, files: files, destinations: disks,
                                 file: files[0], destination: name, freeBefore: .max, freeAfter: .max)
        let poll = MacPoll(metrics: metrics, receipt: ActionReceipt(id: UUID(), outcome: .completed),
                           visit: VisitSignal(id: UUID(), phase: .arrived),
                           storage: MacStorage(notice: StorageNotice(id: UUID(), threshold: .max, resolved: false), reply: reply))
        let key = SessionCipher.makeKey()
        let sealed = try SessionCipher.seal(poll, key: key, challenge: SessionCipher.makeChallenge(), direction: .toPhone)
        XCTAssertNoThrow(try Wire.encode(MacRequest.poll(sealed)))
    }

    func testFreedSpaceCountsOnlyAMeasuredIncrease() {
        let id = UUID()
        XCTAssertEqual(StorageReply(request: id, outcome: .moved, freeBefore: 10, freeAfter: 25).freedBytes, 15)
        XCTAssertNil(StorageReply(request: id, outcome: .moved, freeBefore: 10, freeAfter: 10).freedBytes)
        XCTAssertNil(StorageReply(request: id, outcome: .moved, freeBefore: 10, freeAfter: 9).freedBytes)
        XCTAssertNil(StorageReply(request: id, outcome: .moved, freeBefore: nil, freeAfter: 9).freedBytes)
        XCTAssertNil(StorageReply(request: id, outcome: .needsAttention, freeBefore: 10, freeAfter: 25).freedBytes)
    }
}

final class StorageFlowTests: XCTestCase {
    private let notice = StorageNotice(id: UUID(), threshold: 15_000_000_000, resolved: false)
    private let file = StorageFile(id: "a", name: "Movie.mov", bytes: 5_000_000_000)

    private func listing(for request: StorageRequest) -> MacStorage {
        MacStorage(notice: notice, reply: StorageReply(request: request.id, outcome: .listed, folder: "Downloads",
                                                       files: [file], destinations: [StorageDestination(id: "d", name: "Backup", freeBytes: 1)]))
    }

    func testRequestIsSentOnceAndItsReplyIsAcknowledged() throws {
        var flow = StorageFlow()
        flow.receive(MacStorage(notice: notice, reply: nil), now: 0)
        XCTAssertEqual(flow.openSuggestion, notice)
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        XCTAssertNil(flow.submit(.scan, now: 0), "one request at a time")
        XCTAssertEqual(flow.outbound(now: 0), PhoneStorage(request: scan, acknowledged: nil))
        XCTAssertNil(flow.outbound(now: 0))
        flow.receive(listing(for: scan), now: 1)
        XCTAssertEqual(flow.step, .idle)
        XCTAssertEqual(flow.listing?.files, [file])
        XCTAssertEqual(flow.outbound(now: 0), PhoneStorage(request: nil, acknowledged: scan.id))
    }

    func testMoveNeedsTheFileFinderConfirmed() throws {
        var flow = StorageFlow()
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        _ = flow.outbound(now: 0)
        flow.receive(listing(for: scan), now: 1)
        XCTAssertNil(flow.submit(.move(file: "a", destination: "d"), now: 2), "not selected in Finder yet")
        let reveal = try XCTUnwrap(flow.submit(.reveal(file: "a"), now: 2))
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: reveal.id, outcome: .selectionDiffers, file: file)), now: 3)
        XCTAssertNil(flow.revealed)
        XCTAssertNil(flow.submit(.move(file: "a", destination: "d"), now: 3))
        let again = try XCTUnwrap(flow.submit(.reveal(file: "a"), now: 4))
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: again.id, outcome: .revealed, file: file)), now: 5)
        XCTAssertEqual(flow.revealed, file)
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 6))
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: move.id, outcome: .moved, file: file,
                                                                   destination: "Backup", freeBefore: 1, freeAfter: 5_000_000_001)), now: 400)
        XCTAssertEqual(flow.result?.freedBytes, 5_000_000_000)
        XCTAssertEqual(flow.listing?.files, [], "the moved file leaves the list")
        XCTAssertNil(flow.revealed)
    }

    func testQuickRequestsExpireAndALateReplyStillSettlesThem() throws {
        var flow = StorageFlow()
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        _ = flow.outbound(now: 0)
        flow.expire(now: 14.9)
        XCTAssertEqual(flow.step, .waiting(scan))
        flow.expire(now: 15)
        XCTAssertEqual(flow.step, .unconfirmed(scan))
        flow.receive(listing(for: scan), now: 30)
        XCTAssertEqual(flow.step, .idle)
        XCTAssertEqual(flow.listing?.files, [file])
    }

    func testMoveWaitsWhileConnectedAndIsUnconfirmedAfterADisconnectUntilTheMacAnswers() throws {
        var flow = StorageFlow()
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        _ = flow.outbound(now: 0)
        flow.receive(listing(for: scan), now: 1)
        let reveal = try XCTUnwrap(flow.submit(.reveal(file: "a"), now: 1))
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: reveal.id, outcome: .revealed, file: file)), now: 2)
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
        _ = flow.outbound(now: 2)
        for second in stride(from: 3.0, through: 1000, by: 5) {
            flow.receive(MacStorage(notice: notice, reply: nil, working: move.id), now: second)
        }
        flow.expire(now: 1004)
        XCTAssertEqual(flow.step, .waiting(move), "a large copy has no time limit while the Mac reports it")
        flow.disconnected()
        XCTAssertEqual(flow.step, .unconfirmed(move))
        XCTAssertNil(flow.submit(.move(file: "a", destination: "d"), now: 1001), "a second move needs a new Finder check")
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: move.id, outcome: .needsAttention, file: file)), now: 1100)
        XCTAssertEqual(flow.result?.outcome, .needsAttention)
        XCTAssertEqual(flow.step, .idle)
    }

    func testLateMoveReplyStillSettlesTheMoveAfterTheNextStepStarted() throws {
        var flow = StorageFlow()
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        _ = flow.outbound(now: 0)
        flow.receive(listing(for: scan), now: 1)
        let reveal = try XCTUnwrap(flow.submit(.reveal(file: "a"), now: 1))
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: reveal.id, outcome: .revealed, file: file)), now: 2)
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
        _ = flow.outbound(now: 0)
        flow.disconnected()
        // The link comes back and the user lists the folder again before the Mac's move reply arrives.
        let rescan = try XCTUnwrap(flow.submit(.scan, now: 10))
        XCTAssertEqual(flow.lostMove, move)
        _ = flow.outbound(now: 0)
        flow.receive(listing(for: rescan), now: 11)
        XCTAssertEqual(flow.listing?.files, [file])
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: move.id, outcome: .moved, file: file,
                                                                   destination: "Backup", freeBefore: 1, freeAfter: 2)), now: 12)
        XCTAssertEqual(flow.result?.outcome, .moved)
        XCTAssertEqual(flow.listing?.files, [], "the moved file leaves the newer listing too")
        XCTAssertNil(flow.lostMove)
        XCTAssertEqual(flow.outbound(now: 0), PhoneStorage(request: nil, acknowledged: move.id))
    }

    func testUnconfirmedReviewDoesNotReplaceAConfirmedMove() throws {
        for kind in [StorageRequest.Kind.scan, .reveal(file: "a")] {
            var flow = try revealedFlow()
            let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
            _ = flow.outbound(now: 2)
            flow.disconnected()
            XCTAssertNil(flow.unconfirmedReview)
            let review = try XCTUnwrap(flow.submit(kind, now: 3))
            _ = flow.outbound(now: 3)
            let moved = StorageReply(request: move.id, outcome: .moved, file: file, destination: "Backup")
            flow.receive(MacStorage(notice: nil, reply: moved), now: 4)
            flow.disconnected()
            XCTAssertEqual(flow.unconfirmedReview, review)
            XCTAssertEqual(flow.result, moved)
            XCTAssertNil(flow.unresolvedMove)
            flow.receive(MacStorage(notice: nil, reply: StorageReply(request: review.id, outcome: .sourceChanged)), now: 5)
            XCTAssertNil(flow.unconfirmedReview)
            XCTAssertEqual(flow.move?.reply, moved)
        }
    }

    func testFirstSuggestionPreservesWhyAMoveWasNeverSent() throws {
        var flow = try revealedFlow(manual: true)
        let move = try XCTUnwrap(flow.submit(.move(file: file.id, destination: "d"), now: 2))
        let failure = StorageReply(request: move.id, outcome: .failed, detail: "Nothing was moved.")
        flow.withdraw(move, because: failure)
        flow.receive(MacStorage(notice: notice, reply: nil), now: 3)
        XCTAssertNil(flow.listing)
        XCTAssertNil(flow.move)
        XCTAssertEqual(flow.result, failure)
        XCTAssertNil(flow.outbound(now: 3)?.request)
        XCTAssertNil(flow.outbound(now: 3)?.lookup)
        flow.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 4)
        XCTAssertNil(flow.result)
    }

    func testFirstSuggestionInvalidatesManualFileSelection() throws {
        var flow = try revealedFlow(manual: true)
        XCTAssertEqual(flow.revealed, file)
        flow.receive(MacStorage(notice: notice, reply: nil), now: 3)
        XCTAssertNil(flow.listing)
        XCTAssertNil(flow.revealed)
        XCTAssertNil(flow.result)
        XCTAssertNil(flow.submit(.move(file: file.id, destination: "d"), now: 3))
    }

    func testRepliesForOtherRequestsAndANewSuggestionDoNotMixWithTheCurrentOne() throws {
        var flow = StorageFlow()
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: UUID(), outcome: .moved, file: file)), now: 0)
        XCTAssertNil(flow.result, "a reply nobody is waiting for is only acknowledged")
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        _ = flow.outbound(now: 0)
        flow.receive(listing(for: scan), now: 1)
        let next = StorageNotice(id: UUID(), threshold: notice.threshold, resolved: false)
        flow.receive(MacStorage(notice: next, reply: nil), now: 2)
        XCTAssertNil(flow.listing)
        flow.receive(MacStorage(notice: StorageNotice(id: next.id, threshold: next.threshold, resolved: true), reply: nil), now: 3)
        XCTAssertNil(flow.openSuggestion)
    }

    private func revealedFlow(manual: Bool = false) throws -> StorageFlow {
        let alert = manual ? nil : notice
        var flow = StorageFlow()
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: alert, reply: listing(for: scan).reply), now: 1)
        let reveal = try XCTUnwrap(flow.submit(.reveal(file: file.id), now: 1))
        _ = flow.outbound(now: 1)
        flow.receive(MacStorage(notice: alert, reply: StorageReply(request: reveal.id, outcome: .revealed, file: file)), now: 2)
        return flow
    }

    func testMoveTheMacNeverStartsEndsAndIsLookedUpNotSentAgain() throws {
        var flow = try revealedFlow()
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
        XCTAssertEqual(flow.move?.file, file)
        XCTAssertEqual(flow.move?.destination, "Backup")
        XCTAssertEqual(flow.outbound(now: 2)?.request, move)
        // The link stays live but the Mac never says it started the move.
        for second in stride(from: 3.0, to: 17, by: 1) { flow.receive(MacStorage(notice: notice, reply: nil), now: second) }
        XCTAssertEqual(flow.step, .waiting(move))
        flow.receive(MacStorage(notice: notice, reply: nil), now: 17)
        XCTAssertEqual(flow.step, .unconfirmed(move), "Moving does not last forever when the Mac ignores the move")
        let asked = try XCTUnwrap(flow.outbound(now: 18))
        XCTAssertNil(asked.request, "the move is never sent again")
        XCTAssertEqual(asked.lookup, move.id)
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: move.id, outcome: .unknown)), now: 19)
        // No record is not a result: the move stays unconfirmed and is asked about again later.
        XCTAssertEqual(flow.step, .unconfirmed(move))
        XCTAssertEqual(flow.result?.outcome, .unknown)
        XCTAssertNil(flow.move?.reply)
        XCTAssertEqual(flow.outbound(now: 20), PhoneStorage(request: nil, acknowledged: move.id))
        XCTAssertEqual(flow.outbound(now: 19 + StorageFlow.recheckDelay)?.lookup, move.id)
    }

    func testMoveTheMacStopsReportingIsNoLongerAwaited() throws {
        var flow = try revealedFlow()
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
        _ = flow.outbound(now: 2)
        flow.receive(MacStorage(notice: notice, reply: nil, working: move.id), now: 3)
        flow.receive(MacStorage(notice: notice, reply: nil), now: 12.9)
        XCTAssertEqual(flow.step, .waiting(move))
        flow.receive(MacStorage(notice: notice, reply: nil), now: 13)
        XCTAssertEqual(flow.step, .unconfirmed(move))
        XCTAssertEqual(flow.outbound(now: 14)?.lookup, move.id)
    }

    func testOnlyOneMoveIsUnresolvedAtATimeAndADiskWithAProblemCannotBeChosen() throws {
        var flow = StorageFlow()
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        _ = flow.outbound(now: 0)
        flow.receive(MacStorage(notice: notice, reply: StorageReply(
            request: scan.id, outcome: .listed, folder: "Downloads", files: [file],
            destinations: [StorageDestination(id: "d", name: "Backup", freeBytes: 1),
                           StorageDestination(id: "x", name: "Stick", freeBytes: 1, format: "ExFAT", problem: "No.")])), now: 1)
        let reveal = try XCTUnwrap(flow.submit(.reveal(file: "a"), now: 1))
        _ = flow.outbound(now: 1)
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: reveal.id, outcome: .revealed, file: file)), now: 2)
        XCTAssertNil(flow.submit(.move(file: "a", destination: "x"), now: 2), "a disk that cannot keep the file is refused")
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
        _ = flow.outbound(now: 2)
        flow.disconnected()
        let again = try XCTUnwrap(flow.submit(.reveal(file: "a"), now: 3))
        _ = flow.outbound(now: 3)
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: again.id, outcome: .revealed, file: file)), now: 4)
        XCTAssertNil(flow.submit(.move(file: "a", destination: "d"), now: 4), "the earlier move is still unresolved")
        XCTAssertEqual(flow.lostMove, move)
    }

    func testSaveIsRequiredJustBeforeFirstDeliveryAndNeverForCancelledMoves() throws {
        var flow = try revealedFlow(manual: true)
        let request = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
        var saved: [StorageMoveRecord] = []
        var cancelled = flow
        cancelled.disconnected()
        XCTAssertNil(cancelled.outbound(now: 3, saveMove: { saved.append($0); return true })?.request)
        XCTAssertTrue(saved.isEmpty)
        var failed = flow
        XCTAssertNil(failed.outbound(now: 3, saveMove: { _ in false })?.request)
        XCTAssertNil(failed.move)
        XCTAssertEqual(failed.result?.outcome, .failed)
        XCTAssertNil(failed.outbound(now: 4)?.request)
        XCTAssertEqual(flow.outbound(now: 3, saveMove: { saved.append($0); return true })?.request, request)
        XCTAssertNil(flow.outbound(now: 4, saveMove: { saved.append($0); return true })?.request)
        XCTAssertEqual(saved.map(\.request), [request])
        var restored = StorageFlow(restoring: try XCTUnwrap(saved.first))
        XCTAssertEqual(restored.outbound(now: 5)?.lookup, request.id)
    }

    func testFailedMoveRecoversItsJournalDetailsAfterSharingResumes() throws {
        for hidden in [true, false] {
            var flow = try revealedFlow(manual: true)
            let request = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
            _ = flow.outbound(now: 2)
            let failed = StorageReply(request: request.id, outcome: .failed, file: file,
                                      destination: "Backup", detail: "The file is locked.")
            flow.receive(MacStorage(notice: nil, reply: hidden ? failed.withheld : failed, withheld: hidden), now: 3)
            flow.receive(nil, now: 4)
            let record = try XCTUnwrap(flow.move)
            XCTAssertNil(record.reply?.detail)
            var restored = StorageFlow(restoring: record)
            restored.receive(MacStorage(notice: nil, reply: nil), now: 5)
            let outbound = restored.outbound(now: 6)
            XCTAssertNil(outbound?.request)
            XCTAssertEqual(outbound?.lookup, request.id)
            // The journal exists, but its disk is offline. This is not a refusal.
            let offline = StorageReply(request: request.id, outcome: .unknown, settled: false)
            restored.receive(MacStorage(notice: nil, reply: offline), now: 7)
            XCTAssertTrue(restored.awaitingFullResult)
            XCTAssertNil(restored.outbound(now: 36)?.lookup)
            let retry = restored.outbound(now: 37)
            XCTAssertEqual(retry?.lookup, request.id)
            XCTAssertNil(retry?.request)
            restored.receive(MacStorage(notice: nil, reply: failed), now: 38)
            XCTAssertEqual(restored.result, failed)
            XCTAssertNil(restored.outbound(now: 100)?.lookup)
        }
    }

    func testRejectedMoveWithoutAFileDoesNotRepeatDetailLookupWhenSharingResumes() throws {
        for hidden in [false, true] {
            var flow = try revealedFlow(manual: true)
            let request = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
            _ = flow.outbound(now: 2)
            let rejected = StorageReply(request: request.id, outcome: .failed, detail: "The file list changed.")
            flow.receive(MacStorage(notice: nil, reply: hidden ? rejected.withheld : rejected, withheld: hidden), now: 3)
            flow.receive(nil, now: 4)
            let record = try XCTUnwrap(flow.move)
            XCTAssertNil(record.reply?.detail)
            if !hidden { XCTAssertNil(record.fullResultPending) }
            var restored = StorageFlow(restoring: record)
            restored.receive(MacStorage(notice: nil, reply: nil), now: 5)
            if hidden {
                // A generic failure received during withholding could have a journal entry.
                XCTAssertEqual(restored.outbound(now: 6)?.lookup, request.id)
                restored.receive(MacStorage(notice: nil, reply: StorageReply(request: request.id, outcome: .unknown)), now: 7)
            }
            XCTAssertFalse(restored.awaitingFullResult)
            XCTAssertEqual(restored.result?.outcome, .failed)
            XCTAssertNil(restored.outbound(now: 100)?.lookup)
        }
    }

    func testUnsentMoveIsSettledLocallyWhenItsReviewEnds() throws {
        for interruption in ["folder", "sharing", "disconnect", "notice"] {
            var flow = try revealedFlow(manual: true)
            let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
            switch interruption {
            case "sharing": flow.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 3)
            case "disconnect": flow.disconnected()
            case "notice": flow.receive(MacStorage(notice: notice, reply: nil), now: 3)
            default: flow.receive(MacStorage(notice: nil, reply: nil, reviewID: UUID()), now: 3)
            }
            XCTAssertEqual(flow.step, .idle, interruption)
            XCTAssertNil(flow.outbound(now: 4)?.request, interruption)
            let record = try XCTUnwrap(flow.move)
            XCTAssertEqual(record.reply?.request, move.id)
            XCTAssertEqual(record.reply?.isFinal, true)
            XCTAssertEqual(flow.result, record.reply)
            var restored = StorageFlow(restoring: record)
            restored.receive(nil, now: 5)
            restored.receive(MacStorage(notice: nil, reply: nil, reviewID: UUID()), now: 6)
            XCTAssertNil(restored.unresolvedMove)
            XCTAssertNil(restored.outbound(now: 7))
        }
    }

    func testInterruptedRescanStillExplainsFolderChangeWhileLookingUpAMove() throws {
        var flow = try revealedFlow(manual: true)
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
        _ = flow.outbound(now: 2)
        flow.disconnected()
        var restored = StorageFlow(restoring: try XCTUnwrap(flow.move))
        restored.receive(MacStorage(notice: nil, reply: nil, reviewID: UUID()), now: 3)
        _ = try XCTUnwrap(restored.submit(.scan, now: 4))
        restored.receive(MacStorage(notice: nil, reply: nil, reviewID: UUID()), now: 5)
        XCTAssertTrue(restored.reviewChanged)
        XCTAssertEqual(restored.outbound(now: 6)?.lookup, move.id)
    }

    func testReviewChangeClearsSelectionAndLateRepliesButPreservesAcceptedMove() throws {
        let replacement = UUID()
        let changed = MacStorage(notice: nil, reply: nil, reviewID: replacement)
        var flow = try revealedFlow(manual: true)
        var moving = flow
        var late = flow
        let rescan = try XCTUnwrap(late.submit(.scan, now: 2))
        _ = late.outbound(now: 2)
        late.receive(changed, now: 3)
        late.receive(MacStorage(notice: nil, reply: listing(for: rescan).reply, reviewID: replacement), now: 4)
        XCTAssertNil(late.listing)
        XCTAssertFalse(late.isWaiting)
        flow.receive(changed, now: 3)
        XCTAssertTrue(flow.reviewChanged)
        XCTAssertNil(flow.listing)
        XCTAssertNil(flow.revealed)
        XCTAssertNil(flow.submit(.move(file: "a", destination: "d"), now: 3))
        let fresh = try XCTUnwrap(flow.submit(.scan, now: 4))
        XCTAssertFalse(flow.reviewChanged)
        _ = flow.outbound(now: 4)
        flow.receive(MacStorage(notice: nil, reply: listing(for: fresh).reply, reviewID: replacement), now: 5)
        XCTAssertNotNil(flow.listing)
        flow.receive(MacStorage(notice: nil, reply: nil, reviewID: UUID()), now: 6)
        XCTAssertNil(flow.listing)
        let move = try XCTUnwrap(moving.submit(.move(file: "a", destination: "d"), now: 2))
        _ = moving.outbound(now: 2)
        moving.receive(changed, now: 3)
        XCTAssertEqual(moving.unresolvedMove?.request, move)
        moving.receive(MacStorage(notice: nil, reply: StorageReply(request: move.id, outcome: .moved),
                                  reviewID: replacement), now: 4)
        XCTAssertEqual(moving.result?.outcome, .moved)
        XCTAssertNil(moving.unresolvedMove)
    }

    func testFileReviewCannotCrossASharingInterruption() throws {
        for stage in ["queued", "sent", "disconnected"] {
            for kind in [StorageRequest.Kind.scan, .reveal(file: "a")] {
                var flow = try revealedFlow()
                let request = try XCTUnwrap(flow.submit(kind, now: 2))
                if stage != "queued" { _ = flow.outbound(now: 2) }
                if stage == "disconnected" { flow.disconnected() }
                flow.receive(MacStorage(notice: nil, reply: nil, withheld: true), now: 3)
                XCTAssertNil(flow.outbound(now: 3)?.request)
                XCTAssertEqual(flow.step, .idle)
                let late = kind == .scan
                    ? StorageReply(request: request.id, outcome: .listed, folder: "Downloads", files: [file])
                    : StorageReply(request: request.id, outcome: .revealed, file: file)
                flow.receive(MacStorage(notice: nil, reply: late), now: 4)
                XCTAssertNil(flow.listing)
                XCTAssertNil(flow.revealed)
                XCTAssertNil(flow.result)
                XCTAssertEqual(flow.outbound(now: 4)?.acknowledged, request.id)
                XCTAssertNotNil(flow.submit(.scan, now: 5))
            }
        }
    }

    func testDiskSpaceThatStopsBeingSharedWithdrawsFilesButKeepsTheMove() throws {
        var flow = try revealedFlow()
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
        _ = flow.outbound(now: 2)
        flow.receive(MacStorage(notice: notice, reply: nil, working: move.id), now: 3)
        flow.receive(MacStorage(notice: nil, reply: nil, working: move.id, withheld: true), now: 4)
        XCTAssertTrue(flow.withheld)
        XCTAssertNil(flow.notice)
        XCTAssertNil(flow.listing, "the file list leaves the iPhone")
        XCTAssertNil(flow.submit(.scan, now: 4), "nothing new starts while disk space is not shared")
        XCTAssertEqual(flow.step, .waiting(move), "the accepted move is still followed")
        flow.receive(MacStorage(notice: nil, reply: StorageReply(request: move.id, outcome: .moved), withheld: true), now: 5)
        XCTAssertEqual(flow.result?.outcome, .moved)
        XCTAssertEqual(flow.move?.file, file, "the phone still knows which file it was")
        XCTAssertNil(flow.result?.freeBefore)
        flow.receive(MacStorage(notice: notice, reply: nil), now: 6)
        XCTAssertFalse(flow.withheld)
        XCTAssertNotNil(flow.submit(.scan, now: 6))
    }

    func testRestoredMoveIsLookedUpAndARestoredResultShowsAgain() throws {
        let request = StorageRequest(kind: .move(file: "a", destination: "d"))
        var flow = StorageFlow(restoring: StorageMoveRecord(request: request, file: file, destination: "Backup", folder: "Downloads"))
        XCTAssertEqual(flow.step, .unconfirmed(request))
        XCTAssertEqual(flow.outbound(now: 0), PhoneStorage(request: nil, acknowledged: nil, lookup: request.id))
        XCTAssertNil(flow.submit(.move(file: "a", destination: "d"), now: 0))
        let reply = StorageReply(request: request.id, outcome: .moved, file: file, destination: "Backup", freeBefore: 1, freeAfter: 9)
        flow.receive(MacStorage(notice: nil, reply: reply), now: 1)
        XCTAssertEqual(flow.move?.reply, reply)
        let again = StorageFlow(restoring: try XCTUnwrap(flow.move))
        XCTAssertEqual(again.step, .idle)
        XCTAssertEqual(again.result, reply, "the measured result survives a relaunch")
    }

    func testWithheldReplyKeepsOnlyWhatHappenedToAMove() {
        let id = UUID()
        let moved = StorageReply(request: id, outcome: .moved, file: file, destination: "Backup", freeBefore: 1, freeAfter: 2)
        XCTAssertEqual(moved.withheld, StorageReply(request: id, outcome: .moved))
        let listed = StorageReply(request: id, outcome: .listed, folder: "Downloads", files: [file])
        XCTAssertEqual(listed.withheld, StorageReply(request: id, outcome: .notShared))
        XCTAssertEqual(StorageReply(request: id, outcome: .revealed, file: file).withheld.outcome, .notShared)
        XCTAssertEqual(StorageReply(request: id, outcome: .failed, file: file).withheld.file, nil)
    }
}
