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

  func testWhoTookPartWhatWasReadAndWhoTakesTheNextTask() throws {
    let note = try JSONDecoder().decode(CacheTeamNote.self, from: Data(built.utf8))
    XCTAssertEqual(note.lines(bytes: bytes), [
      "viewer looked into it on its own and expected about 100 B back.",
      "advisor reviewed it on its own: disagreed, and expected it to move.",
      "watch, which didn’t move it, checked afterwards: 8388625 B went to the Trash and free space changed by 16 B. "
        + "Counted as freed: 0 B.",
      "Next cache task: viewer leads, from its checked forecast, 7 bytes off what was measured.",
      "Next cache task: advisor advises, because its review matched what happened.",
    ])
    let outcome = CacheOutcome(offer: UUID(), state: .moved, planned: 1, moved: 1, team: note)
    let wire = try JSONDecoder().decode(CacheOutcome.self, from: JSONEncoder().encode(outcome))
    XCTAssertEqual(wire, outcome)
    XCTAssertEqual(outcome.with(team: nil).team, nil)
    XCTAssertEqual(outcome.with(team: nil).moved, 1)
  }

  func testAnAnswerOnlyAppearsWhenTheMacHoldsTheRealReply() {
    let asked = CacheTeamNote(parts: [.init(agent: "advisor", role: .reviewer, answered: "viewer", vote: "agree")],
                              reading: nil, owner: nil, advisor: nil)
    XCTAssertEqual(asked.lines(bytes: bytes).first, "advisor answered viewer’s request: agreed.")
    let alone = CacheTeamNote(parts: [.init(agent: "advisor", role: .reviewer, vote: "agree")],
                              reading: nil, owner: nil, advisor: nil)
    XCTAssertEqual(alone.lines(bytes: bytes).first, "advisor reviewed it on its own: agreed.")
  }

  func testNoExperienceAndAHeldTaskSayDifferentThings() {
    let none = CacheTeamNote(parts: [], reading: nil, owner: .init(agent: nil, reason: .noExperience),
                             advisor: .init(agent: nil, reason: .noExperience))
    XCTAssertEqual(none.lines(bytes: bytes), [
      "Next cache task: no one leads yet. No agent has checked experience for it.",
      "Next cache task: no one advises yet. No agent has checked experience for it.",
    ])
    let held = CacheTeamNote(parts: [.init(agent: "viewer", role: .researcher)], reading: nil, owner: nil, advisor: nil)
    XCTAssertEqual(held.lines(bytes: bytes), [
      "viewer looked into it on its own.",
      "There’s no reading of a moved folder to show for this offer, so it doesn’t count as experience.",
      "The next cache task waits: its lead isn’t chosen.",
      "The next cache task waits: its advisor isn’t chosen.",
    ])
  }

  func testAnOlderMacWithoutTheNoteStillDecodes() throws {
    let old = #"{"offer":"00000000-0000-0000-0000-000000000001","state":"kept"}"#
    XCTAssertNil(try JSONDecoder().decode(CacheOutcome.self, from: Data(old.utf8)).team)
  }
}
