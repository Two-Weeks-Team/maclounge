import Foundation
import XCTest
@testable import MacLoungeKit

/// The agents' part in one cache offer, as the iPhone shows it. The JSON is what lounge.cache_team_note built in the
/// isolated C5 run (synthetic ledger; owner viewer, reviewer advisor, separate reader watch).
final class CacheTeamNoteTests: XCTestCase {
  private let built = #"""
  {"advisor": {"agent": "advisor", "reason": "reviewMatched"},
   "owner": {"agent": "viewer", "errorBytes": 7, "reason": "forecastCompared"},
   "parts": [{"agent": "viewer", "forecastBytes": 100, "role": "researcher"},
             {"agent": "advisor", "prediction": "moved", "role": "reviewer", "vote": "disagree"}],
   "reading": {"agent": "watch", "changeBytes": 16, "creditedBytes": 0, "movedBytes": 8388625}}
  """#

  private func bytes(_ value: Int64) -> String { "\(value) B" }

  func testMeasuredTotalAndChangeAreDifferentFromCreditedSpace() throws {
    let current = built.replacingOccurrences(of: #""changeBytes""#, with: #""freeBytes": 107, "changeBytes""#)
    let note = try JSONDecoder().decode(CacheTeamNote.self, from: Data(current.utf8))
    let lines = note.lines(bytes: bytes)
    XCTAssertEqual(lines[0], "viewer predicted 100 bytes of free space after the move.")
    XCTAssertEqual(lines[2], "8388625 B moved to the Trash. watch independently measured 107 bytes free. Change: +16 bytes. Counted as freed: 0 bytes.")
    XCTAssertTrue(lines[3].contains("7 bytes off the measured free space"))
  }

  func testWhoTookPartWhatWasReadAndWhoTakesTheNextTask() throws {
    let note = try JSONDecoder().decode(CacheTeamNote.self, from: Data(built.utf8))
    XCTAssertEqual(note.lines(bytes: bytes), [
      "viewer predicted 100 bytes of free space after the move.",
      "advisor reviewed the cache: disagreed, and expected it to move.",
      "8388625 B moved to the Trash. watch checked the move. Total free space is unknown. Change: +16 bytes. "
        + "Counted as freed: 0 bytes.",
      "Next cache task: viewer leads, from its checked forecast, 7 bytes off the measured free space.",
      "Next cache task: advisor advises, because its review matched what happened.",
    ])
    let outcome = CacheOutcome(offer: UUID(), state: .moved, planned: 1, moved: 1, team: note)
    let wire = try JSONDecoder().decode(CacheOutcome.self, from: JSONEncoder().encode(outcome))
    XCTAssertEqual(wire, outcome)
    XCTAssertEqual(outcome.with(team: nil).team, nil)
    XCTAssertEqual(outcome.with(team: nil).moved, 1)
  }

  func testSignedChangeZeroAndLargeForecastStayExact() {
    let note = CacheTeamNote(parts: [.init(agent: "viewer", role: .researcher, forecastBytes: .max)],
      reading: .init(agent: "watch", movedBytes: 1, changeBytes: -.max, creditedBytes: 0, freeBytes: 0),
      owner: .init(agent: "viewer", reason: .forecastCompared, errorBytes: .max), advisor: nil)
    let lines = note.lines(bytes: bytes)
    XCTAssertTrue(lines[0].contains("9223372036854775807 bytes"))
    XCTAssertTrue(lines[1].contains("measured 0 bytes free. Change: -9223372036854775807 bytes"))
    XCTAssertTrue(lines[2].contains("9223372036854775807 bytes off"))
  }

  func testAnAnswerOnlyAppearsWhenTheMacHoldsTheRealReply() {
    let asked = CacheTeamNote(parts: [.init(agent: "advisor", role: .reviewer, answered: "viewer", vote: "agree")],
                              reading: nil, owner: nil, advisor: nil)
    XCTAssertEqual(asked.lines(bytes: bytes).first, "advisor answered viewer’s request: agreed.")
    let review = CacheTeamNote(parts: [.init(agent: "advisor", role: .reviewer, vote: "agree")],
                              reading: nil, owner: nil, advisor: nil)
    XCTAssertEqual(review.lines(bytes: bytes).first, "advisor reviewed the cache: agreed.")
  }

  // test_cache_live_row's reviewer case: A really had a consultation, but only
  // the reviewer's contribution is reusable for B. The phone gets no requester.
  func testReviewWithoutACitableRequesterOnlyExplainsTheVerifiedReview() throws {
    let json = #"""
    {"advisor": {"agent": "advisor", "reason": "reviewMatched"}, "owner": {"agent": null, "reason": "noExperience"}, "parts": [{"agent": "advisor", "prediction": "moved", "role": "reviewer", "vote": "disagree"}], "reading": {"agent": "watch", "changeBytes": 16, "creditedBytes": 0, "freeBytes": 107, "movedBytes": 8388625}}
    """#
    let note = try JSONDecoder().decode(CacheTeamNote.self, from: Data(json.utf8))
    XCTAssertEqual(note.lines(bytes: bytes), [
      "advisor reviewed the cache: disagreed, and expected it to move.",
      "8388625 B moved to the Trash. watch independently measured 107 bytes free. Change: +16 bytes. Counted as freed: 0 bytes.",
      "Next cache task: no one leads yet. No verified experience is available for this role.",
      "Next cache task: advisor advises, because its review matched what happened.",
    ])
  }

  func testNoExperienceAndAHeldTaskSayDifferentThings() {
    let none = CacheTeamNote(parts: [], reading: nil, owner: .init(agent: nil, reason: .noExperience),
                             advisor: .init(agent: nil, reason: .noExperience))
    XCTAssertEqual(none.lines(bytes: bytes), [
      "The next cache task waits. Neither role has verified experience yet.",
    ])
    let held = CacheTeamNote(parts: [.init(agent: "viewer", role: .researcher)], reading: nil, owner: nil, advisor: nil)
    XCTAssertEqual(held.lines(bytes: bytes), [
      "viewer investigated without a forecast.",
      "There’s no reading of a moved folder to show for this offer, so it doesn’t count as experience.",
      "The next cache task waits. The lead and advisor haven’t been chosen.",
    ])
  }

  func testExplanationRequiresACurrentSingleMoveAndIsNotRestoredFromDisk() throws {
    let id = UUID()
    let note = try JSONDecoder().decode(CacheTeamNote.self, from: Data(built.utf8))
    let response = CacheOutcome(offer: id, state: .moved, planned: 1, moved: 1,
                                folders: [.init(name: "build", state: .moved)], team: note)
    var decision = CacheDecision(restoring: .init(answer: .init(offer: id, target: "row", revision: 1, approve: true)))
    decision.receive(offer: nil, outcome: response, now: 1, shared: true)
    XCTAssertEqual(decision.outcome?.team, note)
    XCTAssertNil(decision.saved.outcome?.team)
    decision.receive(offer: nil, outcome: response.with(team: nil), now: 2, shared: true)
    XCTAssertNil(decision.outcome?.team)
    decision.receive(offer: nil, outcome: response, now: 3, shared: true)
    XCTAssertEqual(decision.outcome?.team, note)
    let restored = CacheReturnView(offer: id, look: UUID(), generation: 1, inFlight: false,
                                  folders: [.init(name: "build", state: .putBack)])
    decision.receive(offer: nil, outcome: response, now: 4, shared: true, returned: restored)
    XCTAssertNil(decision.outcome?.team)
    decision.receive(offer: nil, outcome: response, now: 5, shared: false)
    XCTAssertNil(decision.outcome)
  }

  func testMissingOrLateLookCannotReviveAnExplanationAfterPutBackOrAnUnknownLocation() throws {
    let note = try JSONDecoder().decode(CacheTeamNote.self, from: Data(built.utf8))
    let id = UUID(), look = UUID()
    let response = CacheOutcome(offer: id, state: .moved, planned: 1, moved: 1,
                                folders: [.init(name: "build", state: .moved)], team: note)
    func location(_ generation: Int, _ state: CacheOutcome.Folder.State) -> CacheReturnView {
      CacheReturnView(offer: id, look: look, generation: generation, inFlight: false,
                      folders: [.init(name: "build", state: state)])
    }
    for state in [CacheOutcome.Folder.State.putBack, .unknown] {
      var decision = CacheDecision(restoring: .init(answer: .init(offer: id, target: "row", revision: 1, approve: true)))
      decision.receive(offer: nil, outcome: response, now: 1, shared: true)
      XCTAssertEqual(decision.outcome?.team, note)
      let latest = location(2, state)
      decision.receive(offer: nil, outcome: response, now: 2, shared: true, returned: latest)
      XCTAssertNil(decision.outcome?.team)
      for report in [nil, location(1, .moved)] {
        var phone = decision
        phone.receive(offer: nil, outcome: response, now: 3, shared: true, returned: report)
        XCTAssertEqual(phone.returned, latest)
        XCTAssertFalse(phone.canPutBack(0))
        XCTAssertNil(phone.outcome?.team, "location=\(state), late generation=\(String(describing: report?.generation))")
        XCTAssertNil(phone.saved.outcome?.team)
        phone.receive(offer: nil, outcome: response, now: 4, shared: true, returned: location(3, .moved))
        XCTAssertEqual(phone.outcome?.team, note)
        XCTAssertTrue(phone.canPutBack(0))
      }
    }
  }

  func testAnOlderMacWithoutTheNoteStillDecodes() throws {
    let old = #"{"offer":"00000000-0000-0000-0000-000000000001","state":"kept"}"#
    XCTAssertNil(try JSONDecoder().decode(CacheOutcome.self, from: Data(old.utf8)).team)
  }
}
