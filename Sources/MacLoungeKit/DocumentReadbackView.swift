import Foundation

/// One serialized, in-memory consumer per source device. The authenticated local adapter
/// supplies the live scope at every boundary. Neither a response nor a reference is a grant.
public final class DocumentReadbackView {
  /// Opaque local identities for the registration, its verified roster binding and consent epoch.
  /// Rotate on replacement or reissue. Pass nil if any current check (including expiry) fails.
  public struct Scope: Equatable, Sendable {
    let source, reader: String
    let registration, roster, consent: UUID
    let since: Int64
    let actors, cases: Set<String>

    public init(source: String, reader: String, registration: UUID, roster: UUID, consent: UUID,
                since: Int64, actors: Set<String>, cases: Set<String>) {
      self.source = source
      self.reader = reader
      self.registration = registration
      self.roster = roster
      self.consent = consent
      self.since = since
      self.actors = actors
      self.cases = cases
    }
  }

  public struct Reference: Equatable, Sendable {
    public let deviceID: String
    public let seq: UInt64
    fileprivate let epoch: UUID
  }

  public struct Event: Equatable, Sendable {
    public let reference: Reference
    public let executorID, observerID, caseID: String
    public let sourceRevision, observedAt: Int64
    public let measuredAt: String
  }

  public struct Snapshot: Equatable, Sendable {
    public let deviceID: String
    public let seq, retainedAfter: UInt64
    public let measuredAt: String
    public let events: [Event]
    public fileprivate(set) var offline: Bool
  }

  /// afterSeq is a cross-check, not a replacement for the host's original scoped cursor.
  public struct Request: Equatable, Sendable {
    public let afterSeq: UInt64?
    fileprivate let id = UUID()
    fileprivate let observedThrough: Int64
    fileprivate let reference: Reference?
  }

  public enum Update: Equatable, Sendable {
    case updated, resolved(Event), notRetained, needsFull, hidden, ignored
  }

  private let deviceID: String
  private var scope: Scope?
  private var epoch = UUID()
  private var pending: Request?
  private var page: Snapshot?
  // Reject rollback within an epoch even after discarding an invalid page.
  private var watermark: (seq: UInt64, floor: UInt64, time: String, observed: Int64)?

  public init(deviceID: String) { self.deviceID = deviceID }

  /// Also call on every scope change, including a short interruption between polls.
  public func updateScope(_ current: Scope?) {
    let next = current.flatMap { s in
      s.source == deviceID && Self.identifier(s.source) && Self.identifier(s.reader)
        && !s.actors.isEmpty && !s.cases.isEmpty ? s : nil
    }
    guard next != scope else { return }
    scope = next
    discard()
    watermark = nil
  }

  private func discard() {
    pending = nil
    page = nil
    epoch = UUID()
  }

  public func snapshot(current: Scope?) -> Snapshot? {
    updateScope(current)
    return page
  }

  public func offline(current: Scope?) {
    updateScope(current)
    pending = nil
    page?.offline = true
  }

  /// observedThrough is the host's query time in the receipt clock, not the UTC measurement.
  /// A reference is checked against a fresh full response, never resolved from the cache alone.
  public func begin(current: Scope?, observedThrough: Int64, full: Bool = false,
                    reference: Reference? = nil) -> Request? {
    updateScope(current)
    guard let scope else { return nil }
    guard observedThrough >= scope.since else { discard(); return nil }
    if let reference, page?.events.contains(where: { $0.reference == reference }) != true { return nil }
    let resume = !full && reference == nil && page?.offline == false
    let request = Request(afterSeq: resume ? page?.seq : nil, observedThrough: observedThrough, reference: reference)
    pending = request
    return request
  }

  public func receive(_ data: Data, for request: Request, current: Scope?) -> Update {
    receive(data, for: request, current: current) { _ in true }
  }

  // Validate optional appointment evidence before advancing the event watermark.
  func receive(_ data: Data, for request: Request, current: Scope?,
               validating: (Snapshot) -> Bool) -> Update {
    // A superseded callback cannot reset a newer registration or invalidate its pending read.
    guard pending == request else { return .ignored }
    updateScope(current)
    guard let scope, pending == request else { return .ignored }
    pending = nil
    let decoder = JSONDecoder()
    guard Self.validTokens(data), let status = try? decoder.decode(Header.self, from: data).status,
          status != "unavailable" else { discard(); return .hidden }
    if status == "gone" {
      // This cursor is strictly below the new retention boundary.
      if let after = request.afterSeq, after < UInt64.max { watermark?.floor = after + 1 }
      discard()
      return .needsFull
    }
    guard status == (request.afterSeq == nil ? "full" : "delta"),
          let wire = try? decoder.decode(Page.self, from: data),
          let next = validated(wire, request, scope), validating(next) else {
      discard()
      return .needsFull
    }
    page = next
    watermark = (next.seq, next.retainedAfter, next.measuredAt,
                 next.events.last?.observedAt ?? watermark?.observed ?? scope.since)
    guard let reference = request.reference else { return .updated }
    guard let event = next.events.first(where: { $0.reference == reference }) else { return .notRetained }
    return .resolved(event)
  }

  private func validated(_ wire: Page, _ request: Request, _ scope: Scope) -> Snapshot? {
    let floor = wire.retained_after
    guard wire.device_id == deviceID, wire.seq > 0, floor <= wire.seq,
          Self.utc(wire.measured_at) else { return nil }
    if let old = watermark {
      guard old.observed <= request.observedThrough, wire.seq >= old.seq,
            floor >= old.floor, wire.measured_at >= old.time,
            wire.seq != old.seq || wire.measured_at == old.time else { return nil }
    }
    let start = request.afterSeq ?? floor
    guard floor <= start, start <= wire.seq, UInt64(wire.events.count) == wire.seq - start else { return nil }
    var events = [Event]()
    if let after = request.afterSeq {
      guard let page, page.seq == after else { return nil }
      events = page.events.filter { $0.reference.seq > floor }
    }
    var through = start
    for row in wire.events {
      through += 1
      guard row.kind == "readback", row.seq == through, row.ref.seq == through, row.ref.device_id == deviceID,
            row.source_revision > 0, row.executor_id != row.observer_id,
            scope.actors.contains(row.executor_id), scope.actors.contains(row.observer_id),
            scope.cases.contains(row.case_id), Self.publicID(row.executor_id, "actor-"),
            Self.publicID(row.observer_id, "actor-"), Self.publicID(row.case_id, "case-"),
            row.observed_at >= scope.since, row.observed_at <= request.observedThrough,
            Self.utc(row.measured_at), row.measured_at <= wire.measured_at else { return nil }
      if let previous = events.last {
        guard previous.measuredAt <= row.measured_at, previous.observedAt <= row.observed_at else { return nil }
      }
      let event = Event(reference: Reference(deviceID: deviceID, seq: through, epoch: epoch),
                        executorID: row.executor_id, observerID: row.observer_id, caseID: row.case_id,
                        sourceRevision: row.source_revision, observedAt: row.observed_at, measuredAt: row.measured_at)
      if let old = page, through <= old.seq {
        guard through > old.retainedAfter, old.events[Int(through - old.retainedAfter - 1)] == event else { return nil }
      } else if let old = watermark, through > old.seq {
        guard event.measuredAt >= old.time, event.observedAt >= old.observed else { return nil }
      }
      events.append(event)
    }
    guard UInt64(events.count) == wire.seq - floor,
          events.isEmpty || events.last?.measuredAt == wire.measured_at else { return nil }
    return Snapshot(deviceID: deviceID, seq: wire.seq, retainedAfter: floor, measuredAt: wire.measured_at,
                    events: events, offline: false)
  }

  private struct Header: Decodable { let status: String }
  private struct Page: Decodable {
    let device_id, measured_at: String
    let seq, retained_after: UInt64
    let events: [Row]
  }
  private struct Row: Decodable {
    struct Ref: Decodable {
      let device_id: String
      let seq: UInt64
    }
    let kind, measured_at, executor_id, observer_id, case_id: String
    let observed_at, source_revision: Int64
    let seq: UInt64
    let ref: Ref
  }

  private static let identifierPattern = try? Regex("[A-Za-z0-9][A-Za-z0-9_-]{0,127}")
  private static let instantPattern = try? Regex("[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")

  private static func identifier(_ value: String) -> Bool {
    guard let identifierPattern else { return false }
    return value.wholeMatch(of: identifierPattern) != nil
  }

  private static func publicID(_ value: String, _ prefix: String) -> Bool {
    guard value.hasPrefix(prefix), let n = UInt64(value.dropFirst(prefix.count)), n > 0 else { return false }
    return value == prefix + String(n)
  }

  // Same proleptic calendar and second precision as team.v1.
  private static func utc(_ value: String) -> Bool {
    guard let instantPattern, value.wholeMatch(of: instantPattern) != nil else { return false }
    let p = value.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    let y = p[0], m = p[1]
    guard y > 0, (1...12).contains(m) else { return false }
    let leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
    let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    return (1...days[m - 1]).contains(p[2]) && p[3] < 24 && p[4] < 60 && p[5] < 60
  }

  // The Rust projection emits unescaped ASCII identifiers, UTC strings and integer tokens.
  // Check ambiguity before JSONDecoder can collapse repeated members or coerce whole floats.
  private static func validTokens(_ data: Data) -> Bool {
    var keys = [Set<Data>]()
    var i = data.startIndex
    while i < data.endIndex {
      let b = data[i]
      i += 1
      switch b {
      case UInt8(ascii: "{"): keys.append([])
      case UInt8(ascii: "}"): guard keys.popLast() != nil else { return false }
      case UInt8(ascii: "\""):
        let start = i
        while i < data.endIndex && data[i] != UInt8(ascii: "\"") {
          guard data[i] < 128 && data[i] != UInt8(ascii: "\\") else { return false }
          i += 1
        }
        guard i < data.endIndex else { return false }
        let end = i
        i += 1
        while i < data.endIndex && [9, 10, 13, 32].contains(data[i]) { i += 1 }
        if i < data.endIndex && data[i] == UInt8(ascii: ":") {
          guard !keys.isEmpty, keys[keys.count - 1].insert(data[start..<end]).inserted else { return false }
        }
      case 9, 10, 13, 32, 48...57, UInt8(ascii: ","), UInt8(ascii: "-"),
           UInt8(ascii: ":"), UInt8(ascii: "["), UInt8(ascii: "]"): break
      default: return false
      }
    }
    return keys.isEmpty
  }
}
