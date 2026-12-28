import Foundation
import MacLoungeKit
import XCTest

final class PhoneSharingRetryTests: XCTestCase {
  private var phone = PhoneSharingRetry()

  private func poll(_ value: PhoneSharing?, _ receipt: SharingReceipt? = nil, tag: String = "P",
                    continuous: Bool = true) -> SharingAnswer? {
    phone.receive(value, receipt: receipt, registration: tag, continuous: continuous)
    return phone.outbound(registration: tag)
  }

  private func refuseStop(_ reported: PhoneSharing = .decline) throws -> SharingReceipt {
    XCTAssertNil(poll(.receive))
    XCTAssertTrue(phone.choose(.decline, registration: "P"))
    let stop = try XCTUnwrap(poll(.receive))
    let refused = SharingReceipt(id: stop.id, saved: false)
    XCTAssertNil(poll(reported, refused))
    XCTAssertTrue(phone.unsaved)
    XCTAssertNil(phone.answer)
    XCTAssertNotNil(phone.retryID)
    return refused
  }

  func testRetryOnlySendsOneStopAndWaitsForItsOwnReceipt() throws {
    let refused = try refuseStop()
    let ticket = try XCTUnwrap(phone.retryID)
    XCTAssertTrue(phone.retryStop(ticket, registration: "P"))
    XCTAssertFalse(phone.retryStop(ticket, registration: "P"))
    let sent = try XCTUnwrap(poll(.decline, refused))
    XCTAssertEqual(sent.choice, .decline)
    XCTAssertNotEqual(sent.id, refused.id)
    XCTAssertNil(phone.outbound(registration: "P"))
    XCTAssertNil(poll(.decline, refused))
    XCTAssertTrue(phone.unsaved)
    XCTAssertTrue(try XCTUnwrap(phone.problem).contains("hasn’t confirmed"))
    XCTAssertNil(poll(.decline, .init(id: sent.id, saved: true)))
    XCTAssertNil(phone.problem)
    XCTAssertNil(phone.retryID)
    XCTAssertFalse(phone.unsaved)
  }

  func testAnExplicitRetryAfterALostReceiptKeepsTheSameAnswer() throws {
    let refused = try refuseStop()
    XCTAssertTrue(phone.retryStop(try XCTUnwrap(phone.retryID), registration: "P"))
    let sent = try XCTUnwrap(poll(.decline, refused))
    XCTAssertNil(poll(.decline))
    let retry = try XCTUnwrap(phone.retryID)
    XCTAssertTrue(phone.retryStop(retry, registration: "P"))
    XCTAssertEqual(poll(.decline), sent)
    XCTAssertNil(poll(.decline, .init(id: sent.id, saved: false)))
    XCTAssertTrue(phone.retryStop(try XCTUnwrap(phone.retryID), registration: "P"))
    let next = try XCTUnwrap(poll(.decline, .init(id: sent.id, saved: false)))
    XCTAssertNotEqual(next.id, sent.id)
    XCTAssertEqual(next.choice, .decline)
    XCTAssertNil(poll(.decline, .init(id: next.id, saved: true)))
    XCTAssertFalse(phone.unsaved)
  }

  func testFailedEnableDoesNotCreateAStopOrReplayAnEnable() throws {
    for value in [PhoneSharing.notAsked, .decline] {
      XCTAssertNil(poll(value))
      XCTAssertTrue(phone.choose(.receive, registration: "P"))
      XCTAssertFalse(phone.choose(.receive, registration: "P"))
      let first = try XCTUnwrap(poll(value))
      XCTAssertEqual(poll(value), first)
      let failed = SharingReceipt(id: first.id, saved: false)
      XCTAssertNil(poll(value, failed))
      XCTAssertNil(poll(value, failed))
      XCTAssertFalse(try XCTUnwrap(phone.current).sends)
      XCTAssertNil(phone.retryID)
      XCTAssertTrue(try XCTUnwrap(phone.problem).contains("to receive"))
      XCTAssertNil(poll(value, failed, continuous: false))
    }
  }

  func testNoAutomaticRetryOnDismissalDisconnectOrAChangedChoice() throws {
    for interruption in 0...3 {
      phone = PhoneSharingRetry()
      let failed = try refuseStop()
      let id = try XCTUnwrap(phone.retryID)
      XCTAssertTrue(phone.retryStop(id, registration: "P"))
      switch interruption {
      case 0: phone.dismiss()
      case 1: phone.disconnect()
      case 2: XCTAssertNil(poll(.receive, failed))
      default: XCTAssertNil(poll(.decline, failed, continuous: false))
      }
      XCTAssertNil(poll(.decline, failed))
      XCTAssertFalse(phone.retryStop(id, registration: "P"))
      XCTAssertNotNil(phone.retryID)
    }
  }

  func testAConnectionBreakDoesNotLoseALateReceipt() throws {
    let failed = try refuseStop()
    XCTAssertTrue(phone.retryStop(try XCTUnwrap(phone.retryID), registration: "P"))
    let sent = try XCTUnwrap(poll(.decline, failed))
    phone.disconnect()
    XCTAssertTrue(phone.unsaved)
    XCTAssertNil(poll(.decline, .init(id: sent.id, saved: true), continuous: false))
    XCTAssertNil(phone.retryID)
    XCTAssertFalse(phone.unsaved)
  }

  func testAChangedRegistrationOrMissingSettingClearsRetry() throws {
    let failed = try refuseStop()
    let id = try XCTUnwrap(phone.retryID)
    XCTAssertFalse(phone.retryStop(id, registration: "Q"))
    XCTAssertTrue(phone.retryStop(id, registration: "P"))
    XCTAssertNil(poll(.decline, failed, tag: "Q"))
    XCTAssertNil(phone.retryID)
    XCTAssertNil(phone.problem)
    XCTAssertNil(poll(.decline, failed))
    XCTAssertFalse(phone.retryStop(id, registration: "P"))
    XCTAssertTrue(phone.choose(.receive, registration: "P"))
    XCTAssertNil(poll(nil))
    XCTAssertNil(phone.current)
    XCTAssertNil(phone.answer)
    XCTAssertFalse(phone.choose(.receive, registration: "P"))
  }

  func testOlderMacCanStillBeOnWhileTheNewMacStopsImmediately() throws {
    for report in [PhoneSharing.receive, .decline, .notAsked, .unreadable] {
      phone = PhoneSharingRetry()
      let failed = try refuseStop(report)
      let notice = try XCTUnwrap(phone.problem)
      XCTAssertEqual(notice.contains("are on"), report == .receive)
      XCTAssertEqual(notice.contains("may resume"), report == .decline)
      XCTAssertEqual(phone.current, report)
      XCTAssertTrue(phone.retryStop(try XCTUnwrap(phone.retryID), registration: "P"))
      XCTAssertEqual(poll(report, failed)?.choice, .decline)
    }
  }

  func testAStopWithoutItsReceiptIsUnconfirmedWhenTheMacChanges() throws {
    XCTAssertNil(poll(.receive))
    XCTAssertTrue(phone.choose(.decline, registration: "P"))
    let stop = try XCTUnwrap(poll(.receive))
    XCTAssertNil(poll(.decline))
    XCTAssertTrue(phone.unsaved)
    XCTAssertTrue(try XCTUnwrap(phone.problem).contains("hasn’t confirmed"))
    XCTAssertTrue(phone.retryStop(try XCTUnwrap(phone.retryID), registration: "P"))
    XCTAssertEqual(poll(.decline), stop)
    XCTAssertNil(poll(.decline, .init(id: stop.id, saved: true)))
    XCTAssertFalse(phone.unsaved)
  }

  func testRegistrationChangesJustBeforeDeliveryCancelTheRetry() throws {
    _ = try refuseStop()
    XCTAssertTrue(phone.retryStop(try XCTUnwrap(phone.retryID), registration: "P"))
    XCTAssertNil(phone.outbound(registration: "Q"))
    XCTAssertNil(phone.outbound(registration: "P"))
    XCTAssertNil(phone.retryID)
  }

  func testAnUnrelatedReceiptAndChangedValueDoNotAcknowledgeAnOrdinaryAnswer() throws {
    XCTAssertNil(poll(.notAsked))
    XCTAssertTrue(phone.choose(.receive, registration: "P"))
    let first = try XCTUnwrap(poll(.notAsked))
    XCTAssertEqual(poll(.receive, .init(id: UUID(), saved: true)), first)
    XCTAssertEqual(poll(.decline), first)
    XCTAssertNil(poll(.decline, .init(id: first.id, saved: true)))
    XCTAssertEqual(phone.current, .decline)
    XCTAssertFalse(phone.unsaved)
  }
}
