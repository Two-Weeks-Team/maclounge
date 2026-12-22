import CryptoKit
import XCTest

@testable import MacLoungeKit

final class TeamCaseTests: XCTestCase {
  private typealias Object = [String: Any]

  private func fixture() throws -> [String: [Object]] {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("lounge/fixtures/team/team-v1.json")
    let data = try Data(contentsOf: url)
    XCTAssertEqual(
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
      "7f595cd133aabdf9b0ae8f5c6553893ff71d26ddde7da765e9745799168ebffc")
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [Object]])
  }

  private func encode(_ object: Object) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
  }

  func testWireCompatibility() throws {
    let cases = try fixture()
    let valid = try XCTUnwrap(cases["valid"])
    let invalid = try XCTUnwrap(cases["invalid"])
    XCTAssertEqual(valid.count, 3)
    XCTAssertEqual(invalid.count, 5)
    for item in valid {
      let message = try TeamCase.decode(encode(item))
      XCTAssertEqual(message.revision, 2)
      XCTAssertEqual(message.caseID, "due-01")
      XCTAssertFalse(message.canExecute)
    }
    for item in invalid {
      let data = try encode(item)
      XCTAssertThrowsError(try TeamCase.decode(data))
      XCTAssertEqual(TeamCase.preview(data), .held)
    }
  }

  func testUTCSeconds() throws {
    var item = try XCTUnwrap(fixture()["valid"]?.first)
    let dates: [(String, Bool)] = [
      ("0000-01-01T00:00:00Z", false),
      ("0001-01-01T00:00:00Z", true),
      ("1500-02-29T00:00:00Z", false),
      ("1582-10-10T00:00:00Z", true),
      ("1900-02-29T00:00:00Z", false),
      ("2000-02-29T00:00:00Z", true),
      ("2026-02-29T00:00:00Z", false),
      ("2026-02-30T00:00:00Z", false),
      ("2026-04-30T00:00:00Z", true),
      ("2026-04-31T00:00:00Z", false),
      ("2026-13-01T00:00:00Z", false),
      ("2028-02-29T00:00:00Z", true),
      ("2100-02-29T00:00:00Z", false),
      ("9999-12-31T00:00:00Z", true),
      ("2026-12-27T24:00:00Z", false),
      ("2026-12-27T00:60:00Z", false),
      ("2026-12-27T00:00:60Z", false),
      ("2026-12-27T00:00:00Z", true),
    ]
    for (time, expected) in dates {
      item["expires_at"] = time
      let data = try encode(item)
      XCTAssertEqual((try? TeamCase.decode(data)) != nil, expected, time)
    }
    item["expires_at"] = "9999-12-31T23:59:59Z"
    XCTAssertNoThrow(try TeamCase.decode(encode(item)))
  }

  func testClosedEnvelope() throws {
    let first = try XCTUnwrap(fixture()["valid"]?.first)
    for key in first.keys {
      var incomplete = first
      incomplete.removeValue(forKey: key)
      XCTAssertThrowsError(try TeamCase.decode(encode(incomplete)), key)
    }
    let text = String(decoding: try encode(first), as: UTF8.self)
    for key in ["revision", "assignment_epoch"] {
      let token = "\"\(key)\":\(first[key]!)"
      for value in ["1.0", "2e0", "0", "-1", "01", "true", "\"2\"", "9223372036854775808"] {
        let changed = text.replacingOccurrences(of: token, with: "\"\(key)\":\(value)")
        XCTAssertThrowsError(try TeamCase.decode(Data(changed.utf8)), value)
      }
    }
    for extra in [
      #""action":"prepare""#, #""\u0061ction":"prepare""#, #""decision":null"#,
      #""revision":2"#, #""other":1"#,
    ] {
      XCTAssertThrowsError(try TeamCase.decode(Data(("{\(extra)," + text.dropFirst()).utf8)))
    }
    for (key, value) in [
      ("device_id", "/"), ("project_id", "_bad"), ("actor_id", "x\n"), ("case_id", ""),
      ("role_id", "admin"), ("room_id", String(repeating: "A", count: 129)),
      ("source_digest", String(repeating: "F", count: 64)), ("draft_digest", "abc"),
      ("target_id", "other"), ("expires_at", "2026-12-27T00:00:00+00:00"),
      ("decision", "approve"), ("action", "decide"),
    ] {
      var changed = first
      changed[key] = value
      XCTAssertThrowsError(try TeamCase.decode(encode(changed)), key)
    }
    var decision = try XCTUnwrap(fixture()["valid"]?[1])
    for role in ["researcher", "reviewer", "observer", "executor"] {
      decision["role_id"] = role
      XCTAssertThrowsError(try TeamCase.decode(encode(decision)))
    }
  }

  func testOperationDevices() throws {
    let valid = try XCTUnwrap(fixture()["valid"])
    func message(_ i: Int, _ id: String, _ device: String, _ changes: Object = [:]) throws
      -> TeamCase
    {
      var body = valid[i]
      body["request_id"] = id
      body["device_id"] = device
      return try TeamCase.decode(encode(body.merging(changes) { _, new in new }))
    }
    var trace = TeamCase.Trace()
    let prepare = try message(0, "p", "mac")
    let decision = try message(1, "d", "phone")
    XCTAssertFalse(trace.observe(decision))
    XCTAssertTrue(trace.observe(prepare))
    XCTAssertFalse(try trace.observe(message(0, "p2", "phone")))
    XCTAssertFalse(try trace.observe(message(1, "p", "other")))
    XCTAssertFalse(try trace.observe(message(1, "q", "other", ["revision": 1])))
    XCTAssertTrue(trace.observe(decision))
    XCTAssertTrue(trace.observe(decision))
    XCTAssertFalse(try trace.observe(message(1, "d", "phone", ["decision": "reject"])))
    XCTAssertFalse(try trace.observe(message(1, "r", "mac", ["decision": "revoke"])))
    XCTAssertTrue(try trace.observe(message(1, "r", "phone", ["decision": "revoke"])))
    XCTAssertTrue(try trace.observe(message(2, "s", "mac")))
    XCTAssertTrue(try trace.observe(message(2, "c", "phone", ["action": "cancel"])))
    XCTAssertFalse(try trace.observe(message(2, "t", "other")))
  }
}
