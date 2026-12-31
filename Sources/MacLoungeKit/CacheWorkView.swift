import Foundation

/// One serialized local reader per device. Only feed authenticated cache-readback
/// responses. The adapter verifies live rights before every call and passes nil on loss.
public final class CacheWorkView {
  public enum Role: String, Decodable, Sendable { case researcher, reviewer }
  public enum Vote: String, Decodable, Sendable { case agree, disagree }
  public enum Reason: String, Decodable, Sendable {
    case reproducible = "Reproducible cache output"
    case inUse = "Candidate is still in use"
    case incomplete = "Candidate evidence is incomplete"
    case mismatch = "Candidate differs from the evidence"
    case required = "Candidate contains required data"
  }

  /// Independent local attestations. Rotate even for a re-share at the same revision.
  public struct Pair: Hashable, Sendable {
    let researcher, reviewer: String
    let permission: UUID
    public init(researcher: String, reviewer: String, permission: UUID) {
      self.researcher = researcher
      self.reviewer = reviewer
      self.permission = permission
    }
  }

  public struct Source: Equatable, Sendable {
    let binding: UUID
    let revision: Int64
    let roles: [String: Role]
    let pairs: Set<Pair>
    public init(binding: UUID, revision: Int64, roles: [String: Role], pairs: Set<Pair>) {
      self.binding = binding
      self.revision = revision
      self.roles = roles
      self.pairs = pairs
    }
  }

  public struct Scope: Equatable, Sendable {
    let channel: DocumentReadbackView.Scope
    let setup, cacheScope: UUID
    let sources: [String: Source]
    public init(channel: DocumentReadbackView.Scope, setup: UUID, cacheScope: UUID, sources: [String: Source]) {
      self.channel = channel
      self.setup = setup
      self.cacheScope = cacheScope
      self.sources = sources
    }
  }

  /// A cache position, never a document reference or an accepted_reply token.
  public struct Point: Equatable, Sendable {
    public let deviceID, measuredAt: String
    public let seq: UInt64
    fileprivate let epoch: UUID
  }
  public enum Activity: Equatable, Sendable {
    case read, opinion, review(Vote, Reason)
    // The item's actor and point are the designated reviewer's reply.
    case consultation(requester: String, request: Point, read: Point)
  }
  public struct Item: Equatable, Sendable {
    public let point: Point
    public let actorID, caseID: String
    public let role: Role
    public let sourceRevision: Int64
    public let activity: Activity
  }
  public struct Snapshot: Equatable, Sendable {
    public let deviceID, measuredAt: String
    public let seq, retainedAfter: UInt64
    public let items: [Item]
    public fileprivate(set) var offline: Bool
  }
  public struct Request: Equatable, Sendable {
    public let afterSeq: UInt64?
    fileprivate let id = UUID()
    fileprivate let reference: Item?
  }
  public enum Missing: String, Decodable, Sendable {
    case measurement = "cache_work_measurement", source = "cache_work_source"
  }
  public enum Update: Equatable, Sendable {
    case updated, resolved(Item), noLongerVisible, unavailable(Missing?), needsFull, ignored
  }

  private let deviceID: String
  private var scope: Scope?
  private var pending: Request?
  private var snapshot: Snapshot?
  private var rows = [Row]()
  private var epoch = UUID()
  private var watermark: (seq: UInt64, floor: UInt64, time: String)?

  public init(deviceID: String) { self.deviceID = deviceID }

  private func discard() {
    pending = nil
    rows = []
    snapshot = nil
    epoch = UUID()
  }

  /// Report brief interruptions too. Never reconstruct an epoch from public fields.
  public func updateScope(_ current: Scope?) {
    let next = current.flatMap { s in
      let c = s.channel
      return c.source == deviceID && Self.identifier(c.source) && Self.identifier(c.reader)
        && !c.actors.isEmpty && !s.sources.isEmpty && c.cases.isSuperset(of: s.sources.keys) ? s : nil
    }
    guard next != scope else { return }
    discard()
    scope = next
    watermark = nil
  }

  public func snapshot(current: Scope?) -> Snapshot? {
    updateScope(current)
    return snapshot
  }

  public func offline(current: Scope?) {
    updateScope(current)
    pending = nil
    snapshot?.offline = true
  }

  /// Use the original accepted request frame on the same connection, never afterSeq as a cursor.
  public func begin(current: Scope?, full: Bool = false, reference: Point? = nil) -> Request? {
    updateScope(current)
    guard scope != nil else { return nil }
    let item = reference.flatMap { point in snapshot?.items.first { $0.point == point } }
    guard reference == nil || item != nil else { return nil }
    let resume = !full && item == nil && snapshot?.offline == false
    let request = Request(afterSeq: resume ? snapshot?.seq : nil, reference: item)
    pending = request
    return request
  }

  public func receive(_ data: Data, for request: Request, current: Scope?) -> Update {
    receive(data, for: request, current: current) { _ in true }
  }

  // Validate optional appointment evidence before advancing the event watermark.
  func receive(_ data: Data, for request: Request, current: Scope?,
               validating: (Snapshot) -> Bool) -> Update {
    guard pending == request else { return .ignored }
    updateScope(current)
    guard let scope, pending == request else { return .ignored }
    pending = nil
    let decoder = JSONDecoder()
    guard Self.unambiguous(data), let header = try? decoder.decode(Header.self, from: data) else {
      discard()
      return .needsFull
    }
    if header.status == "unavailable" {
      discard()
      return .unavailable(header.missing)
    }
    if header.status == "gone", let after = request.afterSeq, after < UInt64.max {
      watermark?.floor = after + 1
    }
    guard header.status == (request.afterSeq == nil ? "full" : "delta"), header.missing == nil,
          let page = try? decoder.decode(Page.self, from: data),
          let merged = merge(page, after: request.afterSeq),
          let items = project(merged, scope, floor: page.retained_after) else {
      discard()
      return .needsFull
    }
    let next = Snapshot(deviceID: deviceID, measuredAt: page.measured_at, seq: page.seq,
                        retainedAfter: page.retained_after, items: items, offline: false)
    guard validating(next) else { discard(); return .needsFull }
    rows = merged
    watermark = (page.seq, page.retained_after, page.measured_at)
    snapshot = next
    guard let prior = request.reference else { return .updated }
    return items.contains(prior) ? .resolved(prior) : .noLongerVisible
  }

  private func merge(_ page: Page, after: UInt64?) -> [Row]? {
    let floor = page.retained_after, end = page.seq, start = after ?? floor
    guard page.device_id == deviceID, end > 0, floor <= start, start <= end,
          Self.utc(page.measured_at), UInt64(page.events.count + page.redacted.count) == end - start
    else { return nil }
    if let w = watermark {
      guard floor >= w.floor, end >= w.seq, page.measured_at >= w.time,
            end > w.seq || page.measured_at == w.time else { return nil }
    }
    // Both lists are strictly ordered. Their disjoint union must cover the entire interval.
    var cursor = start
    var hidden = Set<UInt64>()
    for n in page.redacted {
      guard cursor < n, n <= end else { return nil }
      hidden.insert(n)
      cursor = n
    }
    cursor = start
    var merged = after == nil ? [] : rows.filter { $0.seq > floor }
    let old = Dictionary(uniqueKeysWithValues: rows.map { ($0.seq, $0) })
    for row in page.events {
      guard cursor < row.seq, row.seq <= end, !hidden.contains(row.seq),
            row.ref == Ref(stream: "cache", device_id: deviceID, seq: row.seq),
            Self.utc(row.measured_at), row.measured_at <= page.measured_at,
            row.seq != end || row.measured_at == page.measured_at,
            row.measured_at >= (merged.last?.measured_at ?? ""),
            old[row.seq].map({ $0 == row }) ?? true else { return nil }
      if let w = watermark, row.seq > w.seq && row.measured_at < w.time { return nil }
      cursor = row.seq
      merged.append(row)
    }
    // A redacted tail may be newer than the last visible event.
    return merged.isEmpty && end != floor ? nil : merged
  }

  private func project(_ rows: [Row], _ scope: Scope, floor: UInt64) -> [Item]? {
    func point(_ r: Row) -> Point {
      Point(deviceID: deviceID, measuredAt: r.measured_at, seq: r.seq, epoch: epoch)
    }
    var readers = [String: Set<String>]()
    var forecasters = [String: Set<String>]()
    var requests = [UInt64: Row]()
    var reads = [UInt64: (Row, Row)]()
    var result = [Item]()
    for r in rows {
      guard let source = scope.sources[r.case_id], source.revision == r.source_revision,
            r.source_revision > 0, Self.publicID(r.case_id, "case-"),
            scope.channel.actors.contains(r.agent_id), Self.publicID(r.agent_id, "actor-"),
            source.roles[r.agent_id] == r.role else { return nil }
      let activity: Activity
      switch r.kind {
      case "cache_read", "cache_opinion", "cache_review":
        guard r.peer_id == nil, r.previous == nil else { return nil }
        if r.kind == "cache_read" {
          readers[r.case_id, default: []].insert(r.agent_id)
        } else {
          guard floor > 0 || readers[r.case_id]?.contains(r.agent_id) == true else { return nil }
        }
        if r.kind == "cache_review" {
          guard r.role == .reviewer, let review = r.review else { return nil }
          activity = .review(review.vote, review.reason)
        } else {
          guard r.review == nil, r.kind == "cache_read" || r.role == .researcher else { return nil }
          if r.kind == "cache_opinion" { forecasters[r.case_id, default: []].insert(r.agent_id) }
          activity = r.kind == "cache_read" ? .read : .opinion
        }
      case "cache_review_requested":
        guard r.role == .researcher, r.review == nil, r.previous == nil, let peer = r.peer_id,
              peer != r.agent_id, scope.channel.actors.contains(peer), source.roles[peer] == .reviewer,
              source.pairs.contains(where: { $0.researcher == r.agent_id && $0.reviewer == peer })
        else { return nil }
        // AC checks both actual reads and the research opinion even after retention.
        // A hidden position is not evidence. Reject a chain if its missing prerequisites
        // could not fit before the retained window. Never synthesize an expired event.
        let prior = readers[r.case_id] ?? []
        let hasOpinion = forecasters[r.case_id]?.contains(r.agent_id) == true
        let missing = [prior.contains(r.agent_id), prior.contains(peer), hasOpinion].filter { !$0 }
        guard UInt64(missing.count) <= floor else { return nil }
        requests[r.seq] = r
        continue
      case "cache_review_opinion_read":
        guard r.role == .reviewer, r.review == nil, let previous = r.previous,
              let request = requests.removeValue(forKey: previous.seq), request.ref == previous,
              request.case_id == r.case_id, request.agent_id == r.peer_id, request.peer_id == r.agent_id
        else { return nil }
        reads[r.seq] = (request, r)
        continue
      case "cache_review_replied":
        guard r.role == .reviewer, r.review == nil, let previous = r.previous,
              let (request, read) = reads.removeValue(forKey: previous.seq), read.ref == previous,
              read.case_id == r.case_id, read.agent_id == r.agent_id, read.peer_id == r.peer_id
        else { return nil }
        activity = .consultation(requester: request.agent_id, request: point(request), read: point(read))
      default: return nil
      }
      result.append(Item(point: point(r), actorID: r.agent_id, caseID: r.case_id,
                         role: r.role, sourceRevision: r.source_revision, activity: activity))
    }
    return requests.isEmpty && reads.isEmpty ? result : nil
  }

  private struct Header: Decodable { let status: String; let missing: Missing? }
  private struct Page: Decodable {
    let device_id, measured_at: String
    let seq, retained_after: UInt64
    let events: [Row]
    let redacted: [UInt64]
  }
  private struct Ref: Decodable, Equatable {
    let stream, device_id: String
    let seq: UInt64
  }
  private struct Review: Decodable, Equatable { let vote: Vote; let reason: Reason }
  private struct Row: Decodable, Equatable {
    let seq: UInt64
    let source_revision: Int64
    let role: Role
    let kind, measured_at, agent_id, case_id: String
    let peer_id: String?
    let ref: Ref
    let previous: Ref?
    let review: Review?
  }

  private static func identifier(_ s: String) -> Bool {
    s.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z"#, options: .regularExpression) != nil
  }

  private static func publicID(_ s: String, _ prefix: String) -> Bool {
    guard let n = UInt64(s.dropFirst(prefix.count)), n > 0 else { return false }
    return s == prefix + String(n)
  }

  private static func utc(_ s: String) -> Bool {
    let style = Date.ISO8601FormatStyle()
    guard s.utf8.count == 20, s.hasSuffix("Z"), !s.hasPrefix("0000"),
          let date = try? style.parse(s) else { return false }
    return style.format(date) == s
  }

  // AC emits unescaped ASCII strings and integer tokens. Check keys before decoding.
  private static func unambiguous(_ data: Data) -> Bool {
    guard let text = String(data: data, encoding: .ascii), !text.contains("\\") else { return false }
    let parts = text.split(separator: "\"", omittingEmptySubsequences: false)
    var keys = [Set<Substring>]()
    for i in stride(from: 0, to: parts.count, by: 2) {
      for c in parts[i].utf8 {
        switch c {
        case 123: keys.append([])
        case 125: guard keys.popLast() != nil else { return false }
        case 58:
          guard i > 0, !keys.isEmpty, keys[keys.count - 1].insert(parts[i-1]).inserted else { return false }
        case 9, 10, 13, 32, 44, 48...57, 91, 93: break
        default: return false
        }
      }
    }
    return keys.isEmpty
  }
}
