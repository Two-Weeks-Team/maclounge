import XCTest

@testable import MacLoungeKit

final class TeamReceiptTests: XCTestCase {
  private func review() throws -> TeamReceipt {
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "lounge/fixtures/team/team-v1.json")
    let data = try Data(contentsOf: path)
    let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]])
    let first = try XCTUnwrap(fixture["valid"]?.first)
    var receipt = try TeamReceipt(prepare: JSONSerialization.data(withJSONObject: first),
                                  generation: "session", executor: "worker", observer: "audit")
    XCTAssertEqual(receipt.card.fields["State"], "held")
    receipt.receive(Data(#"{"status":"awaiting_decision","replay":false}"#.utf8))
    return receipt
  }

  func testOnlyTheWaitingCardCarriesItsDecisionDeadline() throws {
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "lounge/fixtures/team/team-v1.json")
    let fixture = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: [[String: Any]]])
    let expires = try XCTUnwrap(fixture["valid"]?.first?["expires_at"] as? String)
    var review = try review()
    // The prepared request's own expiry: AgentCottage refuses a decision sent at or after it.
    XCTAssertEqual(review.card.fields["expires_at"], expires)
    review.receive(Data(#"{"status":"pending_undo","replay":false}"#.utf8))
    XCTAssertEqual(review.card.fields["State"], "pending_undo")
    XCTAssertNil(review.card.fields["expires_at"])
  }

  func testReceiptReconciliation() throws {
    var review = try review()
    let card = review.card
    XCTAssertEqual(card.fields["State"], "awaiting_decision")
    XCTAssertEqual(card.fields["Change"], "2026-12-22 → 2026-12-27")
    XCTAssertTrue(card.phoneChoices.isEmpty)
    let pending = Data(#"{"status":"pending_undo","replay":false}"#.utf8)
    let started = Data(#"{"status":"verifying","replay":true,"start":{"execution_id":"team:op-1","started_at":23}}"#.utf8)
    let verified = Data(#"{"status":"verified","replay":false,"start":{"execution_id":"team:op-1","started_at":23},"effect":{"execution_id":"team:op-1","observer":"audit","observed_at":24}}"#.utf8)
    review.receive(pending)
    XCTAssertEqual(review.card.fields["State"], "pending_undo")
    XCTAssertTrue(LoungeReply(card: card, choice: "approve").answers(review.card))
    review.receive(started)
    XCTAssertEqual(review.card.fields["State"], "verifying")
    review.receive(nil)
    XCTAssertEqual(review.card.fields["State"], "unknown")
    let status = try TeamCase.decode(review.statusRequest())
    XCTAssertEqual(status.action, "status")
    XCTAssertEqual(status.operationID, "op-1")
    XCTAssertNotEqual(status.requestID, "request-1")
    XCTAssertNil(status.decision)
    review.receive(pending)
    XCTAssertEqual(review.card.fields["State"], "unknown")
    review.receive(verified)
    XCTAssertEqual(review.card.fields["State"], "verified")
    XCTAssertEqual(review.card.fields["Read by"], "audit")
    XCTAssertEqual(review.card.fields["Saved by"], "worker")
    XCTAssertEqual(review.card.fields["Execution"], "team:op-1")
    XCTAssertEqual(review.card.forPhone(), review.card)
    review.receive(nil)
    XCTAssertEqual(review.card.fields["State"], "verified")

    for (from, to) in [("audit", "worker"), ("op-1", "op-2"), (":24", ":22"), (":23", ":21")] {
      var interrupted = try self.review()
      interrupted.receive(started)
      let changed = String(decoding: verified, as: UTF8.self).replacingOccurrences(of: from, with: to)
      interrupted.receive(Data(changed.utf8))
      XCTAssertEqual(interrupted.card.fields["State"], "unknown")
      XCTAssertNil(interrupted.card.fields["Read by"])
      XCTAssertNotNil(interrupted.card.fields["Reason"])
    }
  }

  func testLostDecisionRequiresCurrentStatus() throws {
    let denied = Data(#"{"status":"denied","replay":true}"#.utf8)
    let cancelled = Data(#"{"status":"cancelled","replay":false}"#.utf8)
    let pending = Data(#"{"status":"pending_undo","replay":false}"#.utf8)
    var review = try review()
    review.receive(nil)
    let old = try review.statusRequest()
    let latest = try review.statusRequest()
    review.receiveStatus(denied, for: old, generation: "session")
    XCTAssertEqual(review.card.fields["State"], "unknown")
    review.receiveStatus(denied, for: latest, generation: "other")
    XCTAssertEqual(review.card.fields["State"], "unknown")
    review.receive(denied)
    XCTAssertEqual(review.card.fields["State"], "unknown")
    let query = try review.statusRequest()
    review.receiveStatus(denied, for: query, generation: "session")
    XCTAssertEqual(review.card.fields["State"], "denied")
    var revoked = try self.review()
    revoked.receive(pending)
    revoked.receive(nil, after: .revocation)
    let status = try revoked.statusRequest()
    revoked.receiveStatus(cancelled, for: status, generation: "session")
    XCTAssertEqual(revoked.card.fields["State"], "cancelled")
  }

  func testRecoveryDoesNotReopenApproval() throws {
    let pending = Data(#"{"status":"pending_undo","replay":false}"#.utf8)
    let refused = Data(#"{"status":"denied","replay":false}"#.utf8)
    var waiting = try review()
    waiting.receive(pending)
    let refusedLookup = try waiting.statusRequest()
    waiting.receiveStatus(refused, for: refusedLookup, generation: "session")
    XCTAssertEqual(waiting.card.fields["State"], "unknown")
    var review = try review()
    review.receive(nil)
    for response in [nil, refused, pending, Data("{}".utf8)] {
      let query = try review.statusRequest()
      review.receiveStatus(response, for: query, generation: "session")
      review.receiveStatus(pending, for: query, generation: "session", canRevoke: true)
      XCTAssertEqual(review.card.fields["State"], "unknown")
    }
    let query = try review.statusRequest()
    review.receiveStatus(pending, for: query, generation: "session", canRevoke: true)
    XCTAssertEqual(review.card.fields["State"], "pending_undo")
    XCTAssertEqual(try TeamCase.decode(query).action, "status")
    XCTAssertNil(review.card.fields["Execution"])
  }

  func testCurrentRevocationSurvivesOnlyALiveStatus() throws {
    let pending = Data(#"{"status":"pending_undo","replay":false}"#.utf8)
    for live in [true, false] {
      var receipt = try review()
      receipt.receive(pending)
      let query = try receipt.statusRequest()
      receipt.receiveStatus(pending, for: query, generation: "other", canRevoke: true)
      XCTAssertEqual(receipt.card.fields["State"], "pending_undo")
      receipt.receiveStatus(pending, for: query, generation: "session", canRevoke: live)
      XCTAssertEqual(receipt.card.fields["State"], live ? "pending_undo" : "unknown")
      receipt.receiveStatus(pending, for: query, generation: "session", canRevoke: true)
      XCTAssertEqual(receipt.card.fields["State"], live ? "pending_undo" : "unknown")
      if live {
        receipt.receive(Data(#"{"status":"cancelled","replay":false}"#.utf8), after: .revocation)
        XCTAssertEqual(receipt.card.fields["State"], "cancelled")
      }
    }
  }

  func testLostStartProofOnlySettlesByReadback() throws {
    let pending = Data(#"{"status":"pending_undo","replay":false}"#.utf8)
    let verified = Data(#"{"status":"verified","replay":false,"start":{"execution_id":"team:op-1","started_at":23},"effect":{"execution_id":"team:op-1","observer":"audit","observed_at":24}}"#.utf8)
    for submission in [TeamReceipt.Submission.confirmation, .update] {
      var review = try review()
      review.receive(pending)
      let before = try review.statusRequest()
      review.receive(nil, after: submission)
      review.receiveStatus(pending, for: before, generation: "session", canRevoke: true)
      review.receive(pending)
      var late = review
      late.receive(Data(#"{"status":"verifying","replay":true,"start":{"execution_id":"team:op-1","started_at":23}}"#.utf8))
      XCTAssertEqual(late.card.fields["State"], "unknown")
      for status in ["denied", "cancelled", "pending_undo", "awaiting_decision", "held"] {
        for replay in [false, true] {
          let response = Data("{\"status\":\"\(status)\",\"replay\":\(replay)}".utf8)
          let query = try review.statusRequest()
          review.receiveStatus(response, for: query, generation: "session", canRevoke: true)
          XCTAssertEqual(review.card.fields["State"], "unknown")
        }
      }
      let status = try review.statusRequest()
      review.receiveStatus(verified, for: status, generation: "session")
      XCTAssertEqual(review.card.fields["State"], "verified")
    }
  }

  func testDisconnectedBeforeConfirmationOnlySettlesFinalDecisions() throws {
    let pending = Data(#"{"status":"pending_undo","replay":false}"#.utf8)
    let stopped = Data(#"{"status":"held","reason":"disconnect"}"#.utf8)
    let cancelled = Data(#"{"status":"cancelled","replay":false}"#.utf8)
    let denied = Data(#"{"status":"denied","replay":true}"#.utf8)
    let refused = Data(#"{"status":"denied","replay":false}"#.utf8)
    for (decision, expected) in [(cancelled, "cancelled"), (denied, "denied")] {
      var review = try review()
      review.receive(pending)
      review.receive(stopped)
      let held = review.card
      XCTAssertEqual(held.fields["State"], "held")
      review.receive(pending)
      review.receive(refused)
      XCTAssertEqual(review.card, held)
      for response in [nil, refused, pending, stopped, Data("{}".utf8)] {
        let query = try review.statusRequest()
        review.receiveStatus(response, for: query, generation: "session", canRevoke: true)
        XCTAssertEqual(review.card, held)
      }
      let query = try review.statusRequest()
      review.receiveStatus(decision, for: query, generation: "session")
      XCTAssertEqual(review.card.fields["State"], expected)
      XCTAssertNil(review.card.fields["Execution"])
      XCTAssertNil(review.card.fields["Reason"])

      var sent = try self.review()
      sent.receive(pending)
      sent.receive(stopped, after: .confirmation)
      let lookup = try sent.statusRequest()
      sent.receiveStatus(decision, for: lookup, generation: "session")
      XCTAssertEqual(sent.card.fields["State"], "unknown")
    }
  }
}
