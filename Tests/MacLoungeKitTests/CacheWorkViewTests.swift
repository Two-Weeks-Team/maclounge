import Foundation
import XCTest
@testable import MacLoungeKit

final class CacheWorkViewTests: XCTestCase {
  typealias View = CacheWorkView
  let a = View(deviceID: "mac-a")
  let reg = UUID(), roster = UUID(), consent = UUID(), binding = UUID(), setup = UUID()
  let source = UUID(), permission = UUID()

  func live(device: String = "mac-a", registration: UUID? = nil, setup: UUID? = nil,
            origin: UUID? = nil, allowPair: Bool = true, catalog: UUID? = nil,
            query: UUID? = nil, cache: UUID? = nil, grant: UUID? = nil) -> View.Scope {
    let channel = DocumentReadbackView.Scope(source: device, reader: "phone", registration: registration ?? reg,
      roster: catalog ?? roster, consent: query ?? consent, since: 9, actors: ["actor-11", "actor-12"], cases: ["case-21"])
    let pair = View.Pair(researcher: "actor-11", reviewer: "actor-12", permission: grant ?? permission)
    let item = View.Source(binding: origin ?? source, revision: 2,
      roles: ["actor-11": .researcher, "actor-12": .reviewer], pairs: allowPair ? [pair] : [])
    return View.Scope(channel: channel, setup: setup ?? self.setup, cacheScope: cache ?? binding, sources: ["case-21": item])
  }

  @discardableResult
  func accept(_ data: Data, full: Bool = false) throws -> View.Snapshot {
    let request = try XCTUnwrap(a.begin(current: live(), full: full))
    XCTAssertEqual(a.receive(data, for: request, current: live()), .updated)
    return try XCTUnwrap(a.snapshot(current: live()))
  }

  #if AC_REPLAY
  // Original serialized public pages. Fixture paths are confined to the offline test driver.
  func input(_ path: String) throws -> Data {
    let root = try XCTUnwrap(ProcessInfo.processInfo.environment["C9_INPUTS"])
    print("replay", path)
    return try Data(contentsOf: URL(fileURLWithPath: root).appendingPathComponent(path + ".json"))
  }

  func testOriginalWorkPages() throws {
    for engine in ["ref", "rust"] {
      a.updateScope(nil)
      func page(_ name: String) throws -> Data { try input(engine + "/c9-" + name) }
      let one = try accept(page("full"))
      XCTAssertEqual(one.items.map { $0.point.seq }, [1])
      let four = try accept(page("delta"))
      XCTAssertEqual(four.items.map { $0.point.seq }, [1, 2, 3, 4])
      XCTAssertEqual(four.items.last?.activity, .review(.disagree, .inUse))
      XCTAssertEqual(try accept(page("empty")), four)
      a.updateScope(nil)
      try accept(page("full"))
      let request = try XCTUnwrap(a.begin(current: live()))
      XCTAssertEqual(request.afterSeq, 1)
      XCTAssertEqual(a.receive(try page("gone"), for: request, current: live()), .needsFull)
      XCTAssertNil(a.snapshot(current: live()))
      XCTAssertEqual(try accept(page("recovered")).items.map { $0.point.seq }, [3, 4])
      for name in ["redacted", "replacement"] {
        let page = try accept(page(name), full: true)
        XCTAssertEqual(page.items.map { $0.point.seq }, [3])
        XCTAssertEqual(page.measuredAt, "2030-01-01T00:00:14Z")
        XCTAssertEqual(page.items.first?.point.measuredAt, "2030-01-01T00:00:13Z")
      }
      let last = try XCTUnwrap(a.begin(current: live()))
      XCTAssertEqual(a.receive(try page("unstamped"), for: last, current: live()), .unavailable(.measurement))
      XCTAssertNil(a.snapshot(current: live()))
    }
  }
  #endif

  func checkReply(_ page: View.Snapshot, _ positions: [UInt64], seconds: [Int] = [13, 14, 15]) throws {
    XCTAssertEqual(page.items.map { $0.point.seq }, positions)
    let item = try XCTUnwrap(page.items.last)
    guard case let .consultation(actor, request, read) = item.activity else {
      return XCTFail("No completed consultation")
    }
    XCTAssertEqual(actor, "actor-11")
    XCTAssertEqual(item.actorID, "actor-12")
    XCTAssertEqual([request.seq, read.seq, item.point.seq], [5, 6, 7])
    XCTAssertEqual([request.measuredAt, read.measuredAt, item.point.measuredAt],
      seconds.map { "2030-01-01T00:00:\($0)Z" })
  }

  #if AC_REPLAY
  func testOriginalConsultationPages() throws {
    let before = try accept(input("public/before"))
    XCTAssertEqual(before.items.map { $0.point.seq }, [1, 2, 3, 4])
    let both = try accept(input("public/completed"), full: true)
    try checkReply(both, [1, 2, 3, 4, 7])
    XCTAssertEqual(both.items[3].activity, .review(.disagree, .inUse))
    let linked = try accept(input("public/deduplicated"), full: true)
    try checkReply(linked, [1, 2, 3, 7])
    a.updateScope(nil)
    // The original delta starts after position 1. Only that public prefix is common.
    let prefix = try page([1], end: 1) // Synthetic seed, no cursor from another run.
    try accept(prefix)
    let delta = try accept(input("public/delta"))
    try checkReply(delta, [1, 2, 3, 7])
    XCTAssertEqual(try accept(input("public/deduplicated"), full: true), delta)
    XCTAssertEqual(delta.items.map { $0.actorID }, linked.items.map { $0.actorID })
    XCTAssertEqual(delta.items.map { $0.point.measuredAt }, linked.items.map { $0.point.measuredAt })
    a.updateScope(nil)
    try accept(prefix)
    let r = try XCTUnwrap(a.begin(current: live()))
    XCTAssertEqual(a.receive(try input("public/gone"), for: r, current: live()), .needsFull)
    try checkReply(try accept(input("public/recovery-full")), [3, 7])
    let expired = try accept(input("public/expired"), full: true)
    XCTAssertEqual(expired.items.map { $0.point.seq }, [8])
    XCTAssertEqual(expired.items.first?.activity, .read)
    for name in ["withheld", "missing-measurement", "hidden-grant", "hidden-appointment"] {
      a.updateScope(nil)
      let result = try accept(input("public/" + name))
      let hidden = name.hasPrefix("hidden")
      XCTAssertEqual(result.items.map { $0.point.seq }, hidden ? [1, 3] : [1, 2, 3, 4])
      XCTAssertEqual(result.items.last?.point.measuredAt, "2030-01-01T00:00:12Z")
      XCTAssertTrue(result.items.allSatisfy { $0.point.seq <= 4 })
    }
  }
  #endif

  // Synthetic mutations below do not depend on an external store or a fixture directory.
  typealias Object = [String: Any]
  func time(_ seq: Int) -> String { "2030-01-01T00:00:1\(seq)Z" }
  func ref(_ seq: Int) -> Object { ["seq": seq, "device_id": "mac-a", "stream": "cache"] }
  func row(_ seq: Int) -> Object {
    let kind = ["", "read", "read", "opinion", "review", "review_requested",
                "review_opinion_read", "review_replied"][seq]
    let author = [1, 3, 5].contains(seq)
    var r: Object = ["kind": "cache_" + kind, "seq": seq, "measured_at": time(seq),
      "agent_id": author ? "actor-11" : "actor-12", "role": author ? "researcher" : "reviewer",
      "case_id": "case-21", "source_revision": 2, "ref": ref(seq)]
    if seq == 4 { r["review"] = ["vote": "agree", "reason": "Reproducible cache output"] }
    if seq >= 5 { r["peer_id"] = author ? "actor-12" : "actor-11" }
    if seq > 5 { r["previous"] = ref(seq - 1) }
    return r
  }
  func page(_ ids: [Int], hidden: [Int] = [], floor: Int = 0, end: Int = 7, delta: Bool = false,
            edit: (inout [Object]) -> Void = { _ in }) throws -> Data {
    var events = ids.map(row)
    edit(&events)
    let wire: Object = ["device_id": "mac-a", "events": events, "redacted": hidden,
      "status": delta ? "delta" : "full", "seq": end, "retained_after": floor, "measured_at": time(end)]
    return try JSONSerialization.data(withJSONObject: wire, options: [.sortedKeys])
  }
  func invalid(_ data: Data) throws {
    let request = try XCTUnwrap(a.begin(current: live(), full: true))
    XCTAssertEqual(a.receive(data, for: request, current: live()), .needsFull)
    XCTAssertNil(a.snapshot(current: live()))
  }

  func testSingleFollowedByDeltaEqualsFullAndDuplicatesAreIgnored() throws {
    let all = try page(Array(1...7))
    let full = try accept(all)
    try checkReply(full, [1, 2, 3, 4, 7], seconds: [15, 16, 17])
    XCTAssertEqual(try accept(all, full: true), full)
    a.updateScope(nil)
    let first = try accept(page([1], end: 1))
    let r = try XCTUnwrap(a.begin(current: live()))
    XCTAssertEqual(r.afterSeq, first.seq)
    let delta = try page(Array(2...7), delta: true)
    XCTAssertEqual(a.receive(delta, for: r, current: live()), .updated)
    let result = try XCTUnwrap(a.snapshot(current: live()))
    XCTAssertEqual(a.receive(delta, for: r, current: live()), .ignored)
    XCTAssertEqual(result, try accept(all, full: true))
    XCTAssertEqual(result, try accept(page([], delta: true)))
    try checkReply(result, [1, 2, 3, 4, 7], seconds: [15, 16, 17])
  }

  func testNoInferenceFromMissingStepsOrRedaction() throws {
    let hidden = try accept(page([1, 3], hidden: [2, 4, 5, 6, 7]))
    XCTAssertEqual(hidden.items.map { $0.activity }, [.read, .opinion])
    XCTAssertEqual(hidden.measuredAt, time(7))
    for skip in 5...7 {
      try invalid(page((1...7).filter { $0 != skip }, hidden: [skip]))
    }
    try invalid(page([1, 2, 3, 4, 5], end: 5))
  }

  func testUnexpiredPeerEvidenceCannotBeRedactedBehindAReply() throws {
    // With no expired prefix, AC would withhold the chain along with either participant.
    for missing in 1...3 {
      try invalid(page((1...7).filter { $0 != missing }, hidden: [missing]))
    }
    let retained = try accept(page([3, 5, 6, 7], hidden: [4], floor: 2))
    try checkReply(retained, [3, 7], seconds: [15, 16, 17])
  }

  func testNoCrossCaseSelfOrWrongPrevious() throws {
    for (i, key, value) in [
      (4, "peer_id", "actor-11" as Any), (5, "previous", ref(4)), (6, "previous", ref(5)),
      (6, "peer_id", "actor-12"), (6, "source_revision", 3), (5, "case_id", "case-42"),
      (6, "role", "researcher"), (2, "agent_id", "actor-99"),
      (6, "previous", ["device_id": "mac-b", "seq": 6, "stream": "cache"]),
      (6, "previous", ["device_id": "mac-a", "seq": 6, "stream": "document"]),
      (3, "review", ["vote": "agree", "reason": "private"]),
      (6, "review", ["vote": "agree", "reason": "Candidate is still in use"])
    ] {
      try invalid(page(Array(1...7)) { $0[i][key] = value })
    }
  }

  func testGapOverlapRollbackAndBadUTC() throws {
    try invalid(page([1, 3], end: 3))
    try invalid(page([1, 1], end: 2))
    try invalid(page([2, 1], end: 2))
    try invalid(page([1, 3], hidden: [3], end: 3))
    try invalid(page([1], hidden: [3, 2], end: 3))
    try invalid(page([1, 2], end: 2) { $0[0]["measured_at"] = "2029-02-29T00:00:11Z" })
    try invalid(page([1, 2], end: 2) { $0[0]["measured_at"] = time(3) })
    let ok = try page([1, 2], end: 2)
    try accept(ok)
    try invalid(page([1], end: 1))
    try accept(ok)
    let conflict = try page([1, 2], end: 2) { $0[0]["measured_at"] = time(0) }
    try invalid(conflict)
  }

  func testAmbiguousKeysAndUnjustifiedReview() throws {
    let raw = String(decoding: try page([1], end: 1), as: UTF8.self)
    try invalid(Data(raw.replacingOccurrences(of: #""seq":1"#, with: #""seq":1,"seq":1"#).utf8))
    try invalid(Data(raw.replacingOccurrences(of: #""seq":1"#, with: #""seq":1.0"#).utf8))
    try invalid(page(Array(1...4), end: 4) { $0[3].removeValue(forKey: "review") })
  }

  func testRotationWithdrawalAndLateReply() throws {
    let data = try page([1], end: 1)
    for next in [nil, live(registration: UUID()), live(setup: UUID()), live(origin: UUID()),
                 live(catalog: UUID()), live(query: UUID()), live(cache: UUID()), live(grant: UUID()),
                 live(allowPair: false), live(device: "mac-b")] as [View.Scope?] {
      let item = try XCTUnwrap(try accept(data, full: true).items.first)
      let open = try XCTUnwrap(a.begin(current: live()))
      XCTAssertEqual(a.receive(data, for: open, current: next), .ignored)
      XCTAssertNil(a.snapshot(current: next))
      XCTAssertNil(a.begin(current: live(), reference: item.point))
      let newer = try XCTUnwrap(a.begin(current: live()))
      XCTAssertEqual(a.receive(data, for: open, current: nil), .ignored)
      XCTAssertEqual(a.receive(data, for: newer, current: live()), .updated)
    }
    XCTAssertNil(a.begin(current: nil))
  }

  func testIndependentRolesDoNotGrantConsultation() throws {
    let limited = live(allowPair: false)
    let r = try XCTUnwrap(a.begin(current: limited))
    XCTAssertEqual(a.receive(try page(Array(1...7)), for: r, current: limited), .needsFull)
    XCTAssertNil(a.snapshot(current: limited))
    let allowed = try XCTUnwrap(a.begin(current: limited))
    XCTAssertEqual(a.receive(try page(Array(1...4), end: 4), for: allowed, current: limited), .updated)
    XCTAssertEqual(a.snapshot(current: limited)?.items.count, 4)
  }

  func testOfflineLatestAndRestoredScope() throws {
    let one = try accept(page([1], end: 1))
    let old = try XCTUnwrap(a.begin(current: live()))
    a.offline(current: live())
    XCTAssertEqual(a.receive(try page([2], end: 2, delta: true), for: old, current: live()), .ignored)
    let stale = try XCTUnwrap(a.snapshot(current: live()))
    XCTAssertTrue(stale.offline)
    XCTAssertEqual(stale.measuredAt, one.measuredAt)
    let r = try XCTUnwrap(a.begin(current: live()))
    XCTAssertNil(r.afterSeq)
    XCTAssertEqual(a.receive(try page([1, 2], end: 2), for: r, current: live()), .updated)
    XCTAssertEqual(a.snapshot(current: live())?.measuredAt, time(2))
    XCTAssertEqual(a.snapshot(current: live())?.offline, false)
    a.offline(current: nil)
    XCTAssertNil(a.snapshot(current: live()))
  }

  func testFreshReferenceAndRedaction() throws {
    let data = try page(Array(1...7))
    let prior = try XCTUnwrap(try accept(data).items.last)
    let lookup = try XCTUnwrap(a.begin(current: live(), reference: prior.point))
    XCTAssertNil(lookup.afterSeq)
    XCTAssertEqual(a.receive(data, for: lookup, current: live()), .resolved(prior))
    let again = try XCTUnwrap(a.begin(current: live(), reference: prior.point))
    let restricted = try page(Array(1...4), hidden: [5, 6, 7])
    XCTAssertEqual(a.receive(restricted, for: again, current: live()), .noLongerVisible)
    XCTAssertNil(a.begin(current: live(), reference: prior.point))
  }

  func testRetainedFloorAndUnavailable() throws {
    try accept(page(Array(1...7)))
    let expired = try accept(page([], floor: 2, delta: true))
    XCTAssertEqual(expired.items.map { $0.point.seq }, [3, 4, 7])
    let r = try XCTUnwrap(a.begin(current: live()))
    XCTAssertEqual(a.receive(try page([], floor: 5, delta: true), for: r, current: live()), .needsFull)
    XCTAssertNil(a.snapshot(current: live()))
    try invalid(page(Array(1...7), floor: 0)) // Cannot restore an expired prefix.
    for (data, why) in [(#"{"status":"unavailable"}"#, nil as View.Missing?),
                        (#"{"status":"unavailable","missing":"cache_work_source"}"#, .source)] {
      try accept(page(Array(3...7), floor: 2))
      let open = try XCTUnwrap(a.begin(current: live()))
      XCTAssertEqual(a.receive(Data(data.utf8), for: open, current: live()), .unavailable(why))
      XCTAssertNil(a.snapshot(current: live()))
      a.updateScope(nil)
    }
  }

  func testTwoDevicesAndSupersededCallback() throws {
    let b = View(deviceID: "mac-b"), scopeB = live(device: "mac-b")
    let wire = try page([1], end: 1)
    let wireB = Data(String(decoding: wire, as: UTF8.self).replacingOccurrences(of: "mac-a", with: "mac-b").utf8)
    let older = try XCTUnwrap(a.begin(current: live()))
    let current = try accept(wire)
    XCTAssertEqual(a.receive(wireB, for: older, current: nil), .ignored)
    let second = try XCTUnwrap(b.begin(current: scopeB))
    XCTAssertEqual(b.receive(wireB, for: second, current: scopeB), .updated)
    XCTAssertNil(b.begin(current: scopeB, reference: current.items.first?.point))
    try invalid(wireB)
    XCTAssertEqual(b.snapshot(current: scopeB)?.deviceID, "mac-b")
  }

  func testRetentionGapAndReconnect() throws {
    try accept(page([1], end: 1))
    let r = try XCTUnwrap(a.begin(current: live()))
    XCTAssertEqual(a.receive(try page([3], floor: 2, end: 3, delta: true), for: r, current: live()), .needsFull)
    XCTAssertNil(a.snapshot(current: live()))
    let prior = try accept(page([3], floor: 2, end: 3))
    let r2 = try XCTUnwrap(a.begin(current: live()))
    XCTAssertEqual(a.receive(Data(#"{"status":"gone"}"#.utf8), for: r2, current: live()), .needsFull)
    try invalid(page([3], floor: 2, end: 3))
    let next = try accept(page([5,6,7], floor: 4))
    XCTAssertEqual(next.items.count, 1)
    XCTAssertNil(a.begin(current: live(), reference: prior.items.first?.point))
  }

  func testDocumentAndCacheCannotSubstitute() throws {
    let channel = live().channel
    let doc = DocumentReadbackView(deviceID: "mac-a")
    let r = try XCTUnwrap(doc.begin(current: channel, observedThrough: 99))
    XCTAssertEqual(doc.receive(try page([1], end: 1), for: r, current: channel), .needsFull)
    let data = #"{"status":"full","device_id":"mac-a","seq":1,"retained_after":0,"measured_at":"2030-01-01T00:00:11Z","events":[]}"#
    try invalid(Data(data.utf8))
    try invalid(page([1], end: 1) { $0[0]["ref"] = ["device_id": "mac-a", "seq": 1, "stream": "document"] })
    XCTAssertNil(doc.snapshot(current: channel))
  }
}
