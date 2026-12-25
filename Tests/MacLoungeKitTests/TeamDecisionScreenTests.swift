import MacLoungeKit
import XCTest

final class TeamDecisionScreenTests: XCTestCase {
  private let seoul = TimeZone(identifier: "Asia/Seoul")!
  private let english = Locale(identifier: "en_US")
  /// 2026-12-25 16:50 in Seoul.
  private let now = Date(timeIntervalSince1970: 1_798_185_000)

  private func card(_ state: String, _ extra: [String: String] = [:], title: String = "Review the deadline")
    -> LoungeCard
  {
    var fields = ["Target": "schedule.md", "Version": "2", "Change": "2026-12-22 → 2026-12-27", "State": state,
                  "Executor": "worker"]
    fields.merge(extra) { $1 }
    var value = LoungeCard(id: "team:r", kind: "team.v1", title: title, digest: "d", fields: fields)
    value.generation = "g"
    return value
  }

  private func screen(_ card: LoungeCard?, live: Bool = true, sending: Bool = false) -> TeamDecisionScreen {
    TeamDecisionScreen(card: card, live: live, sending: sending, timeZone: seoul, locale: english, now: now)
  }

  func testAWaitingDecisionShowsTheChangeItsDeadlineAndBothChoices() {
    let shown = screen(card("awaiting_decision", ["expires_at": "2026-12-25T08:07:00Z"]))
    XCTAssertEqual(shown.phase, .deciding)
    XCTAssertEqual(shown.notice, "Review the deadline")
    XCTAssertEqual(shown.headline, "Review the deadline")
    XCTAssertEqual(shown.target, "schedule.md")
    XCTAssertEqual(shown.change, .init(from: "Dec 22", to: "Dec 27"))
    XCTAssertEqual(shown.version, "Version 2")
    XCTAssertEqual(shown.drawer, .init(label: "Decide by", value: "5:07 PM"))
    XCTAssertEqual(shown.actions, [.reject, .approve])
    XCTAssertEqual(shown.footnote, "After you approve, you can undo for 10 seconds.")
  }

  func testAMissingOrMalformedValueLeavesItsLineOut() {
    // No deadline on the card: no drawer, never an invented one.
    XCTAssertNil(screen(card("awaiting_decision")).drawer)
    XCTAssertNil(screen(card("awaiting_decision", ["expires_at": "soon"])).drawer)
    XCTAssertNil(screen(card("awaiting_decision", ["expires_at": "2026-12-25T08:07:00+09:00"])).drawer)
    let bare = screen(card("awaiting_decision", ["Change": "", "Version": " ", "Target": ""]))
    XCTAssertNil(bare.change)
    XCTAssertNil(bare.version)
    XCTAssertNil(bare.target)
    XCTAssertEqual(bare.message, ["Only the file changes. Nothing changes until you approve."])
    // A machine time is not shown as written.
    XCTAssertNil(screen(card("awaiting_decision", ["Change": "2026-12-22T00:00:00Z → 2026-12-27T00:00:00Z"])).change)
  }

  func testADeadlineOnAnotherDayKeepsItsDateAndAnotherYearItsYear() {
    XCTAssertEqual(screen(card("awaiting_decision", ["expires_at": "2026-12-26T01:00:00Z"])).drawer?.value,
                   "Dec 26 at 10:00 AM")
    XCTAssertEqual(screen(card("awaiting_decision", ["Change": "2026-12-30 → 2027-01-04"])).change,
                   .init(from: "Dec 30, 2026", to: "Jan 4, 2027"))
  }

  func testOnlyTheUndoWindowOffersUndo() {
    let undo = screen(card("pending_undo", title: "Approved · waiting for confirmation"))
    XCTAssertEqual(undo.phase, .undoWindow)
    XCTAssertEqual(undo.actions, [.revoke])
    XCTAssertEqual(undo.drawer, .init(label: "Status", value: "Not started"))
    XCTAssertEqual(undo.message, ["Nothing has changed on your Mac yet. Undo stops it."])
    for state in ["held", "verifying", "unknown", "verified", "denied", "cancelled", "preparing", "other"] {
      XCTAssertEqual(screen(card(state)).actions, [], state)
      XCTAssertNil(screen(card(state)).footnote, state)
    }
  }

  func testAnUnconfirmedResultNeverReadsAsDone() {
    let unknown = screen(card("unknown", ["Reason": "Waiting for independent readback."], title: "Result unconfirmed"))
    XCTAssertEqual(unknown.phase, .unconfirmed)
    XCTAssertEqual(unknown.drawer?.value, "Not confirmed")
    XCTAssertEqual(unknown.message, ["The result is not confirmed. It is not known whether schedule.md changed.",
                                     "Waiting for independent readback."])
    XCTAssertFalse(unknown.message.joined().contains("Saved"))
    let checking = screen(card("verifying"))
    XCTAssertEqual(checking.phase, .checking)
    XCTAssertEqual(checking.message.last, "A separate reader has not confirmed it yet.")
  }

  func testASavedResultNamesWhoSavedAndWhoReadItBack() {
    let saved = screen(card("verified", ["Saved by": "worker", "Read by": "audit"], title: "Saved and verified"))
    XCTAssertEqual(saved.phase, .saved)
    XCTAssertEqual(saved.message, ["Saved by worker", "Read back by audit"])
    XCTAssertEqual(saved.drawer?.value, "Confirmed")
    // Without a reader the line is left out.
    XCTAssertEqual(screen(card("verified", ["Saved by": "worker"])).message, ["Saved by worker"])
  }

  func testHoldDeclineAndCancelSayWhatTheCardSays() {
    let held = screen(card("held", ["Reason": "The paired connection was lost."], title: "On hold"))
    XCTAssertEqual(held.phase, .onHold)
    XCTAssertEqual(held.message, ["The paired connection was lost."])
    XCTAssertEqual(screen(card("held")).message, [])
    XCTAssertEqual(screen(card("denied")).phase, .declined)
    XCTAssertEqual(screen(card("denied")).message, ["Nothing in schedule.md was changed."])
    XCTAssertEqual(screen(card("cancelled")).phase, .cancelled)
  }

  func testAChoiceOnItsWayRemovesTheChoices() {
    let sending = screen(card("awaiting_decision"), sending: true)
    XCTAssertEqual(sending.actions, [])
    XCTAssertNil(sending.footnote)
    XCTAssertEqual(sending.message.last, "Sending your choice to your Mac…")
  }

  func testDisconnectedOrGoneOffersNothing() {
    let lost = screen(card("awaiting_decision"), live: false)
    XCTAssertEqual(lost.phase, .disconnected)
    XCTAssertEqual(lost.actions, [])
    XCTAssertNil(lost.notice)
    let gone = screen(nil)
    XCTAssertEqual(gone.phase, .gone)
    XCTAssertNil(gone.notice)
    var other = card("awaiting_decision")
    other = LoungeCard(id: other.id, kind: "approval_request", title: "x", digest: "d", fields: other.fields)
    XCTAssertEqual(screen(other).phase, .gone)
  }
}
