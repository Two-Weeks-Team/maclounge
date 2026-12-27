import Foundation
import XCTest
@testable import MacLoungeKit

final class CachePartialVisibilityTests: XCTestCase {
  private let a = CacheOffer(id: UUID(), target: "first", revision: 2, project: "A", kind: "build",
                             allocated: 1, lastChanged: nil, expires: Date(timeIntervalSince1970: 100), secondsLeft: 90)
  private let b = CacheOffer(id: UUID(), target: "other", revision: 3, project: "B", kind: "build",
                             allocated: 1, lastChanged: nil, expires: Date(timeIntervalSince1970: 100), secondsLeft: 90)

  // PhoneCacheDesk.outcome: incomplete with an occupied destination, or moveFailed after rollback.
  private var results: [CacheOutcome] {
    [
      .init(offer: a.id, state: .partial,
            reason: "Some folders moved, and not all of them could go back. Each one says where it is.",
            folders: [.init(name: ".build/debug/U.build", state: .held, why: "Something else is in its place now."),
                      .init(name: ".build/debug/V.build", state: .notMoved)]),
      .init(offer: a.id, state: .notMoved,
            reason: "Moving failed part way, so your Mac put back the 1 folder that had moved. None of them is in the Trash.",
            folders: [.init(name: ".build/debug/U.build", state: .putBack)])
    ]
  }

  private func wire<T: Codable>(_ value: T) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
  }

  private func answered(_ card: CacheOffer) throws -> CacheDecision {
    var phone = CacheDecision()
    phone.receive(offer: card, outcome: nil, now: 0, shared: true)
    _ = try XCTUnwrap(phone.choose(card, approve: true, now: 1))
    return phone
  }

  private func received(_ result: CacheOutcome) throws -> CacheDecision {
    var phone = try answered(a)
    phone.receive(offer: nil, outcome: .init(offer: a.id, state: .working), now: 2, shared: true)
    phone.receive(offer: nil, outcome: try wire(result), now: 3, shared: true)
    XCTAssertNil(phone.answer)
    XCTAssertEqual(phone.outcome, result)
    return phone
  }

  private func checkSummary(_ phone: CacheDecision, _ original: CacheOutcome,
                            file: StaticString = #filePath, line: UInt = #line) throws {
    let summary = try XCTUnwrap(phone.outcome, file: file, line: line)
    XCTAssertEqual(summary.offer, original.offer, file: file, line: line)
    XCTAssertEqual(summary.state, original.state, file: file, line: line)
    // The room tells what the saved rows show, though their names are hidden.
    XCTAssertEqual(phone.catLine, original.catLine, file: file, line: line)
    XCTAssertEqual(phone.saved.outcome, original, file: file, line: line)
    XCTAssertNil(summary.folders, file: file, line: line)
    let lines = summary.lines(bytes: String.init).joined(separator: " ")
    XCTAssertFalse(lines.contains(".build") || lines.contains("Each one"), file: file, line: line)
    XCTAssertTrue(lines.contains(original.state == .partial ? "1 still in the Trash" : "1 put back"), file: file, line: line)
    XCTAssertTrue(lines.contains("Nothing more happens for this answer."), file: file, line: line)
    XCTAssertFalse(lines.contains("on your Mac"), "The iPhone itself tells what is known.", file: file, line: line)
    XCTAssertNil(phone.returned, file: file, line: line)
    XCTAssertNil(phone.returnRequest, file: file, line: line)
    XCTAssertFalse(phone.canPutBack(0), file: file, line: line)
    XCTAssertNil(phone.secondQuestion(now: 6), file: file, line: line)
  }

  func testCurrentResultSurvivesRepeatedPollWithoutBecomingAChoice() throws {
    for result in results {
      var phone = try received(result)
      phone.receive(offer: nil, outcome: try wire(result), now: 4, shared: true)
      XCTAssertEqual(phone.outcome, result)
      XCTAssertFalse(phone.putBack(0))
      XCTAssertNil(phone.takeReturnRequest(now: 5))
    }
  }

  func testStopAndRestartSharingDoesNotReviveOriginalRows() throws {
    for result in results {
      var phone = try received(result)
      phone.receive(offer: nil, outcome: result, now: 4, shared: false)
      print("stop", result.state, "visible rows", phone.outcome?.folders?.count ?? 0,
            "stored rows", phone.saved.outcome?.folders?.count ?? 0)
      try checkSummary(phone, result)
      phone.receive(offer: nil, outcome: result, now: 5, shared: true)
      try checkSummary(phone, result)
    }
  }

  func testReopenKeepsOriginalButDuplicateIsNotAProjectCheck() throws {
    for result in results {
      let saved = try wire(received(result).saved)
      var phone = CacheDecision(restoring: saved)
      try checkSummary(phone, result)
      phone.receive(offer: nil, outcome: result, now: 5, shared: true)
      try checkSummary(phone, result)
      XCTAssertEqual(phone.saved, saved)
      phone.forgetOutcome()
      phone.receive(offer: nil, outcome: result, now: 6, shared: true)
      XCTAssertNil(phone.outcome)
    }
  }

  func testMissingResultOrChangedProjectHidesRowsWithoutLosingRecovery() throws {
    for result in results {
      for (card, reply, sharing) in [(nil, nil, true), (b, result, true), (nil, result, nil)] as [(CacheOffer?, CacheOutcome?, Bool?)] {
        var phone = try received(result)
        phone.receive(offer: card, outcome: reply, now: 4, shared: sharing)
        try checkSummary(phone, result)
        phone.receive(offer: nil, outcome: result, now: 5, shared: true)
        try checkSummary(phone, result)
      }
    }
  }

  func testLateOtherResultCannotChangeTheCurrentAnswerOrShowOldFolders() throws {
    var phone = try received(results[0])
    phone.receive(offer: b, outcome: nil, now: 4, shared: true)
    let answer = try XCTUnwrap(phone.choose(b, approve: true, now: 5))
    phone.receive(offer: nil, outcome: results[0], now: 6, shared: true)
    XCTAssertEqual(phone.answer, answer)
    XCTAssertNil(phone.outcome)
    let current = CacheOutcome(offer: b.id, state: .partial,
                               reason: "Moving stopped part way. Each folder says where it is.",
                               folders: [.init(name: "B-only", state: .unknown)])
    phone.receive(offer: nil, outcome: current, now: 7, shared: true)
    XCTAssertEqual(phone.outcome, current)
    phone.receive(offer: nil, outcome: results[0], now: 8, shared: true)
    XCTAssertEqual(phone.saved.outcome, current)
    XCTAssertNil(phone.outcome?.folders)
  }

  func testOldChoiceAndReturnViewCannotAttachToRecovery() throws {
    for result in results {
      let look = UUID()
      let previous = CacheDecision.Returning(offer: a.id, target: a.target, revision: a.revision,
                                              choice: .init(look: look, generation: 0, indices: [0]))
      let old = CacheReturnView(offer: a.id, look: look, generation: 0, inFlight: false,
                                folders: [.init(name: "wrong", state: .moved)])
      var phone = CacheDecision(restoring: try wire(CacheDecision.Saved(outcome: result, returning: previous)))
      XCTAssertNil(phone.takeReturnRequest(now: 4))
      phone.receive(offer: nil, outcome: result, now: 5, shared: true, returned: old)
      try checkSummary(phone, result)
      XCTAssertFalse(phone.putBack(0))
      XCTAssertNil(phone.takeReturnRequest(now: 6))
    }
  }

  func testRegistrationReplacementStartsEmptyAndLateReplyCannotRecoverNames() throws {
    // PhoneLink.loadCache passes empty Saved when the registration tag differs.
    let prior = try wire(received(results[0]).saved)
    var other = CacheDecision(restoring: .init())
    other.receive(offer: b, outcome: prior.outcome, now: 5, shared: true)
    XCTAssertNil(other.outcome)
    XCTAssertNil(other.returnRequest)
    XCTAssertEqual(other.offer, b)
    let original = CacheDecision(restoring: prior)
    try checkSummary(original, results[0])
  }

  func testChangedBindingOrMissingSharingCannotAuthorizeTheFirstRows() throws {
    for result in results {
      for mode in 0..<3 {
        var phone = try answered(a)
        let changed = CacheOffer(id: a.id, target: mode == 0 ? "different" : a.target,
                                 revision: mode == 1 ? a.revision + 1 : a.revision,
                                 project: a.project, kind: a.kind, allocated: 1, lastChanged: nil,
                                 expires: a.expires, secondsLeft: 70)
        phone.receive(offer: changed, outcome: result, now: 3, shared: mode == 2 ? nil : true)
        try checkSummary(phone, result)
      }
    }
  }

  func testLateRecoveryAfterAnUnknownResultHasNoLiveAnswer() throws {
    for result in results {
      var phone = try answered(a)
      phone.receive(offer: nil, outcome: .init(offer: a.id, state: .unknown), now: 2, shared: true)
      XCTAssertNil(phone.answer)
      phone.receive(offer: nil, outcome: nil, now: 3, shared: true)
      phone.receive(offer: nil, outcome: result, now: 4, shared: true)
      try checkSummary(phone, result)
    }
  }

  func testSavedPendingAnswerAndLateConflictingRowsAreNotFreshEvidence() throws {
    for result in results {
      var restored = CacheDecision(restoring: try wire(answered(a).saved))
      restored.receive(offer: nil, outcome: result, now: 3, shared: true)
      try checkSummary(restored, result)
      var phone = try received(result)
      let conflict = CacheOutcome(offer: a.id, state: result.state, reason: "Old project",
                                  folders: [.init(name: "different", state: .moved)])
      phone.receive(offer: nil, outcome: conflict, now: 4, shared: true)
      try checkSummary(phone, result)
    }
  }

  func testStoppedPendingAnswerCannotAttachALateLookToPartialRows() throws {
    for result in results {
      var phone = try answered(a)
      phone.receive(offer: nil, outcome: nil, now: 2, shared: false)
      XCTAssertNil(phone.answer)
      XCTAssertEqual(phone.outcome?.state, .unknown)
      XCTAssertEqual(phone.returnRequest?.offer, a.id)
      XCTAssertNil(phone.returnRequest?.choice)
      let late = CacheReturnView(offer: a.id, look: UUID(), generation: 0, inFlight: false,
                                 folders: [.init(name: "obsolete", state: .moved)])
      phone.receive(offer: nil, outcome: result, now: 3, shared: true, returned: late)
      try checkSummary(phone, result)
      XCTAssertFalse(phone.putBack(0))
      XCTAssertNil(phone.takeReturnRequest(now: 4))
    }
  }

  func testFreshLookupAfterSuccessStillOffersPutBackOrASeparateDecision() throws {
    var phone = try answered(a)
    let moved = CacheOutcome(offer: a.id, state: .moved, folders: [.init(name: "A-only", state: .moved)])
    phone.receive(offer: nil, outcome: moved, now: 2, shared: true)
    var resumed = CacheDecision(restoring: try wire(phone.saved))
    XCTAssertNil(resumed.outcome)
    XCTAssertEqual(resumed.returnRequest?.offer, a.id)
    let key = CacheSecondKey(decision: UUID(), offer: a.id, look: UUID(), generation: 0, index: 0)
    let view = CacheReturnView(offer: a.id, look: key.look, generation: 0, inFlight: false,
                               folders: moved.folders, question: .init(key: key, secondsLeft: 30))
    resumed.receive(offer: nil, outcome: nil, now: 3, shared: true, returned: view)
    XCTAssertEqual(resumed.outcome, moved)
    XCTAssertEqual(resumed.secondQuestion(now: 4), key)
    var other = resumed
    XCTAssertTrue(resumed.putBack(0))
    XCTAssertNil(resumed.secondQuestion(now: 5))
    XCTAssertEqual(resumed.returnRequest?.choice?.indices, [0])
    XCTAssertTrue(other.chooseSecond(key, choice: .decline, now: 4))
    XCTAssertFalse(other.canPutBack(0))
    XCTAssertEqual(other.takeReturnRequest(now: 5)?.second?.choice, .decline)
    XCTAssertEqual(other.takeReturnRequest(now: 6)?.second?.choice, .status)
  }
}
