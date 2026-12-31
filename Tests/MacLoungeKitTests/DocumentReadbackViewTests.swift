import Foundation
import XCTest
@testable import MacLoungeKit

final class DocumentReadbackViewTests: XCTestCase {
  typealias View = DocumentReadbackView
  private let a = View(deviceID: "mac-a")
  private let registration = UUID(), roster = UUID(), consent = UUID()

  // Exact JSON from both AgentCottage host_readback_response_is_scoped_redacted_and_resumable logs.
  private let full = #"{"device_id":"mac-a","events":[{"case_id":"case-17","executor_id":"actor-31","kind":"readback","measured_at":"2030-01-01T00:00:01Z","observed_at":24,"observer_id":"actor-32","ref":{"device_id":"mac-a","seq":1},"seq":1,"source_revision":2},{"case_id":"case-17","executor_id":"actor-31","kind":"readback","measured_at":"2030-01-01T00:00:05Z","observed_at":37,"observer_id":"actor-32","ref":{"device_id":"mac-a","seq":2},"seq":2,"source_revision":2}],"measured_at":"2030-01-01T00:00:05Z","retained_after":0,"seq":2,"status":"full"}"#
  private let delta = #"{"device_id":"mac-a","events":[{"case_id":"case-17","executor_id":"actor-31","kind":"readback","measured_at":"2030-01-01T00:00:05Z","observed_at":37,"observer_id":"actor-32","ref":{"device_id":"mac-a","seq":2},"seq":2,"source_revision":2}],"measured_at":"2030-01-01T00:00:05Z","retained_after":0,"seq":2,"status":"delta"}"#
  private let gone = #"{"status":"gone"}"#
  private let unavailable = #"{"status":"unavailable"}"#

  private func scope(_ device: String = "mac-a", viewer: String = "phone", reg: UUID? = nil,
                     mapping: UUID? = nil, grant: UUID? = nil, since: Int64 = 20,
                     actors: Set<String> = ["actor-31", "actor-32"], cases: Set<String> = ["case-17"]) -> View.Scope {
    .init(source: device, reader: viewer, registration: reg ?? registration,
          roster: mapping ?? roster, consent: grant ?? consent, since: since, actors: actors, cases: cases)
  }

  private func edit(_ json: String, _ change: (inout [String: Any]) -> Void) throws -> String {
    var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    change(&raw)
    return String(decoding: try JSONSerialization.data(withJSONObject: raw, options: .sortedKeys), as: UTF8.self)
  }

  private func prefix() throws -> String {
    try edit(full) {
      $0["seq"] = 1
      $0["measured_at"] = "2030-01-01T00:00:01Z"
      $0["events"] = Array(($0["events"] as! [Any]).prefix(1))
    }
  }

  @discardableResult
  private func read(_ json: String, on device: View? = nil, using live: View.Scope? = nil,
                    reset: Bool = false, until: Int64 = 50, ref: View.Reference? = nil) throws -> View.Update {
    let host = device ?? a
    let binding = live ?? scope()
    let q = try XCTUnwrap(host.begin(current: binding, observedThrough: until, full: reset, reference: ref))
    return host.receive(Data(json.utf8), for: q, current: binding)
  }

  func testActualFullAndDeltaConverge() throws {
    XCTAssertEqual(try read(prefix()), .updated)
    let request = try XCTUnwrap(a.begin(current: scope(), observedThrough: 50))
    XCTAssertEqual(request.afterSeq, 1)
    XCTAssertEqual(a.receive(Data(delta.utf8), for: request, current: scope()), .updated)
    let snapshot = try XCTUnwrap(a.snapshot(current: scope()))
    XCTAssertEqual(snapshot.events.map(\.observedAt), [24, 37])
    XCTAssertEqual(snapshot.events.map(\.reference.seq), [1, 2])
    XCTAssertEqual(snapshot.measuredAt, "2030-01-01T00:00:05Z")
    XCTAssertEqual(snapshot.events.last?.executorID, "actor-31")
    XCTAssertEqual(snapshot.events.last?.observerID, "actor-32")
    XCTAssertEqual(snapshot.events.last?.caseID, "case-17")
    XCTAssertEqual(snapshot.events.last?.sourceRevision, 2)
    XCTAssertEqual(try read(full, reset: true), .updated)
    XCTAssertEqual(snapshot, a.snapshot(current: scope()))
    XCTAssertEqual(a.receive(Data(delta.utf8), for: request, current: scope()), .ignored)
    XCTAssertEqual(snapshot, a.snapshot(current: scope()))
  }

  func testRetainOnlyAfterFloorEvenOnEmptyDelta() throws {
    try read(full)
    let trimmed = try edit(delta) { $0["events"] = []; $0["retained_after"] = 1 }
    try read(trimmed)
    XCTAssertEqual(a.snapshot(current: scope())?.events.map(\.reference.seq), [2])
    try read(trimmed)
    XCTAssertEqual(a.snapshot(current: scope())?.events.count, 1)
    let expired = try edit(trimmed) { $0["retained_after"] = 2 }
    try read(expired)
    XCTAssertEqual(a.snapshot(current: scope())?.events, [])
    XCTAssertEqual(a.snapshot(current: scope())?.seq, 2)
    try read(full, reset: true)
    XCTAssertNil(a.snapshot(current: scope()))
  }

  func testGoneRequiresNewFullAndUnavailableHidesLastKnown() throws {
    try read(prefix())
    XCTAssertEqual(try read(gone), .needsFull)
    XCTAssertNil(a.snapshot(current: scope()))
    let next = try XCTUnwrap(a.begin(current: scope(), observedThrough: 100))
    XCTAssertNil(next.afterSeq)
    let empty = try edit(full) { $0["retained_after"] = 2; $0["events"] = [] }
    XCTAssertEqual(a.receive(Data(empty.utf8), for: next, current: scope()), .updated)
    XCTAssertEqual(a.snapshot(current: scope())?.events, [])
    XCTAssertEqual(try read(unavailable, until: 100), .hidden)
    a.offline(current: scope())
    XCTAssertNil(a.snapshot(current: scope()))
  }

  func testLateAndSupersededResponsesCannotReplaceCurrentPage() throws {
    let early = try XCTUnwrap(a.begin(current: scope(), observedThrough: 50))
    let next = try XCTUnwrap(a.begin(current: scope(), observedThrough: 50))
    XCTAssertEqual(a.receive(Data(full.utf8), for: next, current: scope()), .updated)
    XCTAssertEqual(a.receive(Data(try prefix().utf8), for: early, current: scope()), .ignored)
    XCTAssertEqual(a.snapshot(current: scope())?.seq, 2)
    XCTAssertEqual(try read(prefix(), reset: true), .needsFull)
    XCTAssertNil(a.snapshot(current: scope()))
  }

  func testReconnectDoesNotAdvanceClockAndRevocationHidesHistory() throws {
    try read(full)
    let q = try XCTUnwrap(a.begin(current: scope(), observedThrough: 55))
    a.offline(current: scope())
    let cached = try XCTUnwrap(a.snapshot(current: scope()))
    XCTAssertTrue(cached.offline)
    XCTAssertEqual(cached.measuredAt, "2030-01-01T00:00:05Z")
    XCTAssertEqual(a.receive(Data(delta.utf8), for: q, current: scope()), .ignored)
    XCTAssertEqual(a.snapshot(current: scope()), cached)
    let fresh = try XCTUnwrap(a.begin(current: scope(), observedThrough: 60))
    XCTAssertNil(fresh.afterSeq)
    XCTAssertEqual(a.receive(Data(full.utf8), for: fresh, current: scope()), .updated)
    XCTAssertEqual(a.snapshot(current: scope())?.offline, false)
    a.offline(current: scope())
    XCTAssertNil(a.snapshot(current: nil))
    XCTAssertNil(a.snapshot(current: scope()))
    XCTAssertNil(a.begin(current: nil, observedThrough: 60))
  }

  func testScopeIsRequiredAtStartFinishAndDisplay() throws {
    let changes: [View.Scope?] = [nil, scope(reg: UUID()), scope(mapping: UUID()), scope(grant: UUID()),
                                 scope(viewer: "other"), scope(since: 21), scope("mac-b")]
    for next in changes {
      try read(full, reset: true)
      let ref = try XCTUnwrap(a.snapshot(current: scope())?.events.first?.reference)
      let q = try XCTUnwrap(a.begin(current: scope(), observedThrough: 55))
      XCTAssertEqual(a.receive(Data(delta.utf8), for: q, current: next), .ignored)
      XCTAssertNil(a.snapshot(current: next))
      XCTAssertNil(a.begin(current: next, observedThrough: 55, reference: ref))
      XCTAssertNil(a.snapshot(current: scope()))
    }
  }

  func testIndependentDevicesAndReferences() throws {
    let b = View(deviceID: "mac-b")
    let second = full.replacingOccurrences(of: "mac-a", with: "mac-b")
    let other = scope("mac-b")
    try read(full)
    try read(second, on: b, using: other)
    let ref = try XCTUnwrap(a.snapshot(current: scope())?.events.last?.reference)
    XCTAssertNil(b.begin(current: other, observedThrough: 50, reference: ref))
    XCTAssertEqual(b.snapshot(current: other)?.events.last?.reference.deviceID, "mac-b")
    let q = try XCTUnwrap(a.begin(current: scope(), observedThrough: 50, reference: ref))
    XCTAssertNil(q.afterSeq)
    let fact = try XCTUnwrap(a.snapshot(current: scope())?.events.last)
    XCTAssertEqual(a.receive(Data(full.utf8), for: q, current: scope()), .resolved(fact))
    try read(unavailable, ref: ref)
    XCTAssertNil(a.snapshot(current: scope()))
    XCTAssertEqual(b.snapshot(current: other)?.events.count, 2)
    try read(full, on: b, using: other, reset: true)
    XCTAssertNil(b.snapshot(current: other))
  }

  func testCannotReuseReferenceAcrossRenewalOrRetention() throws {
    try read(full)
    let old = try XCTUnwrap(a.snapshot(current: scope())?.events.first?.reference)
    let changed = scope(reg: UUID(), mapping: UUID(), grant: UUID())
    try read(full, using: changed)
    XCTAssertNil(a.begin(current: changed, observedThrough: 50, reference: old))
    let current = try XCTUnwrap(a.snapshot(current: changed)?.events.first?.reference)
    let trimmed = try edit(full) { $0["retained_after"] = 1; $0["events"] = Array(($0["events"] as! [Any]).suffix(1)) }
    XCTAssertEqual(try read(trimmed, using: changed, ref: current), .notRetained)
    XCTAssertNil(a.begin(current: changed, observedThrough: 50, reference: current))
    XCTAssertEqual(a.snapshot(current: changed)?.events.map(\.reference.seq), [2])
  }

  func testMissingConsentWindowOrRosterCannotBeInferredFromJSON() throws {
    for s in [scope(actors: ["actor-31"]), scope(cases: ["case-18"]), scope(since: 25)] {
      try read(full, using: s)
      XCTAssertNil(a.snapshot(current: s))
    }
    try read(full, until: 36)
    XCTAssertNil(a.snapshot(current: scope()))
    let renewed = scope(since: 25)
    try read(edit(full) { $0["retained_after"] = 1; $0["events"] = Array(($0["events"] as! [Any]).suffix(1)) },
             using: renewed)
    XCTAssertEqual(a.snapshot(current: renewed)?.events.map(\.observedAt), [37])
  }

  func testInvalidOrMissingEvidenceIsNeverPublished() throws {
    let invalid = [
      ("actor-32", "actor-31"), ("readback", "executed"), ("case-17", "case-0"),
      ("2030-01-01", "2030-02-29"), ("00:00:05", "00:00:00"),
      (#""source_revision":2"#, #""source_revision":0"#),
      (#""observed_at":37"#, #""observed_at":22"#),
      (#""ref":{"device_id":"mac-a""#, #""ref":{"device_id":"mac-b""#),
      (#""ref":{"device_id":"mac-a","seq":2"#, #""ref":{"device_id":"mac-a","seq":1"#),
      (#""observer_id":"actor-32","#, ""),
      (#""retained_after":0"#, #""retained_after":0,"retained_after":1"#),
      (#""seq":2"#, #""seq":2.0"#)
    ]
    for (from, to) in invalid {
      let sample = full.replacingOccurrences(of: from, with: to)
      XCTAssertNotEqual(sample, full)
      try read(sample, reset: true)
      XCTAssertNil(a.snapshot(current: scope()), from)
    }
  }

  func testGapDuplicateOrderAndHeaderCannotPartiallyReplace() throws {
    let rows = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(full.utf8)) as? [String: Any])?["events"] as? [Any])
    for bad in [[rows[1]], [rows[0], rows[0]], [rows[1], rows[0]], []] {
      try read(edit(full) { $0["events"] = bad }, reset: true)
      XCTAssertNil(a.snapshot(current: scope()))
    }
    try read(prefix())
    try read(edit(delta) { $0["events"] = [] })
    XCTAssertNil(a.snapshot(current: scope()))
    try read(full)
    try read(edit(delta) { $0["events"] = []; $0["measured_at"] = "2030-01-01T00:00:06Z" })
    XCTAssertNil(a.snapshot(current: scope()))
  }

  func testWrongModeAndConflictingReRead() throws {
    try read(delta)
    XCTAssertNil(a.snapshot(current: scope()))
    try read(full)
    let ref = try XCTUnwrap(a.snapshot(current: scope())?.events.last?.reference)
    let changed = full.replacingOccurrences(of: #""source_revision":2"#, with: #""source_revision":3"#)
    XCTAssertEqual(try read(changed, ref: ref), .needsFull)
    XCTAssertNil(a.snapshot(current: scope()))
  }

  func testLatePriorRegistrationCannotEvenDiscardNewerScope() throws {
    let old = scope()
    let pending = try XCTUnwrap(a.begin(current: old, observedThrough: 50))
    let replacement = scope(reg: UUID(), mapping: UUID(), grant: UUID(), since: 25)
    let page = try edit(full) { $0["retained_after"] = 1; $0["events"] = Array(($0["events"] as! [Any]).suffix(1)) }
    try read(page, using: replacement)
    XCTAssertEqual(a.receive(Data(full.utf8), for: pending, current: old), .ignored)
    XCTAssertEqual(a.snapshot(current: replacement)?.events.map(\.observedAt), [37])
  }

  func testEmptyDeltaCannotBlessAnObservationFromItsFuture() throws {
    try read(full)
    let empty = try edit(delta) { $0["events"] = [] }
    try read(empty, until: 30)
    XCTAssertNil(a.snapshot(current: scope()))
  }

  func testRevocationBetweenStartAndFinishThenRegrantAndRead() throws {
    try read(full)
    let old = try XCTUnwrap(a.begin(current: scope(), observedThrough: 50))
    a.updateScope(nil)
    a.updateScope(scope())
    XCTAssertEqual(a.receive(Data(delta.utf8), for: old, current: scope()), .ignored)
    XCTAssertNil(a.snapshot(current: scope()))
    XCTAssertEqual(try read(full), .updated)
    let fresh = try XCTUnwrap(a.begin(current: scope(), observedThrough: 50))
    XCTAssertEqual(a.receive(Data(unavailable.utf8), for: fresh, current: scope()), .hidden)
    XCTAssertNil(a.snapshot(current: scope()))
    XCTAssertNil(a.begin(current: scope(actors: []), observedThrough: 50))
    XCTAssertNil(a.begin(current: scope(cases: []), observedThrough: 50))
  }

  func testClocksAndRetentionAcrossBatches() throws {
    for field in ["observed", "utc", "missing", "floor"] {
      let store = View(deviceID: "mac-a")
      try read(prefix(), on: store)
      let sample: String
      switch field {
      case "observed": sample = delta.replacingOccurrences(of: #""observed_at":37"#, with: #""observed_at":23"#)
      case "utc": sample = delta.replacingOccurrences(of: "00:00:05", with: "00:00:00")
      case "missing": sample = try edit(delta) { $0["seq"] = 3 }
      default: sample = try edit(delta) { $0["retained_after"] = 2; $0["events"] = [] }
      }
      XCTAssertEqual(try read(sample, on: store), .needsFull)
      XCTAssertNil(store.snapshot(current: scope()))
    }
  }
}
