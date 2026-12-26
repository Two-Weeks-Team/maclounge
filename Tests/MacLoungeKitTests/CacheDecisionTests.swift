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
                    "The space comes back when the Trash is emptied."])
    XCTAssertEqual(CacheOutcome(offer: id, state: .moved, planned: 1, moved: 1, freeBefore: 1).lines(bytes: bytes),
                   ["Moved to the Trash: 1 of 1 folder.", "The space comes back when the Trash is emptied."])
    XCTAssertEqual(CacheOutcome(offer: id, state: .partial, reason: "R").lines(bytes: bytes), ["R"])
  }
}
