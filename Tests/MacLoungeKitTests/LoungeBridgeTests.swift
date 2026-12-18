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

extension LoungeBridgeTests {
  func testPhoneCannotApproveFlowProposals() {
    func card(_ kind: String) -> LoungeCard { LoungeCard(id: kind, kind: kind, title: kind, digest: "d") }
    XCTAssertEqual(card("approval_request").phoneChoices, ["approve", "reject"])
    XCTAssertEqual(card("receipt").phoneChoices, ["cancel"])
    // A flow change needs the Mac comparison view, so the phone only shows it.
    XCTAssertEqual(card("proposal").phoneChoices, [])
    XCTAssertEqual(card("card").phoneChoices, [])
  }

  func testAReceiptInItsUndoWindowOffersAChangeOnlyWithItsWording() throws {
    var receipt = try XCTUnwrap(LoungeCard.receipt(id: "r", state: "pending_undo", undoUntil: "2026-12-16T00:00:10.000Z"))
    XCTAssertEqual(receipt.phoneChoices, ["cancel"])
    receipt.request = "q"
    receipt.wording = ["to": "a@x.invalid", "subject": "s", "body": "b"]
    XCTAssertEqual(receipt.phoneChoices, ["cancel", "amend"])
    let reply = LoungeReply(card: receipt, choice: "amend", edited: ["body": "c"])
    let back = try JSONDecoder().decode(LoungeReply.self, from: JSONEncoder().encode(reply))
    XCTAssertEqual(back.edited, ["body": "c"])
    XCTAssertEqual(try JSONDecoder().decode(LoungeCard.self, from: JSONEncoder().encode(receipt)).wording?["body"], "b")
  }

  func testEditsStayWithTheirOwnReceiptAndOnlyRealChangesCount() throws {
    func receipt(_ id: String, _ body: String) throws -> LoungeCard {
      var card = try XCTUnwrap(LoungeCard.receipt(id: id, state: "pending_undo", undoUntil: "2026-12-16T00:00:10.000Z"))
      card.request = "q-" + id
      card.wording = ["to": id + "@x.invalid", "subject": "s", "body": body]
      return card
    }
    let a = try receipt("a", "Print"), b = try receipt("b", "Different")
    var edits = LoungeEdits()
    edits.set("9Print", "body", in: a)
    XCTAssertEqual(edits.changes(in: a), ["body": "9Print"])
    // Another receipt shows its own wording and offers no change.
    XCTAssertEqual(edits.value("body", in: b), "Different")
    XCTAssertTrue(edits.changes(in: b).isEmpty)
    // The same card coming again keeps what was typed.
    XCTAssertEqual(edits.value("body", in: try receipt("a", "Print")), "9Print")
    // Put back as it was: nothing to send, so the phone is not left waiting on an answer that never comes.
    edits.set("Print", "body", in: a)
    XCTAssertTrue(edits.changes(in: a).isEmpty)
    edits.set("x", "body", in: a)
    edits.keep(only: [b])
    XCTAssertEqual(edits.value("body", in: a), "Print")
    // The same id from a ledger that replaced the first starts from its own wording.
    edits.set("7Different", "body", in: b)
    var renewed = try receipt("b", "NewLedger")
    renewed.generation = "g2"
    XCTAssertEqual(edits.value("body", in: renewed), "NewLedger")
    XCTAssertTrue(edits.changes(in: renewed).isEmpty)
  }

  func testCardFieldsReadInEnglishInTheOrderOfAMail() {
    XCTAssertEqual(LoungeLabels.sorted(["body", "to", "subject", "expires_at"]), ["to", "subject", "body", "expires_at"])
    XCTAssertEqual(["to", "subject", "body"].map(LoungeLabels.name), ["To", "Subject", "Body"])
    XCTAssertEqual(LoungeLabels.name("Evidence"), "Evidence")
  }

  func testARecipientCardOffersAPickOnlyAmongSeveral() throws {
    let several = LoungeCard(id: "v", kind: "card", title: "t", candidates: ["a@x.invalid", "b@x.invalid"])
    XCTAssertEqual(several.phoneChoices, ["choose"])
    // No one, or one person, is not a choice: the card shows its question and no list.
    XCTAssertNil(LoungeCard(id: "v", kind: "card", title: "t", candidates: []).candidates)
    XCTAssertEqual(LoungeCard(id: "v", kind: "card", title: "t", candidates: ["a@x.invalid"]).phoneChoices, [])
    // The phone sends back the place in the list, and an earlier card without candidates still decodes.
    let reply = LoungeReply(card: several, choice: "choose", pick: 1)
    XCTAssertEqual(try JSONDecoder().decode(LoungeReply.self, from: JSONEncoder().encode(reply)).pick, 1)
    let old = try JSONDecoder().decode(
      LoungeCard.self, from: Data(#"{"id":"v","kind":"card","title":"t","digest":"","fields":{}}"#.utf8))
    XCTAssertNil(old.candidates)
    XCTAssertEqual(LoungeDecisions.decision(in: Data(#"{"id":"f","type":"choose_recipient","body":{"verdict_id":"v","index":1}}"#.utf8))?.card, "v")
  }

  func testStoppedRunsStayVisibleWithoutCancel() {
    let waiting = LoungeCard.receipt(id: "r", state: "pending_undo", undoUntil: "2026-12-16T00:00:10.000Z")
    XCTAssertEqual(waiting?.phoneChoices, ["cancel"])
    XCTAssertEqual(waiting?.fields["undo_until"], "2026-12-16T00:00:10.000Z")
    let revised = LoungeCard.receipt(id: "r", state: "blocked", reason: "revised")
    XCTAssertEqual(revised?.title, "The content changed. Execution stopped.")
    XCTAssertEqual(revised?.phoneChoices, [])
    XCTAssertEqual(LoungeCard.receipt(id: "r", state: "blocked", reason: "duplicate")?.title, "Already completed. No duplicate action was taken.")
    XCTAssertEqual(LoungeCard.receipt(id: "r", state: "unknown")?.phoneChoices, [])
    for done in ["done", "cancelled", "failed", nil] {
      XCTAssertNil(LoungeCard.receipt(id: "r", state: done))
    }
  }

  func testMacAgentWorkKeepsTheCat() {
    typealias Phase = AgentUpdate.Phase
    for agent in [Phase.busy, .thinking, .review, .running] {
      var cat = CatPhaseMixer()
      XCTAssertEqual(cat.phase(agent: agent, lounge: .done), agent)
      XCTAssertEqual(cat.phase(agent: agent, lounge: nil), agent)
    }
    for agent in [Phase.ready, .done, .failed] {
      var cat = CatPhaseMixer()
      XCTAssertEqual(cat.phase(agent: agent, lounge: .review), .review)
      XCTAssertEqual(cat.phase(agent: agent, lounge: nil), agent)
    }
  }
}

extension LoungeBridgeTests {
  func testAFinishedMacAgentRequestIsNotHiddenByAnOlderLoungeState() {
    var cat = CatPhaseMixer()
    XCTAssertEqual(cat.phase(agent: .ready, lounge: .done), .done)
    XCTAssertEqual(cat.phase(agent: .thinking, lounge: .done), .thinking, "Mac Agent work keeps the cat.")
    XCTAssertEqual(cat.phase(agent: .done, lounge: .done), .done)
    XCTAssertEqual(cat.phase(agent: .failed, lounge: .thinking), .failed, "Both changed: the agent's own result shows.")
    XCTAssertEqual(cat.phase(agent: .failed, lounge: .thinking), .failed, "It stays until something else changes.")
    XCTAssertEqual(cat.phase(agent: .failed, lounge: .done), .done, "A newer lounge state takes its turn.")
    XCTAssertEqual(cat.phase(agent: .done, lounge: .done), .done)
    XCTAssertEqual(cat.phase(agent: .done, lounge: .review), .review, "A decision waiting for the user wins.")
    XCTAssertEqual(cat.phase(agent: .failed, lounge: .review), .review)
    XCTAssertEqual(cat.phase(agent: .failed, lounge: nil), .failed)
    XCTAssertEqual(cat.phase(agent: .ready, lounge: .thinking), .thinking)
  }

  func testAXSummaryOnlyCountsPermittedWindows() {
    struct Window {
      let secure: Bool
      let title: String
      let url: String
    }
    var collector = LoungeAXCollector()
    let hidden = Window(secure: true, title: "Private", url: "https://example.invalid/hidden")
    let publicPage = Window(secure: false, title: "Example", url: "https://example.invalid/news")
    var reads: [String] = []
    func sample(_ allowed: Bool, _ window: Window, _ seconds: Int) -> DwellCollector.Page? {
      collector.sample(app: allowed ? "Safari" : "Disallowed", allowed: allowed, seconds: seconds) {
        if !allowed { XCTFail("Access to disallowed tree") }
        return window.secure
      } readPage: {
        reads.append(window.title)
        return (window.title, window.url)
      }
    }
    XCTAssertNil(sample(false, publicPage, 300))
    XCTAssertNil(sample(true, hidden, 180))
    XCTAssertNil(sample(true, publicPage, 119))
    XCTAssertNil(collector.takeSummary())
    XCTAssertEqual(sample(true, publicPage, 1)?.seconds, 120)
    XCTAssertEqual(collector.takeSummary(), ["Safari": 120])
    XCTAssertNil(collector.takeSummary())
    XCTAssertEqual(reads, ["Example", "Example"])
    XCTAssertEqual(collector.dwell.droppedApps, 1)
    XCTAssertEqual(collector.dwell.droppedFields, 1)
    XCTAssertNil(sample(false, publicPage, 600))
    XCTAssertNil(collector.takeSummary())
  }

  func testARefusedDecisionLeavesANoticeWithNoChoice() {
    let card = LoungeCard(id: "r1", kind: "approval_request", title: "답장 보내기", digest: "d")
    let notice = LoungeCard.refused(id: card.id)
    XCTAssertEqual(notice.id, card.id)
    XCTAssertNotEqual(notice, card, "the phone sees a new card and drops the reply it was holding")
    XCTAssertEqual(notice.phoneChoices, [])
    XCTAssertNotNil(notice.fields["Reason"])
  }

  func testPendingSpoolIsReadWithoutCreatingAnything() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let file = folder.appending(path: "spool.ndjson")
    XCTAssertFalse(LoungeSpool.hasPending(at: file))
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "checking made nothing")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: file)
    XCTAssertFalse(LoungeSpool.hasPending(at: file))
    try Data("{}\n".utf8).write(to: file)
    XCTAssertTrue(LoungeSpool.hasPending(at: file))
    try FileManager.default.removeItem(at: folder)
  }

  func testARefusalAfterARestartStillFindsItsCardAndNoOther() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "decided.json")
    var first = LoungeDecisions(file: file)
    first.record(frame: "f1", card: "r1")
    first.record(frame: "f2", card: "r2")
    // r2 was decided and settled; r1's frame was confirmed and left the spool. Then the app quits.
    first.forget(card: "r2")
    var again = LoungeDecisions(file: file)
    XCTAssertNil(again.card(for: "f2"), "a settled decision never turns into a notice")
    XCTAssertEqual(again.take("f1"), "r1")
    var third = LoungeDecisions(file: file)
    XCTAssertNil(third.take("f1"), "the frame is looked up once")
    XCTAssertTrue(third.isRefused("r1"), "but the card stays refused on every later run")
    XCTAssertFalse(third.isRefused("r2"))
    XCTAssertTrue(LoungeDecisions(file: file).isRefused("r1"))
    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
    XCTAssertEqual((attrs[.posixPermissions] as? Int).map { $0 & 0o777 }, 0o600)
  }

  func testASpooledFrameNamesTheCardItDecides() throws {
    let frame = try JSONSerialization.data(withJSONObject: [
      "id": "f9", "type": "approval_decision", "body": ["request_id": "r9", "type": "approve"],
    ])
    let found = LoungeDecisions.decision(in: frame)
    XCTAssertEqual(found?.frame, "f9")
    XCTAssertEqual(found?.card, "r9")
    let event = try JSONSerialization.data(withJSONObject: ["id": "e1", "type": "event", "body": [:]])
    XCTAssertNil(LoungeDecisions.decision(in: event))
  }
}

extension LoungeBridgeTests {
  func testAPhoneRunHeldForWantOfConfirmationSaysSoOnBothDevices() throws {
    let card = try XCTUnwrap(LoungeCard.receipt(id: "r1", state: "blocked", reason: "phone_unconfirmed"))
    XCTAssertEqual(card.kind, "notice")
    XCTAssertTrue(card.title.contains("iPhone confirmation"))
    XCTAssertEqual(card.phoneChoices, [])
    // A confirmation request travels with the poll and reads back; an older phone ignores the field.
    let metrics = Metrics(cpuPercent: 1, memoryUsed: 1, memoryTotal: 2, diskFree: nil)
    let ask = LoungeConfirm(requestID: "q", receiptID: "r1", nonce: "n")
    let poll = try JSONDecoder().decode(
      MacPoll.self, from: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil, loungeConfirm: ask)))
    XCTAssertEqual(poll.loungeConfirm, ask)
    let status = try JSONDecoder().decode(
      PhoneStatus.self, from: JSONEncoder().encode(PhoneStatus(action: nil, loungeConfirmed: "n")))
    XCTAssertEqual(status.loungeConfirmed, "n")
  }

  func testAReplyFromAnEarlierPhoneAppIsNamedNotTaken() throws {
    var card = LoungeCard(id: "r1", kind: "approval_request", title: "회신", digest: "d1")
    card.generation = "A"
    // What an earlier phone app sends: the same reply without a generation.
    let earlier = try JSONDecoder().decode(
      LoungeReply.self, from: Data(#"{"id":"r1","digest":"d1","choice":"approve"}"#.utf8))
    XCTAssertFalse(earlier.answers(card))
    XCTAssertTrue(earlier.fromEarlierApp(card), "the Mac says why instead of dropping it silently")
    XCTAssertFalse(LoungeReply(card: card, choice: "approve").fromEarlierApp(card))
    var other = LoungeCard(id: "r1", kind: "approval_request", title: "회신", digest: "d2")
    other.generation = "A"
    XCTAssertFalse(earlier.fromEarlierApp(other))
  }

  func testAPhoneReplyAnswersOnlyTheCardOfItsOwnGeneration() {
    var earlier = LoungeCard(id: "r1", kind: "approval_request", title: "회신", digest: "d1")
    earlier.generation = "A"
    var again = earlier
    again.generation = "B"
    let reply = LoungeReply(card: earlier, choice: "approve")
    XCTAssertTrue(reply.answers(earlier))
    XCTAssertFalse(reply.answers(again), "the new ledger asked the same thing again; this reply was for the earlier card")
    let decoded = try? JSONDecoder().decode(LoungeReply.self, from: JSONEncoder().encode(reply))
    XCTAssertEqual(decoded?.generation, "A")
  }

  func testAFrameRefusedForAnEarlierLedgerLeavesItsCardUsable() {
    var decisions = LoungeDecisions(file: nil)
    decisions.record(frame: "f1", card: "r1")
    decisions.drop("f1")
    XCTAssertNil(decisions.card(for: "f1"))
    XCTAssertFalse(decisions.isRefused("r1"), "the new ledger may ask again, and that card keeps its choices")
  }
}
