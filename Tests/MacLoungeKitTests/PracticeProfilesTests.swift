import XCTest
@testable import MacLoungeKit

/// Exercise only the two local samples. No registration or live data is needed.
final class PracticeProfilesTests: XCTestCase {
  func testTheThreePhoneEntrancesKeepTheirOwnGuidance() {
    typealias Connection = PracticeRoomButton.Connection
    XCTAssertEqual(Connection.first.heading, "First connection")
    XCTAssertEqual(Connection.first.guidance, "For live work, register your Mac over USB. You can practice without registering.")
    XCTAssertEqual(Connection.reconnect.heading, "Reconnect")
    XCTAssertEqual(Connection.reconnect.guidance, "This iPhone is registered. Reconnect by USB or the same Wi-Fi. No new code needed.")
    XCTAssertEqual(Connection.connected.heading, "Connected")
    XCTAssertEqual(Connection.connected.guidance, "Your Mac is connected. Practice stays on this device.")
  }

  func testOnlyOpeningHelpCountsAndOnlyCancellingAReviewCounts() {
    let room = PracticeSession()
    room.choose()
    room.toggleHelp()
    XCTAssertTrue(room.help)
    room.toggleHelp()
    XCTAssertFalse(room.help)
    XCTAssertEqual(room.requests, 1)
    room.toggleHelp()
    room.selectReviewer(room.alex)
    room.choose()
    XCTAssertEqual(room.step, .choose)
    XCTAssertFalse(room.help)
    XCTAssertEqual(room.requests, 2)
    XCTAssertEqual(room.cancellations, 1)
    XCTAssertFalse(room.alex.assigned)
    room.selectReviewer(room.blair)
    room.choose()
    XCTAssertEqual(room.cancellations, 1)
    XCTAssertEqual(room.requests, 2)
  }

  func testBlairCannotReceiveTheReviewOrAProfileChange() {
    let room = PracticeSession()
    room.choose()
    room.selectReviewer(room.blair)
    XCTAssertEqual(room.step, .unavailable)
    room.selectReviewer(room.alex)
    room.confirm()
    room.setChecklist(true)
    XCTAssertEqual(room.step, .unavailable)
    XCTAssertFalse(room.blair.canReview)
    XCTAssertFalse(room.blair.assigned)
    XCTAssertFalse(room.blair.checklist)
    XCTAssertFalse(room.alex.assigned)
    XCTAssertFalse(room.alex.checklist)
    room.choose()
    XCTAssertEqual(room.step, .choose)
    XCTAssertEqual(room.cancellations, 0)
  }

  func testChoosingAlexRequiresASeparateConfirmationToAssign() {
    let room = PracticeSession()
    room.confirm()
    XCTAssertEqual(room.step, .welcome)
    room.choose()
    room.confirm()
    XCTAssertEqual(room.step, .choose)
    room.selectReviewer(room.alex)
    XCTAssertEqual(room.step, .review)
    XCTAssertFalse(room.alex.assigned)
    room.setChecklist(true)
    XCTAssertFalse(room.alex.checklist)
    room.selectReviewer(room.blair)
    XCTAssertEqual(room.step, .review)
    room.confirm()
    XCTAssertEqual(room.step, .result)
    XCTAssertTrue(room.alex.assigned)
    XCTAssertFalse(room.alex.checklist)
    XCTAssertFalse(room.blair.assigned)
    room.confirm()
    room.choose()
    XCTAssertEqual(room.step, .result)
    XCTAssertEqual(room.cancellations, 0)
  }

  func testChecklistOnlyChangesAlexAfterAssignment() {
    let room = PracticeSession()
    room.choose()
    room.selectReviewer(room.alex)
    room.confirm()
    for loaded in [true, true, false, false, true] {
      room.setChecklist(loaded)
      XCTAssertEqual(room.alex.checklist, loaded)
      XCTAssertTrue(room.alex.assigned)
      XCTAssertTrue(room.alex.canReview)
      XCTAssertFalse(room.blair.checklist)
      XCTAssertFalse(room.blair.assigned)
      XCTAssertFalse(room.blair.canReview)
      XCTAssertEqual(room.step, .result)
    }
  }

  func testStartingAnotherPracticeDiscardsBothProfilesAndCounters() {
    let first = PracticeSession()
    first.choose()
    first.toggleHelp()
    first.selectReviewer(first.alex)
    first.choose()
    first.selectReviewer(first.alex)
    first.confirm()
    first.setChecklist(true)
    XCTAssertEqual(first.requests, 1)
    XCTAssertEqual(first.cancellations, 1)
    XCTAssertTrue(first.alex.checklist)

    let next = PracticeSession()
    XCTAssertEqual(next.step, .welcome)
    XCTAssertEqual(next.alex.name, "Alex · Profile A")
    XCTAssertEqual(next.blair.name, "Blair · Profile B")
    XCTAssertEqual(next.requests, 0)
    XCTAssertEqual(next.cancellations, 0)
    XCTAssertFalse(next.help)
    XCTAssertFalse(next.alex.assigned)
    XCTAssertFalse(next.alex.checklist)
    XCTAssertFalse(next.blair.assigned)
    XCTAssertFalse(next.blair.checklist)
  }

  #if os(iOS)
  func testArtAndRoleLabelsIdentifyTheSameTwoSampleProfiles() {
    let room = PracticeSession()
    XCTAssertEqual(PracticeSample.alex.label, room.alex.name + " · Reviewer")
    XCTAssertEqual(PracticeSample.blair.label, room.blair.name + " · Observer")
    XCTAssertEqual(PracticeSample.alex.strip, "cafe-shiba-sit")
    XCTAssertEqual(PracticeSample.blair.strip, "cafe-charcoal-sit")
    XCTAssertNil(PracticeSample.alex.firstFrame(in: nil))
    XCTAssertNil(PracticeSample.blair.firstFrame(in: nil))
  }
  #endif
}
