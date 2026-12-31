import Foundation
import XCTest
@testable import MacLoungeKit

final class CottageEvidenceIndexTests: XCTestCase {
  typealias Index = CottageEvidenceIndex
  typealias JSON = [String: Any]
  let index = Index()
  let cache = Index.Key(deviceID: "mac-a", stream: .cache)
  let document = Index.Key(deviceID: "mac-a", stream: .document)
  let registration = UUID(), roster = UUID(), consent = UUID(), setup = UUID(), grant = UUID()
  let publication = UUID(), connection = UUID()
  let researcher = Index.Assignment(agentID: "actor-11", assignmentID: "assignment-51", role: .researcher)
  let reviewer = Index.Assignment(agentID: "actor-12", assignmentID: "assignment-52", role: .reviewer)
  let executor = Index.Assignment(agentID: "actor-31", assignmentID: "assignment-71", role: .executor)
  let observer = Index.Assignment(agentID: "actor-32", assignmentID: "assignment-72", role: .observer)

  func live(_ key: Index.Key, registration: UUID? = nil, roster: UUID? = nil, consent: UUID? = nil,
            publication: UUID? = nil, assignments: Set<Index.Assignment>? = nil,
            connection: UUID? = nil, offline: Bool = false, now: Int64 = 30, since: Int64 = 9,
            revision: Int64 = 2, setup: UUID? = nil, grant: UUID? = nil) -> Index.Current {
    let isCache = key.stream == .cache
    let members = assignments ?? (isCache ? [researcher, reviewer] : [executor, observer])
    let subject = isCache ? "case-21" : "case-17"
    let channel = DocumentReadbackView.Scope(source: key.deviceID, reader: "phone",
      registration: registration ?? self.registration, roster: roster ?? self.roster,
      consent: consent ?? self.consent, since: since, actors: Set(members.map(\.agentID)), cases: [subject])
    let source = Index.Source(publication: publication ?? self.publication, revision: revision, assignments: members)
    let feed: Index.Feed = isCache ? .cache(setup: setup ?? self.setup, grant: grant ?? self.grant) : .document
    let scope = Index.Scope(channel: channel, feed: feed, sources: [subject: source], expires: 40)
    return Index.Current(scope: scope, connection: offline ? nil : (connection ?? self.connection), now: now)
  }

  let time = "2030-01-01T00:00:11Z"
  func point(_ stream: String, _ device: String = "mac-a") -> JSON {
    ["device_id": device, "stream": stream, "seq": 1]
  }
  func person(_ assignment: Index.Assignment, _ stream: String, _ device: String = "mac-a") -> JSON {
    ["agent_id": assignment.agentID, "assignment_id": assignment.assignmentID,
     "roles": [assignment.role.rawValue], "evidence": [point(stream, device)]]
  }
  func page(_ key: Index.Key, delta: Bool = false, change: (inout JSON) -> Void = { _ in }) throws -> Data {
    let device = key.deviceID
    var root: JSON = ["device_id": device, "seq": 1, "retained_after": 0,
                      "measured_at": time, "status": delta ? "delta" : "full"]
    var event: JSON = ["seq": 1, "source_revision": 2, "measured_at": time]
    if key.stream == .cache {
      root["agents"] = [person(researcher, "cache", device)]
      root["redacted"] = [Int]()
      event["kind"] = "cache_read"
      event["ref"] = point("cache", device)
      event["case_id"] = "case-21"
      event["agent_id"] = "actor-11"
      event["role"] = "researcher"
    } else {
      root["agents"] = [person(executor, "document", device), person(observer, "document", device)]
      event["kind"] = "readback"
      event["ref"] = ["device_id": device, "seq": 1]
      event["case_id"] = "case-17"
      event["executor_id"] = "actor-31"
      event["observer_id"] = "actor-32"
      event["observed_at"] = 24
    }
    root["events"] = delta ? [] : [event]
    change(&root)
    return try JSONSerialization.data(withJSONObject: root, options: .sortedKeys)
  }
  @discardableResult
  func ingest(_ key: Index.Key, _ current: Index.Current, frame: UInt64 = 1) throws -> Index.Snapshot {
    let request = try XCTUnwrap(index.begin(key, frame: frame, current: current, full: true))
    XCTAssertNil(request.acceptedReply)
    XCTAssertEqual(index.receive(try page(key), for: request, current: current), .updated)
    return try XCTUnwrap(index.snapshot(key, current: current))
  }

  func testSameLocationNumberDoesNotJoinStreamsOrDevices() throws {
    let other = Index.Key(deviceID: "mac-b", stream: .cache)
    let a = try ingest(cache, live(cache))
    let b = try ingest(other, live(other, connection: UUID()))
    let doc = try ingest(document, live(document), frame: 3)
    XCTAssertEqual(a.assignments.map(\.assignment), [researcher])
    XCTAssertEqual(doc.assignments.map(\.assignment), [observer])
    XCTAssertEqual(doc.events.first?.action, .readback(executor: .mac, observedAt: 24))
    XCTAssertEqual(doc.events.first?.measuredAt, time)
    XCTAssertNotEqual(a.events.first, b.events.first)
    XCTAssertNotEqual(a.agents.first?.id, b.agents.first?.id)
    let reference = try XCTUnwrap(a.events.first)
    XCTAssertNil(index.begin(document, frame: 4, current: live(document), checking: reference))
    XCTAssertNil(index.begin(other, frame: 5, current: live(other), checking: reference))
    index.refresh(cache, current: nil)
    XCTAssertNil(index.snapshot(cache, current: live(cache)))
    XCTAssertEqual(index.snapshot(document, current: live(document)), doc)
  }

  func testAcknowledgementUsesActualFrameAndReplacingTheEntireRosterCanRemoveTheLastRole() throws {
    let current = live(cache)
    try ingest(cache, current, frame: 41)
    let next = try XCTUnwrap(index.begin(cache, frame: 48, current: current))
    XCTAssertEqual(next.acceptedReply, 41)
    XCTAssertEqual(next.afterSeq, 1)
    let removed = try page(cache, delta: true) { $0["agents"] = [JSON]() }
    XCTAssertEqual(index.receive(removed, for: next, current: current), .updated)
    let snapshot = try XCTUnwrap(index.snapshot(cache, current: current))
    XCTAssertTrue(snapshot.agents.isEmpty && snapshot.events.isEmpty)
    let stale = try XCTUnwrap(index.begin(cache, frame: 49, current: current))
    XCTAssertEqual(stale.acceptedReply, 48)
    XCTAssertEqual(index.receive(try page(cache, delta: true), for: stale, current: current), .needsFull)
    XCTAssertNil(index.snapshot(cache, current: current))
    XCTAssertNil(try XCTUnwrap(index.begin(cache, frame: 50, current: current)).acceptedReply)
  }

  func testLegacyPagesAndRosterAloneSupplyNoAnimalOrEvidence() throws {
    for key in [cache, document] {
      let current = live(key)
      let request = try XCTUnwrap(index.begin(key, frame: 11, current: current))
      let legacy = try page(key) { $0.removeValue(forKey: "agents") }
      XCTAssertEqual(index.receive(legacy, for: request, current: current), .updated)
      let snapshot = try XCTUnwrap(index.snapshot(key, current: current))
      XCTAssertTrue(snapshot.agents.isEmpty && snapshot.events.isEmpty)
      XCTAssertEqual(snapshot.seq, 1)
      XCTAssertEqual(snapshot.measuredAt, time)
    }
  }

  func testDisconnectedEvidenceIsHistoricalOnlyAndNewPipeStartsFull() throws {
    let initial = live(cache)
    let first = try ingest(cache, initial, frame: 10)
    let pending = try XCTUnwrap(index.begin(cache, frame: 14, current: initial))
    let offline = live(cache, offline: true, now: 31)
    let last = try XCTUnwrap(index.snapshot(cache, current: offline))
    XCTAssertTrue(last.offline)
    XCTAssertEqual(last.measuredAt, first.measuredAt)
    XCTAssertNil(index.begin(cache, frame: 15, current: offline))
    let current = live(cache, connection: UUID(), now: 32)
    let next = try XCTUnwrap(index.begin(cache, frame: 1, current: current))
    XCTAssertNil(next.acceptedReply)
    XCTAssertNil(next.afterSeq)
    XCTAssertEqual(index.receive(try page(cache, delta: true), for: pending, current: initial), .ignored)
    XCTAssertEqual(index.receive(try page(cache), for: next, current: current), .updated)
    XCTAssertFalse(try XCTUnwrap(index.snapshot(cache, current: current)).offline)
    XCTAssertNil(index.begin(cache, frame: 2, current: current, checking: first.events[0]))
    XCTAssertNil(index.snapshot(cache, current: nil))
  }

  func testRegistrationRosterPublicationAndEachPermissionChangeInvalidatePendingAndOldReferences() throws {
    let original = live(cache)
    for changed in [live(cache, registration: UUID()), live(cache, roster: UUID()), live(cache, consent: UUID()),
                    live(cache, publication: UUID()), live(cache, setup: UUID()), live(cache, grant: UUID()),
                    live(cache, assignments: [researcher])] {
      index.refresh(cache, current: nil)
      let prior = try ingest(cache, original)
      let old = try XCTUnwrap(index.begin(cache, frame: 3, current: original))
      XCTAssertNil(index.snapshot(cache, current: changed))
      let new = try XCTUnwrap(index.begin(cache, frame: 4, current: changed))
      XCTAssertNil(new.acceptedReply)
      XCTAssertEqual(index.receive(try page(cache), for: new, current: changed), .updated)
      XCTAssertEqual(index.receive(Data(#"{"status":"unavailable"}"#.utf8), for: old, current: original), .ignored)
      XCTAssertEqual(index.snapshot(cache, current: changed)?.events.count, 1)
      XCTAssertNil(index.begin(cache, frame: 5, current: changed, checking: prior.events[0]))
    }
  }

  func testRevocationBetweenRequestAndReturnAndLossDuringOfflineHideHistory() throws {
    let current = live(document)
    try ingest(document, current)
    let request = try XCTUnwrap(index.begin(document, frame: 2, current: current))
    XCTAssertEqual(index.receive(try page(document, delta: true), for: request, current: nil), .ignored)
    XCTAssertNil(index.snapshot(document, current: current))
    XCTAssertNil(index.begin(document, frame: 3, current: nil))
    try ingest(document, current, frame: 4)
    XCTAssertNil(index.snapshot(document, current: live(document, offline: true, now: 40)))
    XCTAssertNil(index.begin(document, frame: 5, current: live(document, now: 40)))
    XCTAssertNil(index.snapshot(document, current: current))
  }

  func testOnlyFreshFullCanConfirmAnIndependentlySelectedEntry() throws {
    let current = live(cache)
    let value = try ingest(cache, current)
    let entry = try XCTUnwrap(value.events.first)
    let confirmation = try XCTUnwrap(index.begin(cache, frame: 4, current: current, checking: entry))
    XCTAssertNil(confirmation.acceptedReply)
    XCTAssertEqual(index.receive(try page(cache), for: confirmation, current: current), .confirmed)
    func matches(_ reg: UUID, _ origin: UUID, _ subject: String = "case-21", _ revision: Int64 = 2) -> Bool {
      index.matches(entry, registration: reg, publication: origin, caseID: subject,
                    revision: revision, current: current)
    }
    XCTAssertTrue(matches(registration, publication))
    XCTAssertFalse(matches(UUID(), publication))
    XCTAssertFalse(matches(registration, UUID()))
    XCTAssertFalse(matches(registration, publication, "case-22"))
    XCTAssertFalse(matches(registration, publication, "case-21", 3))
    let old = try XCTUnwrap(index.begin(cache, frame: 6, current: current, checking: entry))
    let shrunk = try page(cache) { $0["agents"] = [] }
    XCTAssertEqual(index.receive(shrunk, for: old, current: current), .updated)
    XCTAssertTrue(try XCTUnwrap(index.snapshot(cache, current: current)).events.isEmpty)
    XCTAssertNil(index.begin(cache, frame: 7, current: current, checking: entry))
    XCTAssertFalse(matches(registration, publication))
  }

  func testMissingOrMixedRightsCannotBeCreatedFromAnAgentList() throws {
    XCTAssertNil(index.begin(cache, frame: 1, current: live(document)))
    XCTAssertNil(index.begin(cache, frame: 2, current: live(cache, assignments: [])))
    let duplicate = Index.Assignment(agentID: "actor-12", assignmentID: "assignment-51", role: .reviewer)
    XCTAssertNil(index.begin(cache, frame: 3, current: live(cache, assignments: [researcher, duplicate])))
    let conflicting = Index.Assignment(agentID: "actor-11", assignmentID: "assignment-53", role: .researcher)
    XCTAssertNil(index.begin(cache, frame: 4, current: live(cache, assignments: [researcher, conflicting])))
    let current = live(cache, assignments: [reviewer])
    let request = try XCTUnwrap(index.begin(cache, frame: 5, current: current))
    XCTAssertEqual(index.receive(try page(cache), for: request, current: current), .needsFull)
    XCTAssertNil(index.snapshot(cache, current: current))
  }

  func testInvalidCitationsFailAtomically() throws {
    let live = live(cache)
    let correct = person(researcher, "cache")
    let p = point("cache")
    let invalid: [(String, Any)] = [
      ("roles", []), ("roles", ["researcher", "reviewer"]), ("roles", ["researcher", "researcher"]),
      ("roles", ["owner"]), ("agent_id", "actor-12"), ("agent_id", "actor-011"),
      ("assignment_id", "assignment-52"), ("assignment_id", "assignment-051"),
      ("evidence", []), ("evidence", [p,p]), ("evidence", [point("document")]),
      ("evidence", [point("cache", "mac-b")]), ("evidence", [["seq": 2, "device_id": "mac-a", "stream": "cache"]])
    ]
    var pages = try invalid.map { key, value in
      try page(cache) { root in
        var member = correct
        member[key] = value
        root["agents"] = [member]
      }
    }
    pages.append(try page(cache) { $0["agents"] = [correct,correct] })
    for payload in pages {
      index.refresh(cache, current: nil)
      try ingest(cache, live)
      let request = try XCTUnwrap(index.begin(cache, frame: 2, current: live, full: true))
      XCTAssertEqual(index.receive(payload, for: request, current: live), .needsFull)
      XCTAssertNil(index.snapshot(cache, current: live))
    }
  }

  func testDocumentRequiresBothAppointmentsAndOriginalObservationAfterConsent() throws {
    for current in [live(document, since: 24), live(document, revision: 3), live(document, now: 23)] {
      let request = try XCTUnwrap(index.begin(document, frame: 1, current: current))
      XCTAssertEqual(index.receive(try page(document), for: request, current: current), .needsFull)
      XCTAssertNil(index.snapshot(document, current: current))
      index.refresh(document, current: nil)
    }
    let current = live(document)
    let request = try XCTUnwrap(index.begin(document, frame: 2, current: current))
    let partial = try page(document) { $0["agents"] = [person(observer, "document")] }
    XCTAssertEqual(index.receive(partial, for: request, current: current), .updated)
    let last = try XCTUnwrap(index.snapshot(document, current: current))
    XCTAssertTrue(last.events.isEmpty && last.agents.isEmpty)
  }

  func testOnlyLatestRequestCanAdvanceTheSameConnection() throws {
    let current = live(cache)
    let early = try XCTUnwrap(index.begin(cache, frame: 7, current: current))
    let latest = try XCTUnwrap(index.begin(cache, frame: 8, current: current))
    XCTAssertNil(index.begin(cache, frame: 7, current: current))
    XCTAssertEqual(index.receive(try page(cache), for: early, current: current), .ignored)
    XCTAssertEqual(index.receive(try page(cache), for: latest, current: current), .updated)
    XCTAssertEqual(index.receive(Data(#"{"status":"gone"}"#.utf8), for: latest, current: current), .ignored)
    let after = try XCTUnwrap(index.begin(cache, frame: 9, current: current))
    XCTAssertEqual(after.acceptedReply, 8)
    XCTAssertEqual(index.receive(Data(#"{"status":"gone"}"#.utf8), for: after, current: current), .needsFull)
    XCTAssertNil(index.snapshot(cache, current: current))
    let retry = try XCTUnwrap(index.begin(cache, frame: 10, current: current))
    XCTAssertNil(retry.acceptedReply)
    XCTAssertEqual(index.receive(try page(cache), for: retry, current: current), .needsFull)
    XCTAssertNil(index.snapshot(cache, current: current))
  }

  func testDocumentCannotConsumeAnEmptyCachePageOrRegressingLedgerTime() throws {
    let current = live(document)
    try ingest(document, current)
    let request = try XCTUnwrap(index.begin(document, frame: 2, current: current))
    let cross = try page(document, delta: true) { $0["redacted"] = [Int]() }
    XCTAssertEqual(index.receive(cross, for: request, current: current), .needsFull)
    XCTAssertNil(index.snapshot(document, current: current))
    try ingest(document, current, frame: 3)
    XCTAssertNil(index.snapshot(document, current: live(document, now: 29)))
    XCTAssertNil(index.snapshot(document, current: current))
  }

  func testInvalidNewerRoleDoesNotAdvanceTheValidatedEventWatermark() throws {
    let current = live(cache)
    try ingest(cache, current)
    let bad = try page(cache) { root in
      var rows = root["events"] as! [JSON]
      var next = rows[0]
      next["seq"] = 2
      next["ref"] = ["stream": "cache", "device_id": "mac-a", "seq": 2]
      rows.append(next)
      root["events"] = rows
      root["seq"] = 2
      root["agents"] = [person(reviewer, "cache")]
    }
    let request = try XCTUnwrap(index.begin(cache, frame: 3, current: current, full: true))
    XCTAssertEqual(index.receive(bad, for: request, current: current), .needsFull)
    XCTAssertNil(index.snapshot(cache, current: current))
    let fresh = try ingest(cache, current, frame: 4)
    XCTAssertEqual(fresh.events.map(\.seq), [1])
  }

  func testAFormerlyHiddenPointNeedsANewReferenceEvenIfItReturnsInAFullRead() throws {
    let current = live(cache)
    let old = try ingest(cache, current)
    let pending = try XCTUnwrap(index.begin(cache, frame: 2, current: current))
    let noAgents = try page(cache, delta: true) { $0["agents"] = [JSON]() }
    XCTAssertEqual(index.receive(noAgents, for: pending, current: current), .updated)
    XCTAssertTrue(try XCTUnwrap(index.snapshot(cache, current: current)).events.isEmpty)
    let returned = try ingest(cache, current, frame: 3)
    XCTAssertNil(index.begin(cache, frame: 4, current: current, checking: old.events[0]))
    XCTAssertNotNil(index.begin(cache, frame: 5, current: current, checking: returned.events[0]))
  }

  func testSameAgentInTwoAppointmentsGetsOneAnimalAndSeparatePositions() throws {
    let second = Index.Assignment(agentID: "actor-11", assignmentID: "assignment-54", role: .researcher)
    let channel = DocumentReadbackView.Scope(source: "mac-a", reader: "phone", registration: registration,
      roster: roster, consent: consent, since: 9, actors: ["actor-11"], cases: ["case-21","case-22"])
    let scope = Index.Scope(channel: channel, feed: .cache(setup: setup, grant: grant), sources: [
      "case-21": .init(publication: publication, revision: 2, assignments: [researcher]),
      "case-22": .init(publication: UUID(), revision: 2, assignments: [second])
    ], expires: 40)
    let current = Index.Current(scope: scope, connection: connection, now: 30)
    let payload = try page(cache) { root in
      var rows = root["events"] as! [JSON]
      var next = rows[0]
      let location: JSON = ["stream": "cache", "device_id": "mac-a", "seq": 2]
      next["seq"] = 2
      next["case_id"] = "case-22"
      next["ref"] = location
      rows.append(next)
      root["events"] = rows
      root["seq"] = 2
      var newRecord = person(second, "cache")
      newRecord["evidence"] = [location]
      root["agents"] = [person(researcher, "cache"), newRecord]
    }
    let request = try XCTUnwrap(index.begin(cache, frame: 1, current: current))
    XCTAssertEqual(index.receive(payload, for: request, current: current), .updated)
    let accepted = try XCTUnwrap(index.snapshot(cache, current: current))
    XCTAssertEqual(accepted.agents.count, 1)
    XCTAssertEqual(accepted.agents.first?.id.agentID, "actor-11")
    XCTAssertEqual(accepted.agents.first?.assignments.map(\.positions), [[1],[2]])
    XCTAssertEqual(accepted.events.map(\.assignment), [researcher,second])
    let swap = Data(String(decoding: payload, as: UTF8.self)
      .replacingOccurrences(of: "assignment-54", with: "assignment-51").utf8)
    let next = try XCTUnwrap(index.begin(cache, frame: 2, current: current, full: true))
    XCTAssertEqual(index.receive(swap, for: next, current: current), .needsFull)
    XCTAssertNil(index.snapshot(cache, current: current))
  }
}
