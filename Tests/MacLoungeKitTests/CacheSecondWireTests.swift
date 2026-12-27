import Foundation
import XCTest
@testable import MacLoungeKit

final class CacheSecondWireTests: XCTestCase {
  func testMixedPutBackAndSecondAnswerCannotDispatchEither() throws {
    let id = UUID(), look = UUID()
    let req = CacheReturnRequest(offer: id, target: "digest", revision: 4,
                                 choice: .init(look: look, generation: 2, indices: [0]))
    let data = try JSONEncoder().encode(PhoneStatus(action: nil, cacheReturn: req))
    var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var both = try XCTUnwrap(raw["cacheReturn"] as? [String: Any])
    let key: [String: Any] = ["offer": id.uuidString, "look": look.uuidString, "generation": 2,
                              "index": 0, "decision": UUID().uuidString]
    both["second"] = ["key": key, "choice": "approvePermanently"] as [String: Any]
    raw["cacheReturn"] = both
    let status = try JSONDecoder().decode(PhoneStatus.self, from: JSONSerialization.data(withJSONObject: raw))
    XCTAssertNil(status.cacheReturn)
  }

  private let id = UUID(), look = UUID(), decision = UUID()
  private let start = Date(timeIntervalSince1970: 100)
  private var req: CacheReturnRequest { .init(offer: id, target: "digest", revision: 4) }
  private var rows: [CacheOutcome.Folder] {
    [.init(name: "U", state: .moved), .init(name: "V", state: .moved)]
  }

  private func view(_ question: CacheSecondQuestion? = nil, result: CacheSecondResult? = nil,
                    look: UUID? = nil, generation: Int = 2, busy: Bool = false,
                    folders: [CacheOutcome.Folder]? = nil) -> CacheReturnView {
    .init(offer: id, look: look ?? self.look, generation: generation, inFlight: busy,
          folders: folders ?? rows, question: question, secondResult: result)
  }

  private func gate() throws -> CacheSecondGate {
    try XCTUnwrap(CacheSecondGate(decision: decision, request: req, view: view(), index: 1,
                                  now: start, expires: start.addingTimeInterval(10)))
  }

  private func wire<T: Codable>(_ value: T) throws -> T {
    let frame = try Wire.encode(value)
    XCTAssertEqual(try Wire.bodyLength(frame.prefix(4)), frame.count - 4)
    return try Wire.decode(T.self, body: frame.dropFirst(4))
  }

  private func receive(_ phone: inout CacheDecision, _ snapshot: CacheReturnView?, _ time: Double,
                       shared: Bool? = true) throws {
    let poll = MacPoll(metrics: Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                       receipt: nil, cacheShared: shared, cacheReturn: snapshot)
    let decoded = try wire(poll.fittingRoom())
    phone.receive(offer: nil, outcome: nil, now: time, shared: decoded.cacheShared, returned: decoded.cacheReturn)
  }

  private func offered(_ gate: CacheSecondGate) throws -> CacheDecision {
    let moved = CacheOffer(id: id, target: "digest", revision: 4, project: "Atlas", kind: "build",
                           allocated: 800, lastChanged: nil, expires: start, secondsLeft: 10)
    var phone = CacheDecision()
    phone.receive(offer: moved, outcome: nil, now: 1)
    _ = try XCTUnwrap(phone.choose(moved, approve: true, now: 2))
    phone.receive(offer: nil, outcome: .init(offer: id, state: .moved, freeBefore: 8, freeAfter: 10,
                                            folders: rows), now: 3, shared: true)
    XCTAssertNil(phone.returnRequest?.second)
    try receive(&phone, view(gate.question(current: view(), now: start)), 4)
    return phone
  }

  private func send(_ phone: inout CacheDecision, _ choice: CacheSecondReply.Choice) throws -> CacheReturnRequest {
    let key = try XCTUnwrap(phone.secondQuestion(now: 5))
    XCTAssertTrue(phone.chooseSecond(key, choice: choice, now: 5))
    XCTAssertFalse(phone.putBack(1))
    XCTAssertFalse(phone.chooseSecond(key, choice: choice, now: 5))
    XCTAssertNil(phone.returnRequest?.second)
    let status = try wire(PhoneStatus(action: nil, cacheReturn: phone.takeReturnRequest(now: 6)))
    XCTAssertNil(status.cacheAnswer)
    let sent = try XCTUnwrap(status.cacheReturn)
    XCTAssertNil(sent.choice)
    XCTAssertEqual(sent.second?.choice, choice)
    XCTAssertEqual(phone.takeReturnRequest(now: 7)?.second?.choice, .status)
    return sent
  }

  func testExplicitAnswerOnceAndReadOnlyAfterLoss() throws {
    let mac = try gate()
    var phone = try offered(mac)
    XCTAssertNil(mac.take(try XCTUnwrap(phone.returnRequest), current: view(), now: start))
    let sent = try send(&phone, .approvePermanently)
    XCTAssertEqual(sent.second?.key.index, 1)
    XCTAssertEqual(mac.take(sent, current: view(), now: start), .approvePermanently)
    XCTAssertNil(mac.take(sent, current: view(), now: start))
    let persisted = try JSONEncoder().encode(phone.saved)
    XCTAssertFalse(String(decoding: persisted, as: UTF8.self).contains("approvePermanently"))
    var reopened = CacheDecision(restoring: try JSONDecoder().decode(CacheDecision.Saved.self, from: persisted))
    try receive(&reopened, view(look: UUID(), generation: 3, busy: true), 10)
    XCTAssertEqual(reopened.takeReturnRequest(now: 10)?.second?.choice, .status)
    XCTAssertFalse(reopened.putBack(1))
    XCTAssertEqual(reopened.secondResult?.state, .unknown)
    let result = CacheSecondResult(key: try XCTUnwrap(sent.second?.key), state: .completed, verifiedDeltaBytes: 0)
    try receive(&reopened, view(result: result, look: UUID(), generation: 3,
                                folders: [rows[0], .init(name: "V", state: .unknown)]), 11)
    XCTAssertEqual(reopened.secondResult, result)
    XCTAssertTrue(reopened.canPutBack(0))
    XCTAssertFalse(reopened.canPutBack(1))
    XCTAssertNil(reopened.returnRequest?.second)
  }

  func testDismissPostponeAndDeclineNeverApprove() throws {
    let mac = try gate()
    var phone = try offered(mac)
    let key = try XCTUnwrap(phone.secondQuestion(now: 4))
    XCTAssertFalse(phone.chooseSecond(key, choice: .status, now: 5))
    phone.dismissSecond()
    try receive(&phone, view(mac.question(current: view(), now: start)), 6)
    XCTAssertNil(phone.secondQuestion(now: 6))
    XCTAssertNil(phone.takeReturnRequest(now: 6)?.second)
    var other = try offered(mac)
    let sent = try send(&other, .decline)
    XCTAssertEqual(mac.take(sent, current: view(), now: start), .decline)
    XCTAssertNil(mac.take(sent, current: view(), now: start))
    let result = CacheSecondResult(key: key, state: .cancelled, verifiedDeltaBytes: 800)
    try receive(&other, view(result: result, generation: 3), 7)
    XCTAssertEqual(other.secondResult?.state, .cancelled)
    XCTAssertNil(other.secondResult?.deltaBytes)
    XCTAssertTrue(other.putBack(1))
  }

  func testPutBackAndSecondChoiceAreMutuallyExclusive() throws {
    let mac = try gate()
    var phone = try offered(mac)
    let key = try XCTUnwrap(phone.secondQuestion(now: 5))
    XCTAssertTrue(phone.putBack(1))
    XCTAssertFalse(phone.chooseSecond(key, choice: .approvePermanently, now: 5))
    let d2 = try XCTUnwrap(phone.takeReturnRequest(now: 6))
    XCTAssertNil(d2.second)
    XCTAssertEqual(d2.choice?.indices, [1])
    XCTAssertNil(mac.take(d2, current: view(), now: start))
    XCTAssertNil(mac.question(current: view(), now: start))
  }

  func testExpireOnEitherClockAndDoNotExtend() throws {
    let mac = try gate()
    var phone = try offered(mac)
    let key = try XCTUnwrap(phone.secondQuestion(now: 5))
    try receive(&phone, view(mac.question(current: view(), now: start)), 12)
    XCTAssertTrue(phone.chooseSecond(key, choice: .approvePermanently, now: 13.99))
    XCTAssertNil(phone.takeReturnRequest(now: 14)?.second)
    var other = try offered(mac)
    let late = try send(&other, .approvePermanently)
    XCTAssertNil(mac.take(late, current: view(), now: start.addingTimeInterval(10)))
    XCTAssertNil(mac.take(late, current: view(), now: start))
  }

  func testRemainingTimeReadsOnlyTheOpenQuestionAndNeverExtendsIt() throws {
    let mac = try gate()
    var phone = try offered(mac)
    let key = try XCTUnwrap(phone.secondQuestion(now: 4))
    let other = CacheSecondKey(decision: UUID(), offer: id, look: look, generation: 2, index: 1)
    let before = phone
    XCTAssertEqual(phone.secondTimeRemaining(for: key, now: 4), 10)
    XCTAssertEqual(phone.secondTimeRemaining(for: key, now: 5.25), 8.75)
    XCTAssertNil(phone.secondTimeRemaining(for: other, now: 5.25))
    let invalidTimes: [TimeInterval] = [-1, .nan, -.infinity, .infinity]
    for invalid in invalidTimes {
      XCTAssertNil(phone.secondTimeRemaining(for: key, now: invalid))
    }
    XCTAssertEqual(phone, before, "Reading the countdown must not queue an answer or alter the deadline.")

    // The first poll gave this iPhone until 14. A later estimate may bring that closer, never push it back.
    try receive(&phone, view(.init(key: key, secondsLeft: 90)), 9)
    XCTAssertEqual(phone.secondTimeRemaining(for: key, now: 9), 5)
    try receive(&phone, view(.init(key: key, secondsLeft: 1.5)), 10)
    XCTAssertEqual(phone.secondTimeRemaining(for: key, now: 11.25), 0.25)
    XCTAssertNil(phone.secondTimeRemaining(for: key, now: 11.5))
    XCTAssertFalse(phone.chooseSecond(key, choice: .approvePermanently, now: 11.5))
    try receive(&phone, view(.init(key: key, secondsLeft: 90)), 12)
    XCTAssertNil(phone.secondTimeRemaining(for: key, now: 12))
    XCTAssertNil(phone.takeReturnRequest(now: 12)?.second)
  }

  func testRemainingTimeEndsWithTheQuestion() throws {
    let phone = try offered(gate())
    let key = try XCTUnwrap(phone.secondQuestion(now: 5))
    for mode in 0...5 {
      var next = phone
      switch mode {
      case 0: next.dismissSecond()
      case 1: XCTAssertTrue(next.chooseSecond(key, choice: .decline, now: 5))
      case 2: XCTAssertTrue(next.putBack(1))
      case 3: try receive(&next, nil, 6, shared: false)
      case 4: next = CacheDecision(restoring: next.saved)
      default: try receive(&next, view(look: UUID()), 6)
      }
      XCTAssertNil(next.secondTimeRemaining(for: key, now: 6), "mode \(mode)")
    }
  }

  func testSharingGapLookChangeOrInterruptedQueueDropsChoice() throws {
    for i in 0..<10 {
      let mac = try gate()
      var phone = try offered(mac)
      let key = try XCTUnwrap(phone.secondQuestion(now: 5))
      XCTAssertTrue(phone.chooseSecond(key, choice: .approvePermanently, now: 5))
      let old = view(mac.question(current: view(), now: start))
      switch i {
      case 0: try receive(&phone, old, 6, shared: false)
      case 1: try receive(&phone, old, 6, shared: nil)
      case 2: try receive(&phone, view(look: UUID()), 6)
      case 3: try receive(&phone, view(generation: 3), 6)
      case 4: try receive(&phone, nil, 6)
      case 5: phone.dismissSecond()
      case 6: phone = CacheDecision(restoring: phone.saved)
      case 7: try receive(&phone, view(busy: true, folders: []), 6)
      case 8: try receive(&phone, view(old.question, folders: [rows[0], .init(name: "W", state: .moved)]), 6)
      default: try receive(&phone, view(generation: 1), 6)
      }
      try receive(&phone, old, 7)
      XCTAssertNil(phone.takeReturnRequest(now: 7)?.second, "case \(i)")
    }
  }

  func testOnlyRetainedCurrentMovedRow() throws {
    let held = view(folders: [rows[0], .init(name: "V", state: .held)])
    for bad in [view(busy: true), held, view(folders: []), view(generation: -1)] {
      XCTAssertNil(CacheSecondGate(decision: decision, request: req, view: bad, index: 1,
                                   now: start, expires: start.addingTimeInterval(1)))
    }
    XCTAssertNil(CacheSecondGate(decision: id, request: req, view: view(), index: 1,
                                 now: start, expires: start.addingTimeInterval(1)))
    for bad in [view(look: UUID()), view(generation: 3), view(busy: true), held, nil] {
      let mac = try gate()
      var phone = try offered(mac)
      let sent = try send(&phone, .approvePermanently)
      XCTAssertNil(mac.take(sent, current: bad, now: start))
      XCTAssertNil(mac.take(sent, current: view(), now: start))
    }
  }

  func testDifferentIDRowOrReceiptAndLateAnswerAfterStatus() throws {
    let mac = try gate()
    var phone = try offered(mac)
    let sent = try send(&phone, .approvePermanently)
    let data = try JSONEncoder().encode(sent)
    for (field, value) in ["decision": UUID().uuidString, "index": 0, "offer": UUID().uuidString,
                           "look": UUID().uuidString, "generation": 1] as [String: Any] {
      var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      var reply = try XCTUnwrap(raw["second"] as? [String: Any])
      var key = try XCTUnwrap(reply["key"] as? [String: Any])
      key[field] = value
      reply["key"] = key
      raw["second"] = reply
      let bad = try JSONDecoder().decode(CacheReturnRequest.self, from: JSONSerialization.data(withJSONObject: raw))
      XCTAssertNil(mac.take(bad, current: view(), now: start))
    }
    let query = try XCTUnwrap(phone.returnRequest)
    XCTAssertNil(mac.take(query, current: view(), now: start))
    XCTAssertNil(mac.take(sent, current: view(), now: start))
    let fresh = try XCTUnwrap(CacheSecondGate(decision: UUID(), request: req, view: view(), index: 1,
                                              now: start, expires: start.addingTimeInterval(10)))
    XCTAssertNil(fresh.take(sent, current: view(), now: start))
  }

  func testOutcomeMatchesAndNeverFallsBackToMoveSize() throws {
    let changes: [Int64?] = [nil, -3, 0, 9]
    for bytes in changes {
      let mac = try gate()
      var phone = try offered(mac)
      let key = try XCTUnwrap(send(&phone, .approvePermanently).second?.key)
      let other = CacheSecondKey(decision: UUID(), offer: id, look: look, generation: 2, index: 1)
      let done = CacheSecondResult(key: key, state: .completed, verifiedDeltaBytes: bytes)
      let stale = CacheSecondResult(key: other, state: .completed, verifiedDeltaBytes: 800)
      try receive(&phone, view(result: stale, generation: 3), 8)
      try receive(&phone, view(result: done), 9)
      XCTAssertEqual(phone.secondResult?.state, .unknown)
      XCTAssertNil(phone.secondResult?.deltaBytes)
      try receive(&phone, view(result: done, generation: 3, busy: true), 10)
      XCTAssertEqual(phone.secondResult?.state, .unknown)
      try receive(&phone, view(result: done, generation: 3,
                               folders: [rows[0], .init(name: "V", state: .unknown)]), 11)
      XCTAssertEqual(phone.secondResult?.state, .completed)
      XCTAssertEqual(phone.secondResult?.deltaBytes, bytes)
      try receive(&phone, view(result: .init(key: key, state: .unknown), generation: 3), 12)
      XCTAssertEqual(phone.secondResult, done)
      XCTAssertFalse(phone.canPutBack(1))
    }
    let key = CacheSecondKey(decision: decision, offer: id, look: look, generation: 2, index: 1)
    for state in [CacheSecondResult.State.expired, .unknown, .blocked, .cancelled] {
      XCTAssertNil(CacheSecondResult(key: key, state: state, verifiedDeltaBytes: 42).deltaBytes)
    }
  }

  func testOldReaderSeesOnlyLookupAndNoInternalMetadata() throws {
    struct OldRequest: Decodable {
      let offer: UUID
      let choice: CacheReturnRequest.Choice?
    }
    let mac = try gate()
    var phone = try offered(mac)
    let data = try JSONEncoder().encode(send(&phone, .approvePermanently))
    let old = try JSONDecoder().decode(OldRequest.self, from: data)
    XCTAssertNil(old.choice)
    XCTAssertEqual(old.offer, id)
    let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(Set(raw.keys), ["offer", "revision", "target", "second"])
    let reply = try XCTUnwrap(raw["second"] as? [String: Any])
    XCTAssertEqual(Set(reply.keys), ["key", "choice"])
    let key = try XCTUnwrap(reply["key"] as? [String: Any])
    XCTAssertEqual(Set(key.keys), ["offer", "index", "generation", "decision", "look"])
    let oldView = try wire(view())
    try receive(&phone, oldView, 8)
    XCTAssertNil(phone.secondQuestion(now: 8))
    XCTAssertEqual(phone.returnRequest?.second?.choice, .status)
  }

  func testAnswerAcrossFreshPollAndExplicitInterruption() throws {
    let mac = try gate()
    var phone = try offered(mac)
    let key = try XCTUnwrap(phone.secondQuestion(now: 5))
    XCTAssertTrue(phone.chooseSecond(key, choice: .approvePermanently, now: 5))
    let next = view(mac.question(current: view(), now: start.addingTimeInterval(2)))
    try receive(&phone, next, 6)
    let sent = try XCTUnwrap(phone.takeReturnRequest(now: 6))
    XCTAssertEqual(sent.second?.choice, .approvePermanently)
    mac.invalidate()
    XCTAssertNil(mac.take(sent, current: next, now: start.addingTimeInterval(3)))
    try receive(&phone, nil, 7, shared: false)
    XCTAssertNil(phone.returnRequest?.second)
    try receive(&phone, next, 8)
    XCTAssertEqual(phone.takeReturnRequest(now: 8)?.second?.choice, .status)
    XCTAssertNil(phone.secondQuestion(now: 8))
    XCTAssertFalse(phone.putBack(1))
  }

  func testOldOrAmbiguousResultsCannotConfirm() throws {
    let mac = try gate()
    var phone = try offered(mac)
    let key = try XCTUnwrap(send(&phone, .approvePermanently).second?.key)
    let result = CacheSecondResult(key: key, state: .completed, verifiedDeltaBytes: 99)
    for bad in [view(result: result, generation: 3, folders: []),
                view(result: result, generation: 3),
                view(result: result, generation: 3, folders: [rows[0], .init(name: "V", state: .putBack)])] {
      try receive(&phone, bad, 8)
      XCTAssertEqual(phone.secondResult?.state, .unknown)
      XCTAssertNil(phone.secondResult?.deltaBytes)
    }
  }

  func testMalformedReplyOrWrongSelectionIsNotAnAnswer() throws {
    for field in ["revision", "target", "choice"] {
      let mac = try gate()
      var phone = try offered(mac)
      let req = try send(&phone, .approvePermanently)
      let data = try JSONEncoder().encode(PhoneStatus(action: nil, cacheReturn: req))
      var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      var changed = try XCTUnwrap(raw["cacheReturn"] as? [String: Any])
      if field == "choice" {
        var second = try XCTUnwrap(changed["second"] as? [String: Any])
        second["choice"] = true
        changed["second"] = second
      } else if field == "target" { changed[field] = "other" }
      else { changed[field] = 9 }
      raw["cacheReturn"] = changed
      let status = try JSONDecoder().decode(PhoneStatus.self, from: JSONSerialization.data(withJSONObject: raw))
      if field == "choice" { XCTAssertNil(status.cacheReturn) }
      else { XCTAssertNil(mac.take(try XCTUnwrap(status.cacheReturn), current: view(), now: start)) }
    }
  }

  func testProjectionRequiresExactOutcomeAndDoesNotPublishMacIdentifiers() throws {
    let key = CacheSecondKey(decision: decision, offer: id, look: look, generation: 2, index: 1)
    func result(_ decision: UUID, _ offer: UUID, _ index: Int) -> CacheSecondResult? {
      CacheSecondResult(matching: key, decision: decision, offer: offer, index: index,
                        state: .completed, verifiedDeltaBytes: nil)
    }
    XCTAssertNil(result(UUID(), id, 1))
    XCTAssertNil(result(decision, UUID(), 1))
    XCTAssertNil(result(decision, id, 0))
    let value = try XCTUnwrap(result(decision, id, 1))
    let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    XCTAssertEqual(Set(raw.keys), ["key", "state"])
    XCTAssertEqual(try wire(value).state, .completed)
    XCTAssertNil(try wire(value).deltaBytes)
    let prompt = try XCTUnwrap(gate().question(current: view(), now: start))
    let data = try JSONEncoder().encode(prompt)
    let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(Set(fields.keys), ["key", "secondsLeft"])
  }
}
