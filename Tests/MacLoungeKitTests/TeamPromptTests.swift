import XCTest

@testable import MacLoungeKit

final class TeamPromptTests: XCTestCase {
  func testPromptScope() throws {
    // Python verifies these three cards against rooms.preview_intent.
    let fixture = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("lounge/fixtures/team/intent-preview.json")
    let cards = try JSONDecoder().decode([TeamPrompt].self, from: Data(contentsOf: fixture))
    XCTAssertEqual(cards.count, 3)
    let ambiguous = try XCTUnwrap(cards.last)
    let choice = ambiguous.viewState(current: ambiguous)
    XCTAssertEqual(choice.question, "Which request do you mean?")
    XCTAssertEqual(choice.targetLabel, "schedule.md, Version 2")
    XCTAssertEqual(choice.change, "Move deadline to Dec 27")
    XCTAssertFalse(choice.restriction.isEmpty)
    XCTAssertFalse(choice.canEdit)
    XCTAssertFalse(choice.canApprove)

    func request(
      role: String? = "researcher", kind: String = "agreement", action: String = "review",
      room: String = "schedule", sender: String = "member-a", caseID: String = "due-01",
      revision: Int = 2, pending: String = "due-review", change: String = "Move deadline to Dec 27"
    ) -> TeamPrompt {
      let intent = TeamPrompt.Preview.Intent(
        kind: kind, requestID: kind == "instruction" ? nil : "due-review", nextAction: action)
      let preview = TeamPrompt.Preview(
        room: room, sender: sender, role: role, caseID: caseID, revision: revision,
        pendingIDs: [pending], intent: intent)
      return TeamPrompt(preview: preview, target: "schedule.md", change: change)
    }

    let prompt = try XCTUnwrap(cards.dropFirst().first)
    XCTAssertEqual(prompt, request())
    let earlier = try XCTUnwrap(cards.first)
    XCTAssertFalse(earlier.viewState(current: prompt).canEdit)
    XCTAssertFalse(earlier.viewState(current: prompt).canApprove)
    let ready = prompt.viewState(current: prompt)
    XCTAssertTrue(ready.canEdit)
    XCTAssertFalse(ready.canApprove)
    XCTAssertNil(ready.question)
    for role in ["researcher", "reviewer", "observer", "executor", "unknown", nil] {
      let allowed = role == "researcher" || role == "reviewer"
      for (kind, action) in [
        ("agreement", "review"), ("approval", "review"),
        ("delegation", "propose"), ("instruction", "propose"),
        ("cancel", "cancel"), ("defer", "defer"),
      ] {
        let card = request(role: role, kind: kind, action: action)
        // The encoder omits the key when no role was supplied.
        let decoded = try JSONDecoder().decode(TeamPrompt.self, from: JSONEncoder().encode(card))
        let view = decoded.viewState(current: card)
        XCTAssertEqual(view.canEdit, allowed && ["review", "propose"].contains(action), kind)
        XCTAssertFalse(view.canApprove)
        if action == "review" { XCTAssertEqual(view.status, ready.status) }
        if action == "cancel" { XCTAssertEqual(view.status, "Cancellation requested") }
        if action == "defer" { XCTAssertEqual(view.status, "Deferral requested") }
        let refreshed = request(role: role, kind: kind, action: action, revision: 3)
        let stale = card.viewState(current: refreshed)
        XCTAssertFalse(stale.canEdit)
        XCTAssertFalse(stale.canApprove)
      }
    }
    for prior in [
      request(change: "Move deadline to Dec 22"), request(revision: 1), request(sender: "another"),
      request(room: "other"), request(caseID: "due-02"), request(pending: "replaced"),
      request(role: "reviewer"),
    ] {
      let stale = prior.viewState(current: prompt)
      XCTAssertFalse(stale.canApprove)
      XCTAssertFalse(stale.canEdit)
      XCTAssertTrue(stale.change.isEmpty)
      XCTAssertNotEqual(stale.status, ready.status)
    }
    let forged = request(action: "approve")
    XCTAssertFalse(forged.viewState(current: forged).canApprove)
    XCTAssertFalse(forged.viewState(current: forged).canEdit)
    let moved = request(pending: "unrelated")
    XCTAssertFalse(moved.viewState(current: moved).canEdit)
    XCTAssertEqual(moved.viewState(current: moved).question, choice.question)
    let invalid = request(revision: 0)
    XCTAssertFalse(invalid.viewState(current: invalid).canEdit)
    XCTAssertEqual(invalid.viewState(current: invalid).change, "")
  }
}
