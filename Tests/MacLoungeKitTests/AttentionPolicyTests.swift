import MacLoungeKit
import XCTest

final class AttentionPolicyTests: XCTestCase {
  private func run(_ inputs: [AttentionInput], from start: Attention = Attention())
    -> (Attention, transitions: Int, announcements: [[String]])
  {
    var attention = start
    var transitions = 0
    var announcements = [[String]]()
    for input in inputs {
      let decision = Attention.reduce(previous: attention, input: input)
      attention = decision.attention
      transitions += decision.transition ? 1 : 0
      if !decision.announce.isEmpty { announcements.append(decision.announce) }
    }
    return (attention, transitions, announcements)
  }

  func testSameStateHundredTimesMovesOnce() {
    let (attention, transitions, announcements) = run(
      Array(repeating: .state("wait", key: "goal/1/wait"), count: 100))
    XCTAssertEqual(attention.shown, "wait")
    XCTAssertEqual(transitions, 1)
    XCTAssertEqual(announcements, [["goal/1/wait"]])
  }

  func testFocusHoldsAndEndsWithOneAnnouncement() {
    var inputs: [AttentionInput] = [.focus(true)]
    for i in 0..<25 {  // One frame a minute for 25 minutes, three items repeating.
      inputs.append(.state("work", key: "note\(i % 3)/1/work"))
      inputs.append(.state("bring", key: "note\(i % 3)/1/bring"))
    }
    let during = run(inputs)
    XCTAssertEqual(during.transitions, 0)
    XCTAssertEqual(during.announcements, [])
    XCTAssertNil(during.0.shown)
    let after = run([.focus(false), .focus(false), .focus(true), .focus(false)], from: during.0)
    XCTAssertEqual(after.announcements, [["note0/1/bring", "note1/1/bring", "note2/1/bring"]])
    XCTAssertEqual(after.transitions, 1)
    XCTAssertEqual(after.0.shown, "bring")
  }

  func testItemDoneDuringFocusIsNotAnnouncedLater() {
    let (attention, _, announcements) = run([
      .focus(true), .state("wait", key: "reply/1/wait"), .state("sleep", key: "reply/1/sleep"),
      .focus(false),
    ])
    XCTAssertEqual(announcements, [])
    XCTAssertNil(attention.shown)
  }

  func testUrgentPassesOnceDuringFocus() {
    let (_, transitions, announcements) = run([
      .focus(true), .state("wait", key: "due/1/wait", urgent: true),
      .state("wait", key: "due/1/wait", urgent: true),
    ])
    XCTAssertEqual(transitions, 1)
    XCTAssertEqual(announcements, [["due/1/wait"]])
  }

  func testTypingHoldsTheCatLikeFocusAndEndsWithOneSummary() {
    let during = run([
      .acting(true), .state("wait", key: "reply/1/wait"), .state("wait", key: "reply/1/wait"),
      .state("bring", key: "note/1/bring"),
    ])
    XCTAssertEqual(during.transitions, 0)
    XCTAssertEqual(during.announcements, [])
    let after = run([.acting(false), .acting(false)], from: during.0)
    XCTAssertEqual(after.transitions, 1)
    XCTAssertEqual(after.announcements, [["note/1/bring", "reply/1/wait"]])
    XCTAssertEqual(after.0.shown, "wait")
  }

  func testALockedScreenHoldsEvenUrgentItemsUntilUnlock() {
    let during = run([.locked(true), .state("wait", key: "due/1/wait", urgent: true)])
    XCTAssertEqual(during.transitions, 0)
    XCTAssertEqual(during.announcements, [])
    let after = run([.locked(false)], from: during.0)
    XCTAssertEqual(after.announcements, [["due/1/wait"]])
    XCTAssertEqual(after.0.shown, "wait")
  }

  func testAKeepAwakeOfferWaitsOutFocusTypingAndLockAndIsSaidOnce() {
    let offer = KeepAwakeOffer.item("lounge:e1") + "/offer"
    for busy in [AttentionInput.focus(true), .acting(true), .locked(true)] {
      let free: AttentionInput =
        switch busy {
        case .focus: .focus(false)
        case .acting: .acting(false)
        default: .locked(false)
        }
      let (attention, _, announcements) = run([busy, .state("bring", key: offer), .state("bring", key: offer), free])
      XCTAssertEqual(announcements, [[offer]], "held while busy, said once after")
      XCTAssertEqual(attention.shown, "bring")
      let (_, _, again) = run(Array(repeating: .state("bring", key: offer), count: 50), from: attention)
      XCTAssertTrue(again.isEmpty, "never said twice for the same task")
    }
  }

  func testAnOfferWhoseTaskEndedWhileHeldIsNeverSaidAndAnswerLeavesOtherItems() {
    let offer = KeepAwakeOffer.item("lounge:e1")
    let (held, _, said) = run([.focus(true), .state("bring", key: offer + "/offer"), .withdraw(offer), .focus(false)])
    XCTAssertTrue(said.isEmpty, "the task ended before the user was free")
    XCTAssertNil(held.shown)
    // Shown and then answered: the cat leaves the offer, but a decision that waits keeps the cat waiting.
    let (shown, _, _) = run([.state("bring", key: offer + "/offer")])
    XCTAssertEqual(run([.withdraw(offer)], from: shown).0.shown, nil)
    let (waiting, _, _) = run([.state("bring", key: offer + "/offer"), .state("wait", key: "goal/1/wait")])
    XCTAssertEqual(run([.withdraw(offer)], from: waiting).0.shown, "wait")
  }

  func testAnOfferStandsOnlyOnceSaidAndUntilTakenBack() {
    let a = KeepAwakeOffer.item("lounge:a"), b = KeepAwakeOffer.item("lounge:b")
    let (held, _, _) = run([.focus(true), .state("bring", key: a + "/offer")])
    XCTAssertEqual(held.standing("keep-awake:"), [], "nothing to show while it is held")
    let (both, _, _) = run([.focus(false), .state("bring", key: b + "/offer")], from: held)
    XCTAssertEqual(both.standing("keep-awake:"), [a, b], "two tasks, each its own offer")
    let (one, _, _) = run([.withdraw(a)], from: both)
    XCTAssertEqual(one.standing("keep-awake:"), [b])
    XCTAssertEqual(one.standing("goal"), [])
  }

  func testAnOfferSaidAfterFocusLeavesTheCatWhenAnsweredButOtherNewsStays() {
    let offer = KeepAwakeOffer.item("lounge:a")
    let (said, _, _) = run([.focus(true), .state("bring", key: offer + "/offer"), .focus(false)])
    XCTAssertEqual(said.shown, "bring")
    XCTAssertNil(run([.withdraw(offer)], from: said).0.shown, "answered: the cat goes back to sleep")
    let (both, _, _) = run([
      .focus(true), .state("bring", key: offer + "/offer"), .state("wait", key: "goal/1/wait"), .focus(false),
    ])
    let (left, _, again) = run([.withdraw(offer), .withdraw(offer)], from: both)
    XCTAssertEqual(left.shown, "wait", "the decision still waits")
    XCTAssertTrue(again.isEmpty)
  }

  func testWhatTheCatShowsSettlesQuietlyWhileTheUserActs() {
    let (shown, _, _) = run([.state("wait", key: "reply/1/wait")])
    XCTAssertEqual(shown.shown, "wait")
    // The user approves with a click: the task ends while they are still acting.
    let (acting, _, said) = run([.acting(true), .state("sleep", key: "reply/1/sleep")], from: shown)
    XCTAssertNil(acting.shown, "the cat no longer waits on a card that is gone")
    XCTAssertTrue(said.isEmpty, "settling is never said")
    XCTAssertNil(run([.acting(false)], from: acting).0.shown)
    // Other news that came while the user acted still waits for them.
    let (both, _, _) = run(
      [.acting(true), .state("sleep", key: "reply/1/sleep"), .state("bring", key: "note/1/bring")], from: shown)
    XCTAssertEqual(run([.acting(false)], from: both).0.shown, "bring")
  }
}
