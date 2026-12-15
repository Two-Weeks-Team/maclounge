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
}
