import Foundation
import MacLoungeKit
import XCTest

final class HostRefusalsTests: XCTestCase {
  private func frame(_ id: String, _ type: String) -> Data {
    try! JSONSerialization.data(withJSONObject: ["v": 1, "id": id, "type": type, "body": [:]]) + Data([10])
  }

  func testARefusedRequestLeavesTheQueueButIsKeptWithANotice() {
    var refusals = HostRefusals()
    var queue = [frame("a", "room_post"), frame("b", "room_stop"), frame("c", "event")]
    refusals.ack("c", ok: true, queue: &queue)
    refusals.ack("a", ok: false, queue: &queue)
    XCTAssertEqual(queue.map { HostRefusals.id($0) }, ["b"])
    XCTAssertEqual(refusals.frames.map { HostRefusals.id($0) }, ["a"])
    XCTAssertEqual(
      refusals.notice,
      "Lounge could not accept these requests: room message (total: 1). The host may be out of date. "
        + "Restart the latest Lounge host, then select Retry. Each request is processed only once.")
  }

  func testAnAckWithoutOkAndARepeatedRefusalChangeNothingMore() {
    var refusals = HostRefusals()
    var queue = [frame("a", "room_post"), frame("a", "room_post")]
    refusals.ack("a", ok: nil, queue: &queue)
    XCTAssertTrue(queue.isEmpty)
    XCTAssertNil(refusals.notice, "an older ack without ok means the host took it")
    queue = [frame("b", "room_stop")]
    refusals.ack("b", ok: false, queue: &queue)
    queue = [frame("b", "room_stop")]
    refusals.ack("b", ok: false, queue: &queue)
    refusals.ack("unknown", ok: false, queue: &queue)
    XCTAssertEqual(refusals.frames.count, 1, "the same request is kept once")
  }

  func testSendingAgainGivesEachRefusedRequestOnceWithItsOwnId() {
    var refusals = HostRefusals()
    var queue = [frame("a", "room_post"), frame("b", "phone_confirm")]
    refusals.ack("a", ok: false, queue: &queue)
    refusals.ack("b", ok: false, queue: &queue)
    XCTAssertTrue(refusals.notice?.contains("room message, iPhone confirmation (total: 2)") ?? false)
    let again = refusals.retry()
    XCTAssertEqual(again.map { HostRefusals.id($0) }, ["a", "b"])
    XCTAssertTrue(refusals.retry().isEmpty, "a second press sends nothing")
    XCTAssertNil(refusals.notice)
  }

  func testARequestStoppedBetweenTheTwoFilesIsKeptOnceAndSentAgain() {
    // The refused file is written first, so a stop before the queue is written leaves the request in both.
    let queued = [frame("a", "room_post"), frame("c", "event")]
    let refusals = HostRefusals(frames: [frame("a", "room_post"), frame("b", "room_stop"), frame("b", "room_stop")],
                                queued: queued)
    XCTAssertEqual(refusals.frames.map { HostRefusals.id($0) }, ["b"], "a stays in the queue only, b once")
    XCTAssertEqual(
      refusals.phoneNotice,
      "Requests not received by the Mac host: 1. Messages and stop requests missing from the room were not processed. "
        + "Restart the latest Lounge host on your Mac, then select Retry in Lounge.")
    XCTAssertNil(HostRefusals().phoneNotice)
  }

  func testThePhoneHearsOfARefusalAndAnEarlierMacSaysNothing() throws {
    let metrics = Metrics(cpuPercent: 1, memoryUsed: 1, memoryTotal: 2, diskFree: nil)
    let poll = try JSONDecoder().decode(
      MacPoll.self, from: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil, loungeRefused: "안내")))
    XCTAssertEqual(poll.loungeRefused, "안내")
    let earlier = try JSONDecoder().decode(
      MacPoll.self, from: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil)))
    XCTAssertNil(earlier.loungeRefused)
  }

  func testADecisionFromAnEarlierGenerationIsDroppedNotKeptForRetry() {
    var refusals = HostRefusals()
    var queue = [frame("a", "approval_decision")]
    XCTAssertTrue(refusals.ack("a", ok: false, reason: "old_generation", queue: &queue))
    XCTAssertTrue(queue.isEmpty)
    XCTAssertTrue(refusals.frames.isEmpty, "sending it again can never be right")
  }

  func testTheMacStampsTheSameRequestsTheHostsBindToAGeneration() throws {
    let schema = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "lounge/schemas/host-frames.json")
    let lists = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: schema)) as? [String: Any])
    XCTAssertEqual(Set(lists["generation_bound"] as? [String] ?? []), HostRefusals.generationBound)
  }
}
