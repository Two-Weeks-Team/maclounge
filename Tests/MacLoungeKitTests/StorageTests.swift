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
        XCTAssertEqual(StorageLimits.recoveryLevel(for: 15_000_000_000), 17_000_000_000)
        XCTAssertNil(watch.observe(free: 15_500_000_000, now: 121), "just above the level is not recovery")
        XCTAssertNil(watch.observe(free: 16_999_999_999, now: 122))
        XCTAssertEqual(watch.observe(free: 17_000_000_000, now: 123), .resolved(id!))
        XCTAssertEqual(watch.notice, StorageNotice(id: id!, threshold: 15_000_000_000, resolved: true))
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
        watch.setThreshold(30_000_000_000)
        XCTAssertEqual(watch.notice, StorageNotice(id: id!, threshold: 30_000_000_000, resolved: false))
        XCTAssertEqual(watch.observe(free: 40_000_000_000, now: 121), .resolved(id!))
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
        XCTAssertEqual(flow.outbound(), PhoneStorage(request: scan, acknowledged: nil))
        XCTAssertNil(flow.outbound())
        flow.receive(listing(for: scan), now: 1)
        XCTAssertEqual(flow.step, .idle)
        XCTAssertEqual(flow.listing?.files, [file])
        XCTAssertEqual(flow.outbound(), PhoneStorage(request: nil, acknowledged: scan.id))
    }

    func testMoveNeedsTheFileFinderConfirmed() throws {
        var flow = StorageFlow()
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        _ = flow.outbound()
        flow.receive(listing(for: scan), now: 1)
        XCTAssertNil(flow.submit(.move(file: "a", destination: "d"), now: 2), "not selected in Finder yet")
        let reveal = try XCTUnwrap(flow.submit(.reveal(file: "a"), now: 2))
        _ = flow.outbound()
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: reveal.id, outcome: .selectionDiffers, file: file)), now: 3)
        XCTAssertNil(flow.revealed)
        XCTAssertNil(flow.submit(.move(file: "a", destination: "d"), now: 3))
        let again = try XCTUnwrap(flow.submit(.reveal(file: "a"), now: 4))
        _ = flow.outbound()
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: again.id, outcome: .revealed, file: file)), now: 5)
        XCTAssertEqual(flow.revealed, file)
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 6))
        _ = flow.outbound()
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: move.id, outcome: .moved, file: file,
                                                                   destination: "Backup", freeBefore: 1, freeAfter: 5_000_000_001)), now: 400)
        XCTAssertEqual(flow.result?.freedBytes, 5_000_000_000)
        XCTAssertEqual(flow.listing?.files, [], "the moved file leaves the list")
        XCTAssertNil(flow.revealed)
    }

    func testQuickRequestsExpireAndALateReplyStillSettlesThem() throws {
        var flow = StorageFlow()
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        _ = flow.outbound()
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
        _ = flow.outbound()
        flow.receive(listing(for: scan), now: 1)
        let reveal = try XCTUnwrap(flow.submit(.reveal(file: "a"), now: 1))
        _ = flow.outbound()
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: reveal.id, outcome: .revealed, file: file)), now: 2)
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
        _ = flow.outbound()
        flow.expire(now: 1000)
        XCTAssertEqual(flow.step, .waiting(move), "large copies have no time limit while connected")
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
        _ = flow.outbound()
        flow.receive(listing(for: scan), now: 1)
        let reveal = try XCTUnwrap(flow.submit(.reveal(file: "a"), now: 1))
        _ = flow.outbound()
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: reveal.id, outcome: .revealed, file: file)), now: 2)
        let move = try XCTUnwrap(flow.submit(.move(file: "a", destination: "d"), now: 2))
        _ = flow.outbound()
        flow.disconnected()
        // The link comes back and the user lists the folder again before the Mac's move reply arrives.
        let rescan = try XCTUnwrap(flow.submit(.scan, now: 10))
        XCTAssertEqual(flow.lostMove, move)
        _ = flow.outbound()
        flow.receive(listing(for: rescan), now: 11)
        XCTAssertEqual(flow.listing?.files, [file])
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: move.id, outcome: .moved, file: file,
                                                                   destination: "Backup", freeBefore: 1, freeAfter: 2)), now: 12)
        XCTAssertEqual(flow.result?.outcome, .moved)
        XCTAssertEqual(flow.listing?.files, [], "the moved file leaves the newer listing too")
        XCTAssertNil(flow.lostMove)
        XCTAssertEqual(flow.outbound(), PhoneStorage(request: nil, acknowledged: move.id))
    }

    func testRepliesForOtherRequestsAndANewSuggestionDoNotMixWithTheCurrentOne() throws {
        var flow = StorageFlow()
        flow.receive(MacStorage(notice: notice, reply: StorageReply(request: UUID(), outcome: .moved, file: file)), now: 0)
        XCTAssertNil(flow.result, "a reply nobody is waiting for is only acknowledged")
        let scan = try XCTUnwrap(flow.submit(.scan, now: 0))
        _ = flow.outbound()
        flow.receive(listing(for: scan), now: 1)
        let next = StorageNotice(id: UUID(), threshold: notice.threshold, resolved: false)
        flow.receive(MacStorage(notice: next, reply: nil), now: 2)
        XCTAssertNil(flow.listing)
        flow.receive(MacStorage(notice: StorageNotice(id: next.id, threshold: next.threshold, resolved: true), reply: nil), now: 3)
        XCTAssertNil(flow.openSuggestion)
    }
}
