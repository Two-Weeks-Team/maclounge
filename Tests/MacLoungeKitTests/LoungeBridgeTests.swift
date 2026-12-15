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
