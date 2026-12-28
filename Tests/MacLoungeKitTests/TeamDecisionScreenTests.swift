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

  private func screen(_ card: LoungeCard?, opened: LoungeCard? = nil, approved: Bool = false, confirmed: Bool = false,
                      live: Bool = true, sending: Bool = false) -> TeamDecisionScreen {
    TeamDecisionScreen(card: card, opened: opened, approved: approved, confirmed: confirmed, live: live,
                       sending: sending, timeZone: seoul, locale: english, now: now)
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
    // Nothing to decide on: the board says why, and offers no choice that would send nothing.
    XCTAssertEqual(bare.message, ["This iPhone can decide only on changes to schedule.md.",
                                  "Nothing in the file was changed."])
    XCTAssertEqual(bare.actions, [])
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
    let reason = "No other agent has read the file back to check it yet."
    let unknown = screen(card("unknown", ["Reason": reason], title: "Result unconfirmed"))
    XCTAssertEqual(unknown.phase, .unconfirmed)
    // The TV says the state; the drawer and the board do not repeat it.
    XCTAssertNil(unknown.drawer)
    XCTAssertEqual(unknown.message, ["It is not known yet whether schedule.md changed.", reason])
    XCTAssertFalse(unknown.message.joined().contains("Saved"))
    let checking = screen(card("verifying"))
    XCTAssertEqual(checking.phase, .checking)
    XCTAssertEqual(checking.message, ["Your Mac started the change.", "worker is making it.",
                                      "No other agent has read schedule.md back to check it yet."])
  }

  func testASavedResultNamesWhoSavedAndWhoReadItBack() {
    let saved = screen(card("verified", ["Saved by": "worker", "Read by": "audit"], title: "Saved and verified"))
    XCTAssertEqual(saved.phase, .saved)
    XCTAssertEqual(saved.message, ["worker saved the change.",
                                   "audit, a different agent, read schedule.md again and found it."])
    XCTAssertNil(saved.drawer)
    // Without a reader the line is left out.
    XCTAssertEqual(screen(card("verified", ["Saved by": "worker"])).message, ["worker saved the change."])
  }

  func testHoldDeclineAndCancelSayWhatTheCardSays() {
    let held = screen(card("held", ["Reason": "The paired connection was lost."], title: "On hold"))
    XCTAssertEqual(held.phase, .onHold)
    XCTAssertEqual(held.message, ["The paired connection was lost.", "Nothing in schedule.md was changed."])
    XCTAssertNil(held.drawer)
    XCTAssertEqual(screen(card("held")).message, ["Your Mac stopped this request for now.",
                                                   "Nothing in schedule.md was changed."])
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

  func testAnotherRequestOrVersionOnAnOpenScreenOffersNoChoice() {
    let opened = card("awaiting_decision")
    let other = LoungeCard(id: "team:other", kind: "team.v1", title: opened.title, digest: "d", fields: opened.fields)
    var otherInSession = other
    otherInSession.generation = "g"
    var newer = card("awaiting_decision", ["Version": "3", "Change": "2026-12-22 → 2026-12-30"])
    newer = LoungeCard(id: newer.id, kind: newer.kind, title: newer.title, digest: "new", fields: newer.fields)
    newer.generation = "g"
    var nextSession = opened
    nextSession.generation = "g2"
    for changed in [otherInSession, newer, nextSession, card("awaiting_decision", ["Change": "2026-12-22 → 2026-12-28"])] {
      let shown = screen(changed, opened: opened)
      XCTAssertEqual(shown.phase, .changed)
      XCTAssertEqual(shown.actions, [])
      XCTAssertNil(shown.notice)
    }
    // The same request moving on keeps its choices: Undo after an approval.
    XCTAssertEqual(screen(card("pending_undo"), opened: opened).actions, [.revoke])
    XCTAssertTrue(TeamDecisionScreen.sameRequest(card("verified"), opened))
  }

  func testAPassedDeadlineOffersNoChoice() {
    let late = screen(card("awaiting_decision", ["expires_at": "2026-12-25T07:50:00Z"]))
    XCTAssertEqual(late.phase, .expired)
    XCTAssertEqual(late.actions, [])
    XCTAssertEqual(late.headline, "The time to decide has passed")
    XCTAssertEqual(late.drawer, .init(label: "Ended", value: "4:50 PM"))
    XCTAssertEqual(late.message, ["This request can no longer be approved.", "Nothing in schedule.md was changed."])
    XCTAssertEqual(screen(card("awaiting_decision", ["expires_at": "2026-12-25T07:50:01Z"])).phase, .deciding)
  }

  func testALostConnectionAfterApprovingSaysUndoCannotBeSent() {
    // The phone lets go of the card when the connection drops; the opened request is what is left.
    let undo = screen(nil, opened: card("pending_undo"), live: false)
    XCTAssertEqual(undo.phase, .disconnected)
    XCTAssertEqual(undo.target, "schedule.md")
    XCTAssertEqual(undo.message.first, "Undo can’t be sent until your iPhone reconnects.")
    XCTAssertTrue(undo.message.last?.contains("can’t tell whether that happened") == true)
    XCTAssertEqual(screen(nil, opened: card("awaiting_decision"), approved: true, live: false).message, undo.message)
    XCTAssertEqual(screen(nil, opened: card("awaiting_decision"), live: false).message,
                   ["Choices can’t be sent until your iPhone reconnects."])
  }

  /// The cat speaks about a card only while the user can still act on it: a decision before its deadline, or an
  /// approval still in its undo time. Every other state leaves the room quiet.
  func testTheCatSpeaksOnlyWhileTheUserCanStillAct() {
    let soon = ["expires_at": "2026-12-25T08:07:00Z"]
    let past = ["expires_at": "2026-12-25T07:49:00Z"]
    XCTAssertEqual(screen(card("awaiting_decision", soon)).catLine, "A request needs your decision.")
    XCTAssertEqual(screen(card("awaiting_decision")).catLine, "A request needs your decision.")
    XCTAssertEqual(screen(card("pending_undo")).catLine, "You approved it. You can still undo it.")
    for state in ["verifying", "unknown", "verified", "denied", "cancelled", "held", "something_new"] {
      XCTAssertNil(screen(card(state)).catLine, state)
    }
    XCTAssertNil(screen(card("awaiting_decision", past)).catLine, "deadline passed")
    XCTAssertNil(screen(card("awaiting_decision", soon), live: false).catLine, "disconnected")
    XCTAssertNil(screen(nil).catLine, "gone")
    let other = card("awaiting_decision", soon.merging(["Version": "3"]) { $1 })
    XCTAssertNil(screen(other, opened: card("awaiting_decision", soon)).catLine, "changed")
    // While a choice is on its way the cat still says why it is there.
    XCTAssertEqual(screen(card("awaiting_decision", soon), sending: true).catLine, "A request needs your decision.")
  }

  /// The deadline the room waits for, so the wand and the buttons change when it passes with no new card.
  func testTheDeadlineIsKeptOnlyWhileDeciding() {
    let soon = ["expires_at": "2026-12-25T08:07:00Z"]
    XCTAssertEqual(screen(card("awaiting_decision", soon)).deadline, Date(timeIntervalSince1970: 1_798_185_000 + 17 * 60))
    XCTAssertNil(screen(card("awaiting_decision", ["expires_at": "2026-12-25T07:49:00Z"])).deadline)
    XCTAssertNil(screen(card("pending_undo", soon)).deadline)
    XCTAssertNil(screen(card("awaiting_decision")).deadline)
  }

  /// Once this iPhone has sent the confirmation of its approval, the undo time is over and the Mac may be making the
  /// change: nothing says it has not started, nothing offers Undo, and the room's cat goes quiet. A later card of
  /// the request says where it is.
  func testAConfirmedApprovalNoLongerPromisesThatUndoStopsIt() {
    let confirmed = screen(card("pending_undo"), confirmed: true)
    XCTAssertEqual(confirmed.phase, .confirmed)
    XCTAssertEqual(confirmed.actions, [])
    XCTAssertNil(confirmed.catLine)
    XCTAssertEqual(confirmed.message, ["Your iPhone confirmed your approval, so your Mac may have started the change.",
                                       "It is not known yet whether schedule.md changed."])
    XCTAssertFalse(confirmed.message.joined().contains("Undo"))
    XCTAssertEqual(confirmed.drawer, .init(label: "Status", value: "Confirmed"))
    XCTAssertFalse(TeamDecisionScreen.allows(.revoke, on: card("pending_undo"), confirmed: true))
    XCTAssertTrue(TeamDecisionScreen.allows(.revoke, on: card("pending_undo")))
    // Before the confirmation the undo time reads as before.
    XCTAssertEqual(screen(card("pending_undo")).actions, [.revoke])
    // The next card follows its own state.
    XCTAssertEqual(screen(card("verifying"), confirmed: true).phase, .checking)
    // Lost connection after the confirmation: no promise that Undo can still be sent.
    let lost = screen(nil, opened: card("pending_undo"), approved: true, confirmed: true, live: false)
    XCTAssertEqual(lost.message, ["Your iPhone confirmed your approval, so your Mac may have started the change.",
                                  "This iPhone can’t tell whether it did."])
  }

  /// A card this iPhone cannot answer offers no choice that would send nothing, and says why. The same conditions
  /// decide what PhoneLink sends.
  func testACardThisIPhoneCannotAnswerOffersNoChoiceAndSaysWhy() {
    let soon = ["expires_at": "2026-12-25T08:07:00Z"]
    let cases: [([String: String], String)] = [
      (["Target": "notes.md"], "This iPhone can decide only on changes to schedule.md."),
      (["Version": "0"], "This request doesn’t say what would change, so it can’t be decided on this iPhone."),
      (["Version": "two"], "This request doesn’t say what would change, so it can’t be decided on this iPhone."),
      (["Change": ""], "This request doesn’t say what would change, so it can’t be decided on this iPhone."),
    ]
    for (extra, why) in cases {
      let refused = card("awaiting_decision", soon.merging(extra) { $1 })
      let shown = screen(refused)
      XCTAssertEqual(shown.phase, .cannotDecide, "\(extra)")
      XCTAssertEqual(shown.actions, [], "\(extra)")
      XCTAssertEqual(shown.message.first, why)
      XCTAssertEqual(TeamDecisionScreen.refusal(for: refused), why)
      XCTAssertFalse(TeamDecisionScreen.allows(.approve, on: refused))
      XCTAssertFalse(TeamDecisionScreen.allows(.reject, on: refused))
      XCTAssertEqual(shown.catLine, "A request came that can’t be decided on this iPhone.")
      XCTAssertNil(shown.footnote)
    }
    var unsealed = card("awaiting_decision", soon)
    unsealed.generation = nil
    XCTAssertEqual(screen(unsealed).actions, [])
    XCTAssertEqual(TeamDecisionScreen.refusal(for: unsealed),
                   "This request is incomplete, so it can’t be decided on this iPhone.")
    XCTAssertNil(TeamDecisionScreen.refusal(for: card("awaiting_decision", soon)))
    XCTAssertTrue(TeamDecisionScreen.allows(.approve, on: card("awaiting_decision", soon), now: now))
    XCTAssertFalse(TeamDecisionScreen.allows(.approve, on: card("pending_undo"), now: now))
  }

  /// A decision whose time passed offers no choice anywhere, as the board says (review 5, 3).
  func testAPassedDeadlineAllowsNoChoice() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let passed = card("awaiting_decision", ["expires_at": "2027-01-15T07:59:00Z"])
    let open = card("awaiting_decision", ["expires_at": "2027-01-15T08:01:00Z"])
    XCTAssertFalse(TeamDecisionScreen.allows(.approve, on: passed, now: now))
    XCTAssertFalse(TeamDecisionScreen.allows(.reject, on: passed, now: now))
    XCTAssertTrue(TeamDecisionScreen.allows(.approve, on: open, now: now))
    XCTAssertTrue(TeamDecisionScreen.allows(.reject, on: open, now: now))
    XCTAssertTrue(TeamDecisionScreen.allows(.approve, on: card("awaiting_decision"), now: now), "No deadline given.")
  }
}
