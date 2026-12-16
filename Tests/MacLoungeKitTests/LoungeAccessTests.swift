import Foundation
import XCTest

@testable import MacLoungeKit

final class LoungeAccessTests: XCTestCase {
  func testThePhoneGetsWhatHeldItemsWaitOnAndAnEarlierMacSendsNothing() throws {
    let metrics = Metrics(cpuPercent: 1, memoryUsed: 1, memoryTotal: 2, diskFree: nil)
    let notices = ["메일 읽기 권한이 없어 읽지 않았습니다."]
    let poll = try JSONDecoder().decode(
      MacPoll.self, from: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil, loungeAccess: notices)))
    XCTAssertEqual(poll.loungeAccess, notices)
    let earlier = try JSONDecoder().decode(
      MacPoll.self, from: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil)))
    XCTAssertNil(earlier.loungeAccess)
  }
}
