import XCTest

@testable import MacLoungeKit

final class LoungeBridgeTests: XCTestCase {
  func testContract() throws {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
        "lounge/fixtures/golden")
    let urls = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "json" }
    XCTAssertGreaterThanOrEqual(urls.count, 16)
    for url in urls {
      let row = try Data(contentsOf: url)
      let encoded = try JSONEncoder().encode(JSONDecoder().decode(LoungeValue.self, from: row))
      XCTAssertEqual(
        try JSONSerialization.jsonObject(with: row) as? NSDictionary,
        try JSONSerialization.jsonObject(with: encoded) as? NSDictionary)
    }
  }

  func testDwellAndPrivacy() {
    var collector = DwellCollector()
    XCTAssertNil(
      collector.observe(
        app: "other", allowed: false, secure: false, title: "hidden", url: nil, seconds: 200))
    XCTAssertNil(
      collector.observe(
        app: "Safari", allowed: true, secure: true, title: "private",
        url: "https://example.invalid", seconds: 200))
    XCTAssertNil(
      collector.observe(
        app: "Safari", allowed: true, secure: false, title: "ok", url: "https://example.invalid",
        seconds: 119))
    XCTAssertEqual(
      collector.observe(
        app: "Safari", allowed: true, secure: false, title: "ok", url: "https://example.invalid",
        seconds: 1)?.seconds, 120)
    XCTAssertEqual(collector.droppedApps, 1)
    XCTAssertEqual(collector.droppedFields, 1)
  }
}

extension LoungeBridgeTests {
  func testOfflineTitleAndPhoneScope() throws {
    let title = LoungePrivacy.scrub("a@example.invalid sk-synthetic 010-1234-5678")
    XCTAssertFalse(title.contains("@"))
    XCTAssertFalse(title.contains("synthetic"))
    XCTAssertFalse(title.contains("1234"))
    let card = LoungeCard(
      id: "example", kind: "approval_request", title: "Meeting", digest: "abc",
      fields: ["subject": "follow up"])
    let reply = LoungeReply(card: card, choice: "approve")
    let status = PhoneStatus(action: nil, loungeReply: reply)
    let encoded = try JSONEncoder().encode(status)
    XCTAssertEqual(try JSONDecoder().decode(PhoneStatus.self, from: encoded).loungeReply, reply)
    XCTAssertNil(try JSONDecoder().decode(PhoneStatus.self, from: Data("{}".utf8)).loungeReply)
  }
}
