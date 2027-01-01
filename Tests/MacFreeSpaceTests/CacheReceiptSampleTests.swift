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

  private func record(approved: Bool = true, duplicate: Bool = false, partial: Bool = false) throws -> CacheRecord {
    let paths = ["/fixture/A", duplicate ? "/fixture/A" : "/fixture/B"]
    let completed = partial ? Array(paths.prefix(1)) : paths
    let moved = completed.map { ResultReceipt.Moved(original: $0, trashed: "/virtual" + $0, fingerprint: "private") }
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

extension CacheReceiptSampleTests {
  private func withLedger<T>(_ data: Data, _ check: (CacheLedger) throws -> T) throws -> T {
    let temp = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
    let folder = URL(fileURLWithPath: temp, isDirectory: true).appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let ledger = CacheLedger(url: folder.appendingPathComponent("book"))
    try data.write(to: ledger.url)
    return try check(ledger)
  }

  private func projections(_ book: CacheRecord) throws -> [Data] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let target = "private-target"
    return try [
      encoder.encode(book.sample(offer: offer, target: target, current: scope)),
      encoder.encode(book.trialReceipt(offer: offer, target: target, current: { scope })),
      encoder.encode(book.metricReceipt(offer: offer, target: target, current: { scope }))
    ]
  }

  private func protect(_ original: CacheRecord) throws -> CacheRecord {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let bytes = try encoder.encode(original)
    return try withLedger(bytes) { ledger in
      let first = try ledger.read()
      let expected = try projections(first)
      XCTAssertEqual(first.version, 1)
      XCTAssertEqual(try Data(contentsOf: ledger.url), bytes)
      try ledger.update { _ in }
      let saved = try Data(contentsOf: ledger.url)
      let next = try CacheLedger(url: ledger.url).read()
      XCTAssertEqual(next.version, 3)
      XCTAssertEqual(try projections(next), expected)
      XCTAssertEqual(try Data(contentsOf: ledger.url), saved)
      return next
    }
  }

  func testProtectedReceiptRetainsTheWholeMoveAndBothOriginalStamps() throws {
    let book = try protect(stamped())
    let trial = try XCTUnwrap(book.trialReceipt(offer: offer, target: "private-target", current: { scope }))
    let metric = try XCTUnwrap(book.metricReceipt(offer: offer, target: "private-target", current: { scope }))
    XCTAssertEqual(trial.sample.rows, 2)
    XCTAssertEqual(metric.sample.allocatedBytes, 800)
    XCTAssertEqual(trial.through, 12)
    XCTAssertEqual(metric.proposed?.seq, 9)
    XCTAssertEqual(trial.moved.seq, 10)
    XCTAssertEqual(metric.moved?.at, 124)
    XCTAssertEqual(trial.proposed.at, 110)
    XCTAssertNil(book.sample(offer: offer, target: "other", current: scope))
    var reads = 0
    XCTAssertNil(book.trialReceipt(offer: offer, target: "private-target", current: {
      reads += 1
      return reads == 1 ? self.scope : nil
    }))
    XCTAssertEqual(reads, 2)
  }

  func testProtectionPreservesUncertaintyAndTheObservationBoundary() throws {
    let legacy = try protect(record())
    XCTAssertNotNil(legacy.sample(offer: offer, target: "private-target", current: scope))
    XCTAssertNil(legacy.trialReceipt(offer: offer, target: "private-target", current: { scope }))
    for denied in [try record(approved: false), try record(duplicate: true), try record(partial: true)] {
      let book = try protect(denied)
      XCTAssertNil(book.sample(offer: offer, target: "private-target", current: scope))
    }
    var book = try stamped()
    book.hostSequence = 9
    let stale = try protect(book)
    XCTAssertNil(stale.trialReceipt(offer: offer, target: "private-target", current: { scope }))
    XCTAssertNil(stale.metricReceipt(offer: offer, target: "private-target", current: { scope }))
    book.hostSequence = 12
    book.phoneReturns = [offer.uuidString: .init(generation: 1, finished: [0])]
    for seconds in [86_399, 86_400] {
      book.hostStamps?[offer.uuidString]?.restored = [0: .init(
          at: Date(timeIntervalSince1970: Double(124 + seconds)), sequence: 11)]
      let next = try protect(book)
      let sample = try XCTUnwrap(next.sample(offer: offer, target: "private-target", current: scope))
      XCTAssertEqual(sample.interrupted, seconds < 86_400)
    }
    book.phoneReturns?[offer.uuidString]?.inFlight = [1]
    let pending = try protect(book)
    let metric = try XCTUnwrap(pending.metricReceipt(offer: offer, target: "private-target", current: { scope }))
    XCTAssertTrue(metric.unresolved)
    XCTAssertTrue(metric.sample.interrupted)
  }

  func testProjectionUsesTheLedgerFormatCheck() throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(stamped())) as? [String: Any])
    let names = ["phoneResults", "hostSequence", "hostStamps"]
    let invalid: [(Int, [String]?)] = [(1, names), (2, names), (3, nil), (3, []),
                                      (3, ["phoneResults"]), (3, Array(names.reversed())), (4, names)]
    for (version, marker) in invalid {
      fields["version"] = version
      fields["protectedFields"] = marker
      let bytes = try JSONSerialization.data(withJSONObject: fields)
      let book = try decoder.decode(CacheRecord.self, from: bytes)
      XCTAssertNil(book.sample(offer: offer, target: "private-target", current: scope))
      XCTAssertNil(book.trialReceipt(offer: offer, target: "private-target", current: { scope }))
      XCTAssertNil(book.metricReceipt(offer: offer, target: "private-target", current: { scope }))
      try withLedger(bytes) { ledger in
        XCTAssertThrowsError(try ledger.read())
        XCTAssertThrowsError(try ledger.update { _ in XCTFail("Unexpected writer") })
        XCTAssertEqual(try Data(contentsOf: ledger.url), bytes)
      }
    }
  }
}
