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
      "라운지 호스트가 방 메시지 1건을 받지 않았어요. 호스트가 이 Mac보다 이전 버전일 수 있어요. "
        + "Lounge 호스트를 최신 버전으로 다시 시작한 뒤 ‘다시 보내기’를 누르세요. 같은 요청은 한 번만 처리돼요.")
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
    XCTAssertTrue(refusals.notice?.contains("방 메시지, iPhone 확인 2건") ?? false)
    let again = refusals.retry()
    XCTAssertEqual(again.map { HostRefusals.id($0) }, ["a", "b"])
    XCTAssertTrue(refusals.retry().isEmpty, "a second press sends nothing")
    XCTAssertNil(refusals.notice)
  }
}
