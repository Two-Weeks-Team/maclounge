import Foundation
import XCTest
import MacLoungeKit
@testable import MacFreeSpace

final class CacheMoveBridgeTests: XCTestCase {
  private let offer = UUID(uuidString: "11111111-2222-4333-8444-5555555555ab")!
  private let volume = UUID()
  private let time = Date(timeIntervalSince1970: 1_700_000_000.0015)
  private var root: URL!
  private var ledger: CacheLedger!
  private var live: PhoneCacheDesk.Live!
  private var plan: CacheMoveBridge.PlanRow!
  private var rows: [ResultReceipt.Moved] = []

  override func setUpWithError() throws {
    let tmp = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
    root = try XCTUnwrap(BuildCaches.realRoot(URL(fileURLWithPath: tmp)))
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    ledger = CacheLedger(url: root.appendingPathComponent(UUID().uuidString + ".json"))
    let incoming = ProcessInfo.processInfo.environment["CACHE_BRIDGE_PLAN"]
    if incoming != nil { root = try XCTUnwrap(BuildCaches.realRoot(URL(fileURLWithPath: tmp))) }
    live = .init(registration: "private-registration", folders: ["project": root.path])
    rows = ["A", "B"].map { .init(original: root.appendingPathComponent($0).path,
                                   trashed: "/virtual/" + $0, fingerprint: "local-" + $0) }
    let scope = try XCTUnwrap(live.scope(root))
    if let incoming {
      plan = try JSONDecoder().decode(CacheMoveBridge.PlanRow.self, from: Data(incoming.utf8))
    } else {
      plan = .init(closeID: UUID(), offer: offer, index: 1,
        selection: CacheMoveBridge.selectionKey(offer: offer, scope: scope, target: "local-target", index: 1))
    }
    try seed()
  }

  private struct ResultFixture: Encodable {
    let id: UUID
    let target = "local-target"
    let approve: Bool
    let scope: PhoneCacheOffer.Scope
    let root: PhoneCacheOffer.Root
    let outcome: [String: [String: CacheReceipt]]
  }

  private func seed(measured: Bool = true, approved: Bool = true, bound: Bool = true) throws {
    let scope = try XCTUnwrap(live.scope(root))
    let answer = CacheAnswer(offer: offer, target: "local-target", revision: scope.revision, approve: approved)
    let stamp = PhoneCacheDesk.pendingRow(answer, offer: offer, scope: scope, target: "local-target",
      count: rows.count, current: { true }, lookup: { bound ? plan : nil })
    var receipt = CacheReceipt(cache: "private-cache", planned: rows.map(\.original),
      moved: rows, allocated: 800, regenerated: false, freeBefore: 91, freeAfter: 92, at: time)
    if measured {
      receipt = receipt.recordingVolumes(offer: offer, pairs: rows.map {
        (.init(path: $0.original, fingerprint: $0.fingerprint, volume: volume, freeBytes: 30),
         .init(path: $0.trashed, fingerprint: $0.fingerprint, volume: volume, freeBytes: 31))
      })
    }
    let saved = ResultFixture(id: offer, approve: approved, scope: scope,
      root: try XCTUnwrap(PhoneCacheOffer.Root(root)), outcome: ["moved": ["_0": receipt]])
    let bytes = try CacheMoveBridge.encode(saved, plan: stamp)
    try JSONSerialization.data(withJSONObject: [
      "version": 1, "cleaned": [], "phoneResults": [offer.uuidString: bytes.base64EncodedString()]
    ] as [String: Any]).write(to: ledger.url)
    try ledger.update { record in
      record.cleaned = zip(rows, [Int64(300), 500]).map { .init(folder: $0.original, allocated: $1, at: time) }
    }
  }

  private func project(_ index: Int = 1, expected: Int = 1, target: String = "local-target",
                       current: (() -> PhoneCacheDesk.Live?)? = nil, during: () -> Void = {},
                       wrongVolume: Bool = false) -> CacheMoveBridge? {
    let item = rows[expected]
    return CacheMoveBridge.project(closeID: plan.closeID, offer: offer, target: target,
      scope: live.scope(root)!, index: index, original: item.original, fingerprint: item.fingerprint,
      volume: volume, ledger: ledger, current: current ?? { self.live }, read: { path in
        during()
        guard path == item.trashed else { return nil }
        return .init(path: path, fingerprint: item.fingerprint,
                     volume: wrongVolume ? UUID() : self.volume, freeBytes: 90)
      })
  }

  func testReopenedRowAndExclusions() throws {
    let first = try XCTUnwrap(project())
    ledger = CacheLedger(url: ledger.url)
    XCTAssertEqual(project(), first)
    XCTAssertEqual(first.movedBytes, 500)
    XCTAssertEqual(first.beforeBytes, 30)
    XCTAssertEqual(first.afterBytes, 31)
    let other = project(0, expected: 0)
    XCTAssertNil(other)
    let raw = try JSONEncoder().encode(first)
    let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
    XCTAssertEqual(Set(keys.keys), ["closeID", "offer", "index", "selection", "movedBytes", "beforeBytes", "afterBytes"])
    try ledger.update { $0.phoneReturns = [offer.uuidString: .init(finished: [1])] }
    let restored = project()
    XCTAssertNil(restored)
    XCTAssertEqual(project(0, expected: 0), other)
    try seed(measured: false)
    let unknown = project()
    XCTAssertNil(unknown)
    if let path = ProcessInfo.processInfo.environment["CACHE_BRIDGE_OUT"] {
      let samples: [String: CacheMoveBridge?] = ["moved": first, "other": other,
                                                "restored": restored, "unknown": unknown]
      try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: path))
    }
  }

  func testOldReceiptDoesNotProvePlan() throws {
    try seed(bound: false)
    let scope = try XCTUnwrap(live.scope(root))
    let reply = try XCTUnwrap(PhoneCacheOffer.replay(id: offer, target: "local-target",
      registration: scope.registration, revision: scope.revision, approve: true,
      current: { scope }, ledger: ledger))
    XCTAssertEqual(try reply.get()?.moved, rows)
    XCTAssertNil(project())
    XCTAssertNil(project(0, expected: 0))
  }

  func testDifferentCloseAndSelection() throws {
    let scope = try XCTUnwrap(live.scope(root))
    let key = plan.selection
    plan = .init(closeID: UUID(), offer: offer, index: 1, selection: key)
    XCTAssertNil(project())
    var active = true
    var calls = 0
    func lookup(_ selected: PhoneCacheOffer.Scope, target: String = "local-target", count: Int = 2,
                approve: Bool = true, withdraw: Bool = false) -> CacheMoveBridge.PlanRow? {
      let answer = CacheAnswer(offer: offer, target: target, revision: scope.revision, approve: approve)
      return PhoneCacheDesk.pendingRow(answer, offer: offer, scope: selected, target: target,
        count: count, current: { active }, lookup: {
          calls += 1
          if withdraw { active = false }
          return plan
        })
    }
    XCTAssertNil(lookup(scope, approve: false))
    XCTAssertNil(lookup(.init(registration: scope.registration, root: root, revision: scope.revision + 1)))
    XCTAssertEqual(calls, 0)
    XCTAssertNil(lookup(.init(registration: "other", root: root, revision: scope.revision)))
    XCTAssertNil(lookup(scope, target: "changed"))
    XCTAssertNil(lookup(scope, count: 1))
    XCTAssertNil(lookup(scope, withdraw: true))
    XCTAssertEqual(calls, 4)
  }

  func testFailedWriteCannotAttachToPriorResult() throws {
    try seed(bound: false)
    let before = try Data(contentsOf: ledger.url)
    enum Failure: Error { case abort }
    XCTAssertThrowsError(try ledger.update { record in
      record.cleaned = []
      throw Failure.abort
    })
    XCTAssertEqual(try Data(contentsOf: ledger.url), before)
    XCTAssertNil(project())
  }

  func testScopeAndExactRow() throws {
    XCTAssertNil(project(0))
    XCTAssertNil(project(-1))
    XCTAssertNil(project(2))
    XCTAssertNil(project(target: "different"))
    XCTAssertNil(project(wrongVolume: true))
    XCTAssertNil(project(current: { .init(registration: "different", folders: self.live.folders) }))
    XCTAssertNil(project(current: { .init(registration: self.live.registration, folders: [:]) }))
    try seed(approved: false)
    XCTAssertNil(project())
  }

  func testWithdrawalAndConcurrentReturn() throws {
    var valid = true
    XCTAssertNil(project(current: { valid ? self.live : nil }, during: { valid = false }))
    XCTAssertNil(project(during: {
      do { try self.ledger.update { $0.phoneReturns = [self.offer.uuidString: .init(inFlight: [1])] } }
      catch { XCTFail("fixture update failed") }
    }))
    XCTAssertNil(project())
  }

  func testAmbiguousMissingOrInconsistentRowBytes() throws {
    try ledger.update { $0.cleaned.append($0.cleaned[1]) }
    XCTAssertNil(project())
    try seed()
    try ledger.update { $0.cleaned = [$0.cleaned[0]] }
    XCTAssertNil(project())
    try seed()
    try ledger.update { $0.cleaned[1] = .init(folder: rows[1].original, allocated: 501, at: time) }
    XCTAssertNil(project())
  }
}
