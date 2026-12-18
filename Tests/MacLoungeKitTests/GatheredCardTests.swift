import Foundation
import XCTest
@testable import MacLoungeKit

/// Cards that gather several kept questions, as the lounge sends them (lounge/tests/fixtures/gathered_cards.json, made
/// by the lounge's own release and focus summary): the Mac shows each question with its evidence, and the phone gets
/// every one of them, whole when it fits the link and otherwise as a short line pointing to the Mac.
final class GatheredCardTests: XCTestCase {
  static var fixture: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("lounge/tests/fixtures/gathered_cards.json")
  }

  /// The Mac's reading of a card frame (BridgeClient), for the fields this test is about.
  func read(_ b: [String: Any]) -> LoungeCard {
    var fields: [String: String] = [:]
    for key in ["one_line", "question", "rationale"] { fields[key] = b[key] as? String }
    fields["Evidence"] = (b["evidence"] as? [[String: Any]])?.compactMap { $0["label"] as? String }
      .joined(separator: ", ")
    if let items = b["items"] as? [[String: Any]] { fields.merge(LoungeCard.itemFields(items)) { $1 } }
    var card = LoungeCard(id: b["id"] as? String ?? "", kind: "card", title: b["title"] as? String ?? "card",
                          digest: b["digest"] as? String ?? "", fields: fields.filter { !$0.value.isEmpty })
    card.generation = "g1"
    return card
  }

  func testEveryKeptQuestionShowsOnTheMacAndThePhoneNeverLosesTheCard() throws {
    let frames = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixture)) as! [String: [String: Any]]
    for (name, frame) in frames.sorted(by: { $0.key < $1.key }) {
      let card = read(frame)
      let items = frame["items"] as? [[String: Any]] ?? []
      // Each gathered question is on the Mac with its own question and evidence.
      XCTAssertEqual(card.fields.keys.filter { $0.hasSuffix(" Question") }.count, items.count, name)
      XCTAssertEqual(card.fields.keys.filter { $0.hasSuffix(" Evidence") }.count, items.count, name)
      for (n, item) in items.enumerated() {
        XCTAssertEqual(card.fields[String(format: "%02d Question", n + 1)], item["question"] as? String, name)
        XCTAssertEqual(card.fields[String(format: "%02d Title", n + 1)], item["title"] as? String, name)
      }
      // The phone always gets the card: whole when it fits, else its title and a line pointing to the Mac.
      let phone = try XCTUnwrap(card.forPhone(), name)
      XCTAssertLessThanOrEqual(try JSONEncoder().encode(phone).count, LoungeCard.phoneLimit, name)
      XCTAssertEqual([phone.id, phone.kind, phone.digest, phone.generation], [card.id, card.kind, card.digest, "g1"])
      if try JSONEncoder().encode(card).count > LoungeCard.phoneLimit {
        XCTAssertEqual(phone.fields, ["one_line": "Review each question, source and draft on your Mac."], name)
        XCTAssertEqual(phone.title, card.title, name)
      } else {
        XCTAssertEqual(phone, card, name)
      }
    }
    XCTAssertEqual(Set(frames.keys), ["1", "2", "32", "focus"])
  }

  func testManyQuestionsKeepTheirOrderAndTheTitleCarriesTheCount() throws {
    for count in [9, 10, 99, 100, 101, 120] {
      let items: [[String: Any]] = (1...count).map { ["title": "질문 \($0)", "question": "확인할까요 \($0)?"] }
      let fields = LoungeCard.itemFields(items)
      let order = LoungeLabels.sorted(fields.keys).filter { $0.hasSuffix(" Question") }
      XCTAssertEqual(order.map { fields[$0]! }, (1...count).map { "확인할까요 \($0)?" }, "\(count)")
      let card = LoungeCard(id: "digest-\(count)", kind: "card", title: "미결 \(count)건을 모아 알려드려요", fields: fields)
      let phone = try XCTUnwrap(card.forPhone())
      XCTAssertEqual(phone.title, "미결 \(count)건을 모아 알려드려요")
      if phone != card { XCTAssertEqual(phone.fields, ["one_line": "Review each question, source and draft on your Mac."]) }
    }
  }

  func testACardWithADecisionIsNeverShortenedForThePhone() {
    let long = String(repeating: "본문 ", count: 600)
    let card = LoungeCard(id: "r1", kind: "approval_request", title: "메일 초안", digest: "d1", fields: ["body": long])
    XCTAssertNil(card.forPhone(), "the whole wording is seen on the Mac before anyone approves")
    let short = LoungeCard(id: "r2", kind: "approval_request", title: "메일 초안", digest: "d2", fields: ["body": "짧은 본문"])
    XCTAssertEqual(short.forPhone(), short)
  }
}
