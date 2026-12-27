import Foundation
import XCTest
@testable import MacFreeSpace

final class CacheReceiptSampleTests: XCTestCase {
  private let offer = UUID(uuidString: "11111111-2222-4333-8444-5555555555AB")!
  private let scope = PhoneCacheOffer.Scope(registration: "private-registration",
      root: URL(fileURLWithPath: "/fixture", isDirectory: true), revision: 9, projectBinding: "project")
  private struct Saved: Encodable {
    let id: UUID
    let scope: PhoneCacheOffer.Scope
    let approve: Bool
    let target = "private-target"
    struct Root: Encodable { let path = "/fixture"; let device = 1; let inode = 2 }
    let root = Root()
    let outcome: [String: [String: CacheReceipt]]
  }

  private func record(approved: Bool = true, duplicate: Bool = false) throws -> CacheRecord {
    let paths = ["/fixture/A", duplicate ? "/fixture/A" : "/fixture/B"]
    let moved = paths.map { ResultReceipt.Moved(original: $0, trashed: "/virtual" + $0, fingerprint: "private") }
    // This flag describes history before this move. This Date is not the completion time.
    let receipt = CacheReceipt(cache: "private", planned: paths, moved: moved, allocated: 800,
        regenerated: true, freeBefore: 90, freeAfter: 91, at: Date(timeIntervalSince1970: 123.75))
    let saved = Saved(id: offer, scope: scope, approve: approved, outcome: ["moved": ["_0": receipt]])
    let bytes = try CacheMoveBridge.encode(saved, plan: nil)
    let json: [String: Any] = ["version": 1, "cleaned": [], "phoneResults": [offer.uuidString: bytes.base64EncodedString()]]
    return try JSONDecoder().decode(CacheRecord.self, from: JSONSerialization.data(withJSONObject: json))
  }

  func testOneReceiptContainsNoPathPriorRegenerationOrAssumedTime() throws {
    let value = try record()
    let sample = try XCTUnwrap(value.sample(offer: offer, target: "private-target", current: scope))
    let bytes = try JSONEncoder().encode(sample)
    let output = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    XCTAssertEqual(Set(output.keys), ["offer", "selectionRevision", "rows", "allocatedBytes", "interrupted"])
    XCTAssertEqual(output["offer"] as? String, offer.uuidString)
    XCTAssertEqual(output["rows"] as? Int, 2)
    XCTAssertEqual(output["allocatedBytes"] as? Int, 800)
    XCTAssertEqual(output["selectionRevision"] as? Int, 9)
    XCTAssertEqual(output["interrupted"] as? Bool, false)
  }

  func testBindingAndSuccessRequired() throws {
    let value = try record()
    for other: PhoneCacheOffer.Scope? in [nil, .init(registration: "other", root: scope.root, revision: 9),
        .init(registration: scope.registration, root: scope.root, revision: 10)] {
      XCTAssertNil(value.sample(offer: offer, target: "private-target", current: other))
    }
    XCTAssertNil(value.sample(offer: offer, target: "other", current: scope))
    XCTAssertNil(try record(approved: false).sample(offer: offer, target: "private-target", current: scope))
    XCTAssertNil(try record(duplicate: true).sample(offer: offer, target: "private-target", current: scope))
  }

  func testReturnOfOneFolderDoesNotProveRegenerationOrEraseTheMove() throws {
    var value = try record()
    for progress in [CacheRecord.ReturnProgress(generation: 1, inFlight: [1]),
                     CacheRecord.ReturnProgress(generation: 1, finished: [0])] {
      value.phoneReturns = [offer.uuidString: progress]
      let sample = try XCTUnwrap(value.sample(offer: offer, target: "private-target", current: scope))
      XCTAssertTrue(sample.interrupted)
      XCTAssertEqual(sample.rows, 2)
    }
  }

  private func stamped() throws -> CacheRecord {
    var value = try record()
    value.hostSequence = 12
    value.hostStamps = [offer.uuidString: .init(
        proposed: .init(at: Date(timeIntervalSince1970: 110), sequence: 9),
        moved: .init(at: Date(timeIntervalSince1970: 124), sequence: 10))]
    return value
  }

  func testC4CompletionAndOrderSurviveWithoutAPathOrASecondMove() throws {
    let value = try stamped()
    let proof = try XCTUnwrap(value.trialReceipt(offer: offer, target: "private-target", current: { self.scope }))
    let bytes = try JSONEncoder().encode(proof)
    let output = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    XCTAssertEqual(Set(output.keys), ["sample", "proposed", "moved", "through"])
    XCTAssertEqual(output["through"] as? Int, 12)
    XCTAssertEqual(output["moved"] as? [String: Int], ["at": 124, "seq": 10])
    XCTAssertEqual(output["proposed"] as? [String: Int], ["at": 110, "seq": 9])
    XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("private"))
    XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("fixture"))
  }

  func testMissingOrderRevocationAndUnboundProjectsWithholdTheObservation() throws {
    var value = try record()
    func read() -> CacheTrialReceipt? {
      value.trialReceipt(offer: offer, target: "private-target", current: { self.scope })
    }
    XCTAssertNil(read())
    value = try stamped()
    value.hostSequence = 9
    XCTAssertNil(read())
    value.hostSequence = 12
    let reference = try XCTUnwrap(value.hostStamps?[offer.uuidString])
    for bad in [
        CacheHostTimes(proposed: nil, moved: reference.moved),
        CacheHostTimes(proposed: reference.proposed, moved: nil),
        CacheHostTimes(proposed: reference.proposed, moved: .init(at: Date(timeIntervalSince1970: 124), sequence: 9)),
        CacheHostTimes(proposed: reference.proposed, moved: .init(at: Date(timeIntervalSince1970: 122), sequence: 10)),
        CacheHostTimes(proposed: reference.proposed, moved: .init(at: Date(timeIntervalSince1970: 124.1), sequence: 10))
    ] {
        value.hostStamps?[offer.uuidString] = bad
        XCTAssertNil(read())
    }
    value = try stamped()
    var checks = 0
    XCTAssertNil(value.trialReceipt(offer: offer, target: "private-target", current: {
      checks += 1
      return checks == 1 ? self.scope : nil
    }))
    XCTAssertNil(value.trialReceipt(offer: offer, target: "private-target", current: {
      .init(registration: self.scope.registration, root: self.scope.root, revision: 9)
    }))
  }

  func testTransferBackBeforeOrExactlyAtTheEndOfObservation() throws {
    var value = try stamped()
    value.phoneReturns = [offer.uuidString: .init(generation: 1, finished: [0])]
    for (elapsed, interrupted) in [(86399, true), (86400, false)] {
      value.hostStamps?[offer.uuidString]?.restored = [0:.init(
          at: Date(timeIntervalSince1970: Double(124 + elapsed)), sequence: 11)]
      let proof = try XCTUnwrap(value.trialReceipt(
          offer: offer, target: "private-target", current: { self.scope }))
      XCTAssertEqual(proof.sample.interrupted, interrupted)
    }
    value.phoneReturns?[offer.uuidString]?.inFlight = [1]
    let unresolved = try XCTUnwrap(value.trialReceipt(
        offer: offer, target: "private-target", current: { self.scope }))
    XCTAssertTrue(unresolved.sample.interrupted)
  }
}
