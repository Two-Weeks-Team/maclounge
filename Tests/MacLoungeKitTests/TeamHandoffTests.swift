import XCTest
@testable import MacLoungeKit

final class TeamHandoffTests: XCTestCase {
  private let packet = #"""
    {"case_id":"due-01","epoch":1,"goal":"review_scoped_change",
    "refs":[{"case_id":"due-01","source_id":"notice","revision":2,"digest":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","expires_at":80}],
    "restrictions":["no_inherited_approval","no_repeat_execution"],
    "open_items":["review_required","await_independent_readback","await_cost_settlement"],
    "execution_id":"once"}
    """#

  private func offer(viewer: String = "next", session: String = "phone",
                     state: String = "offered", work: String = "confirmed") throws -> TeamHandoff {
    let json = """
      {"packet":\(packet),"offer":"offer1","viewer":"\(viewer)","session":"\(session)",
      "recipient":"next","validFrom":10,"validUntil":90,"state":"\(state)",
      "current":[{"id":"once","target":"\(work)","cost":"unreported"}]}
      """
    return try JSONDecoder().decode(TeamHandoff.self, from: Data(json.utf8))
  }

  func testHandoffPreview() throws {
    let latest = try offer()
    let card = try XCTUnwrap(latest.preview(at: 10))
    XCTAssertTrue(card.canRespond)
    XCTAssertEqual(card.items, ["review_required", "await_independent_readback", "await_cost_settlement"])
    XCTAssertEqual(card.work?.target, .confirmed)
    XCTAssertEqual(card.work?.cost, .unreported)
    XCTAssertNil(try offer(viewer: "old").preview(at: 12))
    XCTAssertNil(latest.preview(at: 9))
    XCTAssertNil(latest.preview(at: 80))
    XCTAssertNil(try offer(session: "mac").response(.accept, to: card, at: 12))
    XCTAssertNil(try offer(work: "inFlight").response(.accept, to: card, at: 12))
    XCTAssertNil(latest.response(.accept, to: card, at: 80))
    XCTAssertEqual(latest.response(.accept, to: card, at: 12), .accept)
    XCTAssertEqual(latest.response(.decline, to: card, at: 12), .decline)
    let declined = try offer(state: "declined")
    XCTAssertNil(declined.response(.accept, to: card, at: 12))
    XCTAssertNil(declined.preview(at: 12))
    let accepted = try offer(state: "accepted")
    XCTAssertFalse(try XCTUnwrap(accepted.preview(at: 12)).canRespond)
    XCTAssertNil(accepted.response(.accept, to: card, at: 12))
  }

  #if DEBUG && canImport(SwiftUI)
  @MainActor
  func testHandoffSampleRejectsDuplicateKeys() async throws {
    let json = """
      {"packet":\(packet),"offer":"offer1","viewer":"next","session":"phone","now":20,
      "recipient":"next","validFrom":10,"validUntil":90,"state":"offered",
      "current":[{"id":"once","target":"confirmed","cost":"unreported"}]}
      """
    func sample(_ text: String) -> TeamHandoff? {
      HandoffPreview(json: text).projection
    }
    // packet and its reference both have case_id. Quoted punctuation is data.
    XCTAssertEqual(sample(json), try offer())
    let siblings = #""extra":[{"key":"\":{}"},{"key":"value"}],"packet""#
    XCTAssertEqual(sample(json.replacingOccurrences(of: #""packet""#, with: siblings)), try offer())
    for (key, other) in [
      (#""state":"offered""#, #""state":"accepted""#),
      (#""now":20"#, #""n\u006fw":95"#),
      (#""revision":2"#, #""revision":1"#),
      (#""revision":2"#, #""revis\u0069on" : 1"#),
      (#""id":"once""#, #""id":"twice""#),
    ] {
      XCTAssertNil(sample(json.replacingOccurrences(of: key, with: key + "," + other)), key)
    }
  }

  @MainActor
  func testHandoffSampleRequiresPacketFields() async throws {
    let idle = packet.replacingOccurrences(
      of: #","await_independent_readback","await_cost_settlement""#, with: ""
    ).replacingOccurrences(of: #""once""#, with: "null")
    func sample(_ raw: String) -> TeamHandoff.Card? {
      let json = """
        {"packet":\(raw),"offer":"offer1","viewer":"next","session":"phone","now":20,
        "recipient":"next","validFrom":10,"validUntil":90,"state":"offered","current":[]}
        """
      return HandoffPreview(json: json).projection?.preview(at: 20)
    }
    XCTAssertTrue(try XCTUnwrap(sample(idle)).canRespond)
    var missing = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(idle.utf8)) as? [String: Any])
    XCTAssertTrue(missing.removeValue(forKey: "execution_id") is NSNull)
    XCTAssertNil(sample(String(decoding: try JSONSerialization.data(withJSONObject: missing), as: UTF8.self)))
    XCTAssertNil(sample(idle.replacingOccurrences(of: #""epoch""#, with: #""extra":1,"epoch""#)))
    XCTAssertNil(sample(idle.replacingOccurrences(of: #""revision""#, with: #""extra":1,"revision""#)))
  }
  #endif

  func testHandoffBindings() throws {
    let original = try offer()
    let card = try XCTUnwrap(original.preview(at: 20))
    let work = try XCTUnwrap(card.work)
    func changed(_ jobs: [TeamHandoff.Work], id: String = "offer1") -> TeamHandoff {
      TeamHandoff(packet: original.packet, offer: id, viewer: "next", session: "phone",
                  recipient: "next", validFrom: 10, validUntil: 90, state: .offered, current: jobs)
    }
    XCTAssertNil(changed([]).preview(at: 20))
    XCTAssertNil(changed([work, work]).preview(at: 20))
    XCTAssertNil(changed([.init(id: "other", target: .confirmed, cost: .settled)]).preview(at: 20))
    XCTAssertNil(changed([work], id: "replacement").response(.accept, to: card, at: 20))
    let costOnly = packet.replacingOccurrences(of: #""await_independent_readback","#, with: "")
    let readOnly = packet.replacingOccurrences(of: #","await_cost_settlement""#, with: "")
    let empty = readOnly.replacingOccurrences(of: #","await_independent_readback""#, with: "")
    for (raw, valid) in [(costOnly, true), (readOnly, true), (empty, false),
                         (empty.replacingOccurrences(of: #""once""#, with: "null"), true),
                         (packet.replacingOccurrences(of: "no_repeat_execution", with: "repeat"), false)] {
      let value = try JSONDecoder().decode(TeamHandoff.Packet.self, from: Data(raw.utf8))
      XCTAssertEqual(value.valid(at: 20), valid)
    }
  }
}
