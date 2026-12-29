import Foundation
import XCTest
@testable import MacLoungeKit

final class CacheDecisionTests: XCTestCase {
  private func offer(_ seconds: Double = 600) -> CacheOffer {
    CacheOffer(id: UUID(), target: "t", revision: 7, project: "Atlas", kind: "Cargo · incremental build data",
               allocated: 1, lastChanged: nil, expires: Date(timeIntervalSince1970: 0), secondsLeft: seconds)
  }

  /// An answer is given once, only for the offer shown now and before its time runs out from when it arrived here.
  func testAnAnswerOnlyForTheOfferShownAndInTime() {
    var decision = CacheDecision()
    let shown = offer(10)
    XCTAssertNil(decision.choose(shown, approve: true, now: 0), "Not before it arrived.")
    decision.receive(offer: shown, outcome: nil, now: 100)
    decision.receive(offer: shown, outcome: nil, now: 105)
    XCTAssertTrue(decision.canAnswer(shown, now: 109.9))
    XCTAssertFalse(decision.canAnswer(shown, now: 110), "Counted from the first arrival, not the latest poll.")
    XCTAssertNil(decision.choose(offer(), approve: true, now: 101), "Not for an offer that is not shown.")
    let answer = decision.choose(shown, approve: true, now: 101)
    XCTAssertEqual(answer, CacheAnswer(offer: shown.id, target: "t", revision: 7, approve: true))
    XCTAssertNil(decision.choose(shown, approve: false, now: 102), "Once.")
    XCTAssertEqual(decision.answer, answer)

    var gone = CacheDecision()
    gone.receive(offer: shown, outcome: nil, now: 0)
    gone.receive(offer: nil, outcome: nil, now: 1)
    XCTAssertNil(gone.choose(shown, approve: true, now: 1), "Not after the Mac took it back.")
  }

  /// The Mac counts the time left again with every poll. The offer as opened stays answerable until the end the
  /// first card gave, never later, and time is not counted twice.
  func testTheSameOfferWithATimeLeftThatShrinksStaysAnswerable() {
    var decision = CacheDecision()
    let id = UUID()
    func card(_ left: Double) -> CacheOffer {
      CacheOffer(id: id, target: "t", revision: 7, project: "Atlas", kind: "Cargo · incremental build data",
                 allocated: 1, lastChanged: nil, expires: Date(timeIntervalSince1970: 0), secondsLeft: left)
    }
    let opened = card(600)
    decision.receive(offer: opened, outcome: nil, now: 1000)
    decision.receive(offer: card(299), outcome: nil, now: 1301)
    XCTAssertTrue(decision.canAnswer(opened, now: 1301), "The board opened on the first card keeps its buttons.")
    XCTAssertTrue(decision.canAnswer(card(299), now: 1599))
    XCTAssertFalse(decision.canAnswer(opened, now: 1600))
    // A later card that says less time is left moves the end earlier, never later.
    decision.receive(offer: card(100), outcome: nil, now: 1400)
    XCTAssertFalse(decision.canAnswer(opened, now: 1500))
    XCTAssertTrue(decision.canAnswer(opened, now: 1499))
    let other = CacheOffer(id: id, target: "changed", revision: 7, project: "Atlas", kind: "x", allocated: 1,
                           lastChanged: nil, expires: Date(timeIntervalSince1970: 0), secondsLeft: 600)
    XCTAssertFalse(decision.canAnswer(other, now: 1401), "Not what was shown.")
    XCTAssertEqual(decision.choose(opened, approve: true, now: 1401)?.target, "t")
  }

  /// The answer goes until the Mac's final outcome names it; a working outcome or another offer's outcome does not
  /// end it, and a relaunch keeps both.
  func testTheAnswerGoesUntilItsFinalOutcome() {
    var decision = CacheDecision()
    let shown = offer()
    decision.receive(offer: shown, outcome: nil, now: 0)
    let answer = decision.choose(shown, approve: true, now: 1)
    decision.receive(offer: nil, outcome: CacheOutcome(offer: UUID(), state: .moved), now: 2)
    XCTAssertEqual(decision.answer, answer)
    XCTAssertNil(decision.outcome)
    decision.receive(offer: nil, outcome: CacheOutcome(offer: shown.id, state: .working), now: 3)
    XCTAssertEqual(decision.answer, answer)
    var relaunched = CacheDecision(restoring: decision.saved)
    XCTAssertEqual(relaunched.answer, answer)
    relaunched.receive(offer: nil, outcome: CacheOutcome(offer: shown.id, state: .partial), now: 0)
    XCTAssertNil(relaunched.answer)
    XCTAssertEqual(relaunched.outcome?.state, .partial)
    relaunched.receive(offer: nil, outcome: CacheOutcome(offer: UUID(), state: .moved), now: 1)
    XCTAssertEqual(relaunched.outcome?.state, .partial, "Another answer's outcome is not shown.")
    // Once read it is not told again, though the Mac keeps sending it.
    relaunched.forgetOutcome()
    relaunched.receive(offer: nil, outcome: CacheOutcome(offer: shown.id, state: .partial), now: 2)
    XCTAssertNil(relaunched.outcome)
    XCTAssertNil(CacheDecision(restoring: relaunched.saved).outcome)
    // One still under way is not forgotten.
    var working = CacheDecision()
    working.receive(offer: shown, outcome: nil, now: 0)
    working.choose(shown, approve: true, now: 0)
    working.receive(offer: nil, outcome: CacheOutcome(offer: shown.id, state: .working), now: 1)
    working.forgetOutcome()
    XCTAssertEqual(working.outcome?.state, .working)
  }

  /// A Mac that predates the offer, or sends one this app can't read, leaves the rest of the poll as it was.
  func testOlderOrUnreadableFieldsLeaveThePollWhole() throws {
    let poll = MacPoll(metrics: Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                       receipt: nil, phoneSharing: .receive, cacheOffer: offer())
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(poll)) as? [String: Any])
    XCTAssertNotNil(try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(poll)).cacheOffer)
    json["cacheOffer"] = ["id": "not an offer"]
    json["cacheOutcome"] = 3
    let decoded = try JSONDecoder().decode(MacPoll.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertNil(decoded.cacheOffer)
    XCTAssertNil(decoded.cacheOutcome)
    XCTAssertEqual(decoded.phoneSharing, PhoneSharing.receive)
    json.removeValue(forKey: "cacheOffer")
    json.removeValue(forKey: "cacheOutcome")
    XCTAssertNil(try JSONDecoder().decode(MacPoll.self, from: JSONSerialization.data(withJSONObject: json)).cacheOffer)
    let status = PhoneStatus(action: nil, cacheAnswer: CacheAnswer(offer: UUID(), target: "t", revision: 1, approve: false))
    XCTAssertEqual(try JSONDecoder().decode(PhoneStatus.self, from: JSONEncoder().encode(status)).cacheAnswer, status.cacheAnswer)
  }

  /// Freed space is said only for a full move, and only with both measurements.
  func testTheResultSaysOnlyWhatWasMeasured() {
    let bytes: (Int64) -> String = { "\($0) B" }
    let id = UUID()
    XCTAssertEqual(CacheOutcome(offer: id, state: .moved, planned: 2, moved: 2, freeBefore: 1, freeAfter: 3).lines(bytes: bytes),
                   ["Moved to the Trash: 2 of 2 folders.", "Free space before: 1 B. After: 3 B.",
                    "Moving files to the Trash alone doesn’t free space."])
    XCTAssertEqual(CacheOutcome(offer: id, state: .moved, planned: 1, moved: 1, freeBefore: 1).lines(bytes: bytes),
                   ["Moved to the Trash: 1 of 1 folder.", "Moving files to the Trash alone doesn’t free space."])
    XCTAssertEqual(CacheOutcome(offer: id, state: .partial, reason: "R").lines(bytes: bytes), ["R"])
  }

  private func movedAnswer(_ decision: inout CacheDecision, folders: Int = 2) throws -> (CacheOffer, CacheOutcome) {
    let shown = offer()
    decision.receive(offer: shown, outcome: nil, now: 0)
    _ = try XCTUnwrap(decision.choose(shown, approve: true, now: 1))
    let moved = CacheOutcome(offer: shown.id, state: .moved,
                             folders: (0..<folders).map { .init(name: "f\($0)", state: .moved) })
    decision.receive(offer: nil, outcome: moved, now: 2, shared: true)
    return (shown, moved)
  }

  private func look(_ offer: CacheOffer, _ look: UUID, _ generation: Int, inFlight: Bool = false,
                    _ states: [CacheOutcome.Folder.State]?) -> CacheReturnView {
    CacheReturnView(offer: offer.id, look: look, generation: generation, inFlight: inFlight,
                    folders: states.map { $0.enumerated().map { .init(name: "f\($0.offset)", state: $0.element) } },
                    reason: states == nil ? "Your Mac can’t show these folders now. Nothing is put back." : nil)
  }

  /// Sharing stopped before the Mac's final outcome: the answer is no longer sent, also after sharing comes back or a
  /// relaunch, and nothing is guessed: the result stays not known until the Mac's own record is looked up.
  func testSharingStoppedEndsTheAnswerAndGuessesNothing() throws {
    var decision = CacheDecision()
    let shown = offer()
    decision.receive(offer: shown, outcome: nil, now: 0)
    let answer = try XCTUnwrap(decision.choose(shown, approve: true, now: 1))
    decision.receive(offer: nil, outcome: CacheOutcome(offer: shown.id, state: .working), now: 2, shared: true)
    XCTAssertEqual(decision.answer, answer)
    decision.receive(offer: nil, outcome: nil, now: 3, shared: false)
    XCTAssertNil(decision.answer, "Not sent while sharing is off.")
    XCTAssertEqual(decision.outcome?.state, .unknown)
    let earlier = ["No final result came back. This iPhone won’t resend that answer."]
    XCTAssertEqual(decision.outcome?.lines(bytes: String.init), earlier)
    let legacy = CacheOutcome(offer: shown.id, state: .unknown,
                              reason: "Sharing stopped before your Mac said what happened. Nothing more is sent for this answer.")
    let reopened = CacheDecision(restoring: .init(outcome: legacy))
    XCTAssertEqual(reopened.outcome?.lines(bytes: String.init), earlier)
    XCTAssertEqual(reopened.saved.outcome, legacy, "Reading an older notice must not rewrite the receipt.")
    let other = CacheOutcome(offer: shown.id, state: .unknown, reason: "The folder could not be located.")
    XCTAssertEqual(other.lines(bytes: String.init), ["The folder could not be located."])
    decision.receive(offer: nil, outcome: nil, now: 4, shared: true)
    XCTAssertNil(decision.answer, "Not sent again when sharing comes back.")
    XCTAssertNil(CacheDecision(restoring: decision.saved).answer, "Nor after a relaunch.")
    XCTAssertEqual(decision.returnRequest, CacheReturnRequest(offer: shown.id, target: "t", revision: 7),
                   "Only the Mac's own record is asked for.")
    let found = look(shown, UUID(), 0, [.moved])
    decision.receive(offer: nil, outcome: nil, now: 5, shared: true, returned: found)
    XCTAssertEqual(decision.returned, found, "The Mac's record shows where the folders are.")
    XCTAssertEqual(decision.outcome?.state, .unknown, "The result itself stays not known.")
    XCTAssertTrue(decision.canPutBack(0))
    var keep = CacheDecision()
    keep.receive(offer: shown, outcome: nil, now: 0)
    _ = try XCTUnwrap(keep.choose(shown, approve: false, now: 1))
    keep.receive(offer: nil, outcome: nil, now: 2, shared: false)
    XCTAssertNil(keep.answer)
    XCTAssertNil(keep.returnRequest, "A keep moved nothing to look up.")
    var older = CacheDecision()
    older.receive(offer: shown, outcome: nil, now: 0)
    let going = older.choose(shown, approve: true, now: 1)
    older.receive(offer: nil, outcome: nil, now: 2)
    XCTAssertEqual(older.answer, going, "A Mac that does not say whether it shares leaves the answer going.")
  }

  /// After a move one folder is chosen on the Mac's latest look, sent until a newer look shows it handled, kept over
  /// a relaunch, and an older or unfinished look never replaces a newer one.
  func testOneMovedFolderIsPutBackOnTheLookItWasChosenOn() throws {
    var decision = CacheDecision()
    let (shown, moved) = try movedAnswer(&decision)
    XCTAssertNil(decision.answer)
    XCTAssertEqual(decision.returnRequest, CacheReturnRequest(offer: shown.id, target: "t", revision: 7))
    XCTAssertFalse(decision.canPutBack(0), "Not before the Mac looked.")
    let mac = UUID()
    let first = look(shown, mac, 0, [.moved, .moved])
    decision.receive(offer: nil, outcome: moved, now: 3, shared: true, returned: first)
    XCTAssertTrue(decision.canPutBack(1))
    XCTAssertFalse(decision.putBack(2), "Not a folder the receipt does not have.")
    XCTAssertTrue(decision.putBack(1))
    XCTAssertFalse(decision.putBack(0), "One at a time.")
    let chosen = CacheReturnRequest.Choice(look: mac, generation: 0, indices: [1])
    XCTAssertEqual(decision.returnRequest?.choice, chosen)
    decision.receive(offer: nil, outcome: moved, now: 4, shared: true, returned: first)
    XCTAssertEqual(decision.returnRequest?.choice, chosen, "A lost reply sends the same choice again.")
    var relaunched = CacheDecision(restoring: decision.saved)
    XCTAssertEqual(relaunched.returnRequest?.choice, chosen)
    let after = look(shown, mac, 1, [.moved, .putBack])
    relaunched.receive(offer: nil, outcome: moved, now: 5, shared: true, returned: after)
    XCTAssertNil(relaunched.returnRequest?.choice)
    XCTAssertEqual(relaunched.returned, after)
    relaunched.receive(offer: nil, outcome: moved, now: 6, shared: true, returned: first)
    XCTAssertEqual(relaunched.returned, after, "An older look does not come back.")
    relaunched.receive(offer: nil, outcome: moved, now: 7, shared: true, returned: look(shown, mac, 1, inFlight: true, [.moved, .moved]))
    XCTAssertEqual(relaunched.returned, after, "An unfinished look of the same number does not replace a finished one.")
    relaunched.receive(offer: nil, outcome: moved, now: 8, shared: true,
                       returned: CacheReturnView(offer: UUID(), look: mac, generation: 9, inFlight: false, folders: []))
    XCTAssertEqual(relaunched.returned, after, "Another answer's look is not taken.")
    XCTAssertFalse(relaunched.canPutBack(1), "Already back.")
    XCTAssertTrue(relaunched.canPutBack(0))
  }

  /// A choice ends without being sent again when sharing stops, when the Mac can't show the folders, or when the Mac's
  /// look changed under it. A put back under way allows no other choice, and the lookup ends when the result is read.
  func testAChoiceIsNeverSentForALookThatIsGone() throws {
    var decision = CacheDecision()
    let (shown, moved) = try movedAnswer(&decision)
    let mac = UUID()
    decision.receive(offer: nil, outcome: moved, now: 3, shared: true, returned: look(shown, mac, 0, [.moved, .moved]))
    XCTAssertTrue(decision.putBack(0))
    decision.receive(offer: nil, outcome: moved, now: 4, shared: false)
    XCTAssertNil(decision.returnRequest?.choice, "Not sent while sharing is off.")
    XCTAssertFalse(decision.canPutBack(0), "Nothing is shown while sharing is off.")
    decision.receive(offer: nil, outcome: moved, now: 5, shared: true, returned: look(shown, mac, 0, [.moved, .moved]))
    XCTAssertNil(decision.returnRequest?.choice, "Not sent again when it comes back.")
    XCTAssertTrue(decision.putBack(0))
    decision.receive(offer: nil, outcome: moved, now: 6, shared: true, returned: look(shown, UUID(), 0, [.moved, .moved]))
    XCTAssertNil(decision.returnRequest?.choice, "The Mac restarted or the choice of folders changed.")
    XCTAssertTrue(decision.putBack(0))
    decision.receive(offer: nil, outcome: moved, now: 7, shared: true, returned: look(shown, mac, 0, nil))
    XCTAssertNil(decision.returnRequest?.choice, "The Mac can't show them.")
    XCTAssertFalse(decision.canPutBack(0))
    decision.receive(offer: nil, outcome: moved, now: 8, shared: true, returned: look(shown, mac, 1, inFlight: true, [.moved, .moved]))
    XCTAssertFalse(decision.canPutBack(0), "Not while a put back is under way.")
    let fresh = look(shown, mac, 1, [.moved, .moved])
    decision.receive(offer: nil, outcome: moved, now: 9, shared: true, returned: fresh)
    XCTAssertTrue(decision.putBack(0))
    decision.forgetOutcome()
    XCTAssertNotNil(decision.returnRequest?.choice, "A put back on its way is not dropped when the result is read.")
    decision.receive(offer: nil, outcome: nil, now: 10, shared: true, returned: look(shown, mac, 2, [.putBack, .moved]))
    XCTAssertNil(decision.returnRequest, "Read and handled: nothing more is asked.")
    var read = CacheDecision()
    _ = try movedAnswer(&read)
    read.forgetOutcome()
    XCTAssertNil(read.returnRequest)
  }
}
