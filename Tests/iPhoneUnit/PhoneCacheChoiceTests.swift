import Foundation
import MacLoungeKit
import XCTest

final class PhoneCacheChoiceTests: XCTestCase {
  private let id = UUID(), look = UUID(), decision = UUID()
  private let rows = [CacheOutcome.Folder(name: "U", state: .moved),
                      CacheOutcome.Folder(name: "Demo/Build/Generated/V", state: .moved)]
  private let time = Date(timeIntervalSince1970: 10000)

  private func roundTrip<T: Codable>(_ value: T) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
  }

  private func makeView(_ index: Int = 1, generation: Int = 0, seconds: Double = 10,
                        folders: [CacheOutcome.Folder]? = nil) throws -> CacheReturnView {
    let request = CacheReturnRequest(offer: id, target: "token", revision: 1)
    let view = CacheReturnView(offer: id, look: look, generation: generation, inFlight: false, folders: folders ?? rows)
    let gate = try XCTUnwrap(CacheSecondGate(decision: decision, request: request, view: view, index: index,
                                            now: time, expires: time.addingTimeInterval(seconds)))
    return CacheReturnView(offer: id, look: look, generation: generation, inFlight: false, folders: view.folders,
                           question: gate.question(current: view, now: time))
  }

  private func poll(_ view: CacheReturnView?, share: Bool? = true) throws -> MacPoll {
    try roundTrip(MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                          receipt: nil, phoneSharing: .receive, cacheShared: share, cacheReturn: view))
  }

  private func moved() -> CacheDecision {
    var cache = CacheDecision()
    let offer = CacheOffer(id: id, target: "token", revision: 1, project: "Demo", kind: "Test", allocated: 800,
                           lastChanged: nil, expires: time.addingTimeInterval(10), secondsLeft: 10)
    cache.receive(offer: offer, outcome: nil, now: 0)
    XCTAssertNotNil(cache.choose(offer, approve: true, now: 1))
    cache.receive(offer: nil, outcome: .init(offer: id, state: .moved, planned: 2, moved: 2, folders: rows),
                  now: 2, shared: true)
    return cache
  }

  private func open() throws -> PhoneCacheChoice {
    var phone = PhoneCacheChoice(registration: "P", restoring: moved().saved)
    phone.receive(try poll(makeView()), now: 3, continuous: true)
    return phone
  }

  private func select(_ phone: inout PhoneCacheChoice,
                      _ choice: CacheSecondReply.Choice = .approvePermanently) throws {
    let prompt = try XCTUnwrap(phone.question(now: 4))
    phone.select(prompt, choice: choice, now: 4)
    XCTAssertTrue(phone.waiting)
    XCTAssertNil(phone.question(now: 4))
  }

  private func reply(_ phone: inout PhoneCacheChoice, tag: String = "P", now: Double = 6,
                     persist: (CacheDecision.Saved) -> Bool = { _ in true }) throws -> PhoneStatus {
    let request = phone.outbound(registration: tag, now: { now }, persist: persist)
    return try roundTrip(PhoneStatus(action: nil, cacheAnswer: phone.cache.answer, cacheReturn: request))
  }

  func testPollAfterExplicitChoice() throws {
    var phone = try open()
    let prompt = try XCTUnwrap(phone.question(now: 4))
    XCTAssertEqual(prompt.subject, "Folder 2 of 2 · Demo/Build/Generated/V")
    XCTAssertTrue(prompt.warning.contains("won’t be able to put it back"))
    try select(&phone)
    phone.select(prompt, choice: .decline, now: 4)
    phone.receive(try poll(makeView()), now: 5, continuous: true)
    var saved: CacheDecision.Saved?
    let frame = try reply(&phone) { saved = $0; return true }
    XCTAssertEqual(saved?.returning?.secondResult?.state, .unknown)
    XCTAssertEqual(saved?.returning?.secondResult?.key, prompt.key)
    XCTAssertEqual(frame.cacheReturn?.second?.choice, .approvePermanently)
    XCTAssertEqual(frame.cacheReturn?.second?.key, prompt.key)
    XCTAssertNil(frame.cacheReturn?.choice)
    XCTAssertNil(frame.cacheAnswer)
    XCTAssertEqual(try reply(&phone).cacheReturn?.second?.choice, .status)
  }

  func testLostReplyAndRelaunchOnlyQueryOriginalDecision() throws {
    var phone = try open()
    try select(&phone)
    var checkpoint: CacheDecision.Saved?
    let sent = try reply(&phone) { checkpoint = $0; return true }
    let data = try JSONEncoder().encode(XCTUnwrap(checkpoint))
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("approvePermanently"))
    var reopened = PhoneCacheChoice(registration: "P", restoring: try JSONDecoder().decode(CacheDecision.Saved.self, from: data))
    for n in 7...9 {
      reopened.receive(try poll(makeView()), now: Double(n), continuous: true)
      XCTAssertNil(reopened.question(now: Double(n)))
      XCTAssertFalse(reopened.cache.canPutBack(1))
      let frame = try reply(&reopened, now: Double(n))
      XCTAssertEqual(frame.cacheReturn?.second?.choice, .status)
      XCTAssertEqual(frame.cacheReturn?.second?.key, sent.cacheReturn?.second?.key)
    }
  }

  func testFailedSaveNeverReleasesTheDecision() throws {
    for choice in [CacheSecondReply.Choice.approvePermanently, .decline] {
      var phone = try open()
      try select(&phone, choice)
      let frame = try reply(&phone) { _ in false }
      XCTAssertTrue(phone.notSent)
      XCTAssertEqual(frame.cacheReturn?.second?.choice, .status)
      XCTAssertTrue(try XCTUnwrap(phone.resultLine(for: 1)).contains("No decision was sent"))
      XCTAssertEqual(try reply(&phone).cacheReturn?.second?.choice, .status)
    }
  }

  func testDeadlineDuringCheckpointConsumesTapWithoutApproval() throws {
    var phone = try open()
    try select(&phone)
    var now = 5.0
    let request = phone.outbound(registration: "P", now: { now }) { _ in now = 13; return true }
    XCTAssertEqual(request?.second?.choice, .status)
    XCTAssertTrue(phone.notSent)
  }

  func testOldDeadlineNeverExtends() throws {
    var phone = try open()
    try select(&phone)
    phone.receive(try poll(makeView(seconds: 90)), now: 12, continuous: true)
    XCTAssertNil(try reply(&phone, now: 13).cacheReturn?.second)
  }

  func testCountdownChangesWithoutReplacingThePromptOrSendingALateTap() throws {
    var phone = try open()
    let prompt = try XCTUnwrap(phone.question(now: 4))
    XCTAssertEqual(phone.cache.secondTimeRemaining(for: prompt.key, now: 4), 9)
    phone.receive(try poll(makeView(seconds: 90)), now: 8, continuous: true)
    XCTAssertEqual(phone.question(now: 12.75), prompt)
    XCTAssertEqual(phone.cache.secondTimeRemaining(for: prompt.key, now: 12.75), 0.25)
    XCTAssertNil(phone.question(now: 13))
    XCTAssertNil(phone.cache.secondTimeRemaining(for: prompt.key, now: 13))
    for choice in [CacheSecondReply.Choice.decline, .approvePermanently] {
      phone.select(prompt, choice: choice, now: 13)
      XCTAssertFalse(phone.waiting)
      XCTAssertNil(try reply(&phone, now: 13).cacheReturn?.second)
    }
    phone.receive(try poll(makeView(seconds: 90)), now: 14, continuous: true)
    XCTAssertNil(phone.question(now: 14))
    XCTAssertNil(try reply(&phone, now: 14).cacheReturn?.second)
  }

  func testOriginalMoveClosePostponeAndPutBackAreNotApproval() throws {
    var phone = try open()
    XCTAssertNil(try reply(&phone).cacheReturn?.second)
    phone.interrupt()
    phone.receive(try poll(makeView()), now: 7, continuous: true)
    XCTAssertNil(phone.question(now: 7))
    XCTAssertNil(try reply(&phone, now: 8).cacheReturn?.second)
    XCTAssertTrue(phone.cache.putBack(1))
    let put = try reply(&phone, now: 9)
    XCTAssertEqual(put.cacheReturn?.choice?.indices, [1])
    XCTAssertNil(put.cacheReturn?.second)
    var closed = try open()
    try select(&closed)
    closed.interrupt()
    closed.cache.forgetOutcome()
    XCTAssertNil(try reply(&closed).cacheReturn)
  }

  func testDeclineOnlyOnce() throws {
    var phone = try open()
    try select(&phone, .decline)
    XCTAssertEqual(try reply(&phone).cacheReturn?.second?.choice, .decline)
    XCTAssertEqual(try reply(&phone).cacheReturn?.second?.choice, .status)
  }

  func testInterruptionRegistrationAndLatestPollInvalidateAnswer() throws {
    for n in 0...9 {
      var phone = try open()
      try select(&phone)
      switch n {
      case 0: phone.interrupt()
      case 1: phone.receive(try poll(nil), now: 5, continuous: true)
      case 2: phone.receive(try poll(makeView(), share: false), now: 5, continuous: true)
      case 3: phone.receive(try poll(makeView(), share: nil), now: 5, continuous: true)
      case 4: phone.receive(try poll(makeView(0)), now: 5, continuous: true)
      case 5: phone.receive(try poll(makeView(generation: 1)), now: 5, continuous: true)
      case 6: phone.receive(try poll(makeView()), now: 5, continuous: false)
      case 7:
        let other = [rows[0], CacheOutcome.Folder(name: "other", state: .moved)]
        phone.receive(try poll(makeView(folders: other)), now: 5, continuous: true)
      case 8: XCTAssertNil(try reply(&phone, tag: "Q").cacheReturn)
      default:
        let busy = CacheReturnView(offer: id, look: look, generation: 0, inFlight: true, folders: rows)
        phone.receive(try poll(busy), now: 5, continuous: true)
      }
      XCTAssertNil(try reply(&phone).cacheReturn?.second, "mode \(n)")
      XCTAssertFalse(phone.waiting)
    }
  }

  func testNoMatchingReceiptOrWrongNameHidesQuestion() throws {
    var unbound = PhoneCacheChoice(registration: "Q")
    unbound.receive(try poll(makeView()), now: 3, continuous: true)
    XCTAssertNil(unbound.question(now: 4))
    var phone = PhoneCacheChoice(registration: "P", restoring: moved().saved)
    let wrong = [rows[0], CacheOutcome.Folder(name: "different", state: .moved)]
    phone.receive(try poll(makeView(folders: wrong)), now: 3, continuous: true)
    XCTAssertNil(phone.question(now: 4))
  }

  private func returned(_ key: CacheSecondKey, state: CacheSecondResult.State, change: Int64?,
                        name: String? = nil) throws -> MacPoll {
    let result = try XCTUnwrap(CacheSecondResult(matching: key, decision: decision, offer: id, index: 1,
                                                 state: state, verifiedDeltaBytes: change))
    let last = CacheOutcome.Folder(name: name ?? rows[1].name, state: .unknown)
    return try poll(CacheReturnView(offer: id, look: UUID(), generation: 1, inFlight: false,
                                    folders: [rows[0], last], secondResult: result))
  }

  func testCompletionAndMeasuredDeltaAreIndependent() throws {
    for delta: Int64? in [nil, 0, 12, -3] {
      var phone = try open()
      try select(&phone)
      let key = try XCTUnwrap(reply(&phone).cacheReturn?.second?.key)
      phone.receive(try returned(key, state: .completed, change: delta), now: 7, continuous: true)
      let line = try XCTUnwrap(phone.resultLine(for: 1))
      XCTAssertTrue(line.contains("Permanently deleted"))
      XCTAssertTrue(line.contains(delta.map { "\($0) bytes" } ?? "not measured"))
      XCTAssertFalse(line.contains("800"))
      XCTAssertNil(phone.resultLine(for: 0))
      XCTAssertFalse(phone.cache.canPutBack(1))
      XCTAssertTrue(phone.cache.canPutBack(0))
    }
  }

  func testNoCompletedClaimForOtherStates() throws {
    for state in [CacheSecondResult.State.cancelled, .blocked, .expired, .unknown] {
      var phone = try open()
      try select(&phone)
      let key = try XCTUnwrap(reply(&phone).cacheReturn?.second?.key)
      phone.receive(try returned(key, state: state, change: 900), now: 7, continuous: true)
      let line = try XCTUnwrap(phone.resultLine(for: 1))
      XCTAssertFalse(line.contains("Permanently deleted"))
      XCTAssertFalse(line.contains("900"))
    }
  }

  func testWrongNameCannotShowCompletionOnAnotherFolder() throws {
    var phone = try open()
    try select(&phone)
    let key = try XCTUnwrap(reply(&phone).cacheReturn?.second?.key)
    phone.receive(try returned(key, state: .completed, change: 12, name: "other"), now: 7, continuous: true)
    XCTAssertEqual(phone.cache.secondResult?.state, .unknown)
    XCTAssertEqual(try reply(&phone, now: 8).cacheReturn?.second?.choice, .status)
  }

  func testSameIDsFromAnotherRegistrationCannotReuseOpenedPrompt() throws {
    let old = try open()
    let shown = try XCTUnwrap(old.question(now: 4))
    var replacement = PhoneCacheChoice(registration: "Q", restoring: moved().saved)
    replacement.receive(try poll(makeView()), now: 4, continuous: true)
    replacement.select(shown, choice: .approvePermanently, now: 5)
    XCTAssertFalse(replacement.waiting)
    XCTAssertNil(try reply(&replacement, tag: "Q").cacheReturn?.second)
  }

  func testSharingOffSuspendsLookupAndRecoveryNeverResends() throws {
    var phone = try open()
    try select(&phone)
    _ = try reply(&phone)
    phone.receive(try poll(nil, share: false), now: 7, continuous: true)
    XCTAssertNil(try reply(&phone, now: 7).cacheReturn)
    phone.receive(try poll(makeView()), now: 8, continuous: true)
    XCTAssertEqual(try reply(&phone, now: 8).cacheReturn?.second?.choice, .status)
  }

  func testOnlyLookupIsSavedWhenStorageRecovers() throws {
    var phone = try open()
    try select(&phone)
    _ = try reply(&phone) { _ in false }
    var saved: CacheDecision.Saved?
    let next = try reply(&phone, now: 7) { saved = $0; return true }
    XCTAssertEqual(next.cacheReturn?.second?.choice, .status)
    let recovered = try roundTrip(XCTUnwrap(saved))
    var resumed = PhoneCacheChoice(registration: "P", restoring: recovered)
    resumed.receive(try poll(makeView()), now: 8, continuous: true)
    XCTAssertEqual(try reply(&resumed, now: 8).cacheReturn?.second?.choice, .status)
  }
}
