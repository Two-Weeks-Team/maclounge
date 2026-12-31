import Foundation

/// One serial owner for authenticated, read-only AgentCottage replies. The local owner
/// supplies a fresh authorization on every call and reports changes between calls.
/// Neither this index nor a public page can grant access, start work or answer a card.
public final class CottageEvidenceIndex {
  public enum Stream: String, Decodable, Sendable { case document, cache }

  public struct Key: Hashable, Sendable {
    public let deviceID: String
    public let stream: Stream
    public init(deviceID: String, stream: Stream) {
      self.deviceID = deviceID
      self.stream = stream
    }
  }

  public enum Role: String, Decodable, Sendable { case researcher, reviewer, executor, observer }
  public struct Assignment: Hashable, Sendable {
    public let agentID, assignmentID: String
    public let role: Role
    public init(agentID: String, assignmentID: String, role: Role) {
      self.agentID = agentID
      self.assignmentID = assignmentID
      self.role = role
    }
  }

  /// Per case, from the verified intersection of registered aliases and current
  /// appointments. Rotate publication even on a reissue at the same revision.
  public struct Source: Equatable, Sendable {
    let publication: UUID
    let revision: Int64
    let assignments: Set<Assignment>
    let consultations: Set<CacheWorkView.Pair>

    public init(publication: UUID, revision: Int64, assignments: Set<Assignment>,
                consultations: Set<CacheWorkView.Pair> = []) {
      self.publication = publication
      self.revision = revision
      self.assignments = assignments
      self.consultations = consultations
    }
  }

  /// The C5 cache registration and consent are additional to the C9 read grant.
  public enum Feed: Equatable, Sendable {
    case document
    case cache(setup: UUID, grant: UUID)
  }

  public struct Scope: Equatable, Sendable {
    let channel: DocumentReadbackView.Scope
    let feed: Feed
    let sources: [String: Source]
    let expires: Int64

    /// The channel binds source, reader, pairing, roster and separate read consent.
    /// Use the intersection of verified validity windows in the original ledger clock.
    public init(channel: DocumentReadbackView.Scope, feed: Feed, sources: [String: Source], expires: Int64) {
      self.channel = channel
      self.feed = feed
      self.sources = sources
      self.expires = expires
    }
  }

  /// A nil connection retains historical evidence only while access can still
  /// be independently verified. Supply nil Current when permission is unknown.
  public struct Current: Sendable {
    let scope: Scope
    let connection: UUID?
    let now: Int64

    public init(scope: Scope, connection: UUID?, now: Int64) {
      self.scope = scope
      self.connection = connection
      self.now = now
    }
  }

  public enum Executor: Sendable { case mac }
  public enum Action: Equatable, Sendable {
    case read, opinion, review(CacheWorkView.Vote, CacheWorkView.Reason)
    case reviewRequested, opinionRead(request: UInt64), replied(read: UInt64)
    /// Independent document readback, in ledger ticks. The executor has no animal.
    case readback(executor: Executor, observedAt: Int64)
  }

  public struct Evidence: Equatable, Sendable {
    public let key: Key
    public let seq: UInt64
    public let measuredAt, caseID: String
    public let sourceRevision: Int64
    public let assignment: Assignment
    public let action: Action
    fileprivate let epoch: UUID
  }

  /// One animal per registered agent. Different appointments keep independent references.
  public struct AgentID: Hashable, Sendable {
    public let deviceID, agentID: String
    fileprivate let registration: UUID
  }

  public struct Agent: Identifiable, Equatable, Sendable {
    public let id: AgentID
    public let assignments: [AssignmentEvidence]
  }

  public struct AssignmentEvidence: Equatable, Sendable {
    public let assignment: Assignment
    public let positions: [UInt64]
  }

  /// Times are original measurement UTC, even after a disconnect. Only positions
  /// in events have displayable evidence. Do not draw actors from the local roster.
  public struct Snapshot: Equatable, Sendable {
    public let key: Key
    public let seq, retainedAfter: UInt64
    public let measuredAt: String
    public let agents: [Agent]
    public var assignments: [AssignmentEvidence] { agents.flatMap(\.assignments) }
    public let events: [Evidence]
    public fileprivate(set) var offline: Bool
  }

  public struct Request: Sendable {
    public let key: Key
    public let connection: UUID
    public let frame: UInt64
    /// The previous accepted request frame on this pipe, never the event watermark.
    public let acceptedReply: UInt64?
    public let afterSeq: UInt64?
    fileprivate let token = UUID()
    fileprivate let read: Read
    fileprivate let checking: Evidence?
  }

  public enum Update: Equatable, Sendable {
    /// Confirmed means that exact public evidence survived a fresh full read.
    /// A living-room decision and its permissions must still be verified separately.
    case updated, confirmed, unavailable(CacheWorkView.Missing?), needsFull, ignored
  }

  fileprivate enum Read: Sendable {
    case document(DocumentReadbackView.Request), cache(CacheWorkView.Request)
    var after: UInt64? {
      switch self {
      case .document(let request): return request.afterSeq
      case .cache(let request): return request.afterSeq
      }
    }
  }

  private var readers = [Key: Reader]()
  public init() {}

  public func refresh(_ key: Key, current: Current?) {
    _ = synchronize(key, current)
  }

  public func snapshot(_ key: Key, current: Current?) -> Snapshot? {
    synchronize(key, current)?.snapshot
  }

  private func synchronize(_ key: Key, _ current: Current?) -> Reader? {
    guard let current, current.scope.channel.source == key.deviceID,
          current.now >= current.scope.channel.since, current.now < current.scope.expires else {
      readers[key] = nil
      return nil
    }
    if let reader = readers[key], reader.scope == current.scope {
      guard current.now >= reader.now else { readers[key] = nil; return nil }
      reader.now = current.now
      if current.connection != reader.connection { reader.reconnect(current.connection) }
      return reader
    }
    let reader = Reader(key, current)
    readers[key] = reader
    return reader
  }

  /// Match an independent room source only. This cannot establish that a decision
  /// exists, that it remains open or that the phone may answer it.
  public func matches(_ evidence: Evidence, registration: UUID, publication: UUID,
                      caseID: String, revision: Int64, current: Current?) -> Bool {
    guard let reader = synchronize(evidence.key, current), reader.connection != nil,
          let page = reader.snapshot, !page.offline,
          reader.scope.channel.registration == registration,
          reader.scope.sources[caseID]?.publication == publication,
          evidence.caseID == caseID, evidence.sourceRevision == revision else { return false }
    return page.events.contains(evidence)
  }

  /// Supply the actual next host request number. A new pipe, fresh reference
  /// check, changed authority or lost cursor always needs a full read.
  public func begin(_ key: Key, frame: UInt64, current: Current?, full: Bool = false,
                    checking: Evidence? = nil) -> Request? {
    guard let reader = synchronize(key, current), let connection = reader.connection,
          frame > reader.started else { return nil }
    if let checking, reader.snapshot?.offline != false || reader.snapshot?.events.contains(checking) != true {
      return nil
    }
    let reset = full || checking != nil || reader.accepted == nil
    let read: Read
    if let scope = reader.cacheScope {
      guard let request = reader.cache.begin(current: scope, full: reset) else { return nil }
      read = .cache(request)
    } else {
      guard let request = reader.document.begin(current: reader.scope.channel, observedThrough: reader.now,
                                                full: reset) else { return nil }
      read = .document(request)
    }
    let request = Request(key: key, connection: connection, frame: frame,
                          acceptedReply: read.after == nil ? nil : reader.accepted,
                          afterSeq: read.after, read: read, checking: checking)
    reader.started = frame
    reader.pending = request.token
    return request
  }

  public func receive(_ data: Data, for request: Request, current: Current?) -> Update {
    // A stale callback must never install its stale scope or erase a new registration.
    guard readers[request.key]?.pending == request.token,
          let reader = synchronize(request.key, current), reader.pending == request.token else { return .ignored }
    reader.pending = nil
    var result: Snapshot?
    let failure: Update
    switch request.read {
    case .document(let read):
      let update = reader.document.receive(data, for: read, current: reader.scope.channel) { page in
        result = reader.project(data, page)
        return result != nil
      }
      failure = update == .hidden ? .unavailable(nil) : .needsFull
    case .cache(let read):
      let update = reader.cache.receive(data, for: read, current: reader.cacheScope) { page in
        result = reader.project(data, page)
        return result != nil
      }
      if case .unavailable(let missing) = update { failure = .unavailable(missing) }
      else { failure = .needsFull }
    }
    guard let result else {
      reader.accepted = nil
      reader.snapshot = nil
      reader.visible.removeAll()
      return failure
    }
    reader.accepted = request.frame
    // An omitted position loses its reference even when a later full page
    // independently re-establishes the very same public row.
    reader.visible = Dictionary(uniqueKeysWithValues: result.events.map { ($0.seq, $0.epoch) })
    reader.snapshot = result
    if let wanted = request.checking, result.events.contains(wanted) { return .confirmed }
    return .updated
  }

  fileprivate final class Reader {
    let key: Key
    let scope: Scope
    let document: DocumentReadbackView
    let cache: CacheWorkView
    let cacheScope: CacheWorkView.Scope?
    var now: Int64
    var connection, pending: UUID?
    var visible = [UInt64: UUID]()
    var started: UInt64 = 0
    var accepted: UInt64?
    var snapshot: Snapshot?

    init?(_ key: Key, _ current: Current) {
      self.key = key
      scope = current.scope
      now = current.now
      connection = current.connection
      document = DocumentReadbackView(deviceID: key.deviceID)
      cache = CacheWorkView(deviceID: key.deviceID)
      let channel = scope.channel
      guard !scope.sources.isEmpty, channel.cases.isSuperset(of: scope.sources.keys) else { return nil }
      var aliases = [String: Assignment]()
      var cacheSources = [String: CacheWorkView.Source]()
      for (id, source) in scope.sources {
        guard source.revision > 0, !source.assignments.isEmpty else { return nil }
        var seen = Set<String>()
        var roles = [String: CacheWorkView.Role]()
        for a in source.assignments {
          guard channel.actors.contains(a.agentID), seen.insert(a.agentID).inserted,
                let n = UInt64(a.assignmentID.dropFirst("assignment-".count)), n > 0,
                a.assignmentID == "assignment-\(n)",
                aliases[a.assignmentID].map({ $0 == a }) ?? true else { return nil }
          aliases[a.assignmentID] = a
          roles[a.agentID] = CacheWorkView.Role(rawValue: a.role.rawValue)
        }
        cacheSources[id] = .init(binding: source.publication, revision: source.revision,
                                 roles: roles, pairs: source.consultations)
      }
      switch (key.stream, scope.feed) {
      case (.document, .document):
        cacheScope = nil
      case let (.cache, .cache(setup, grant)):
        cacheScope = .init(channel: channel, setup: setup, cacheScope: grant, sources: cacheSources)
      default: return nil
      }
    }

    func reconnect(_ next: UUID?) {
      connection = next
      pending = nil
      accepted = nil
      started = 0
      visible.removeAll()
      snapshot?.offline = true
      if let cacheScope { cache.offline(current: cacheScope) }
      else { document.offline(current: scope.channel) }
    }
  }
}

extension CottageEvidenceIndex.Reader {
  private typealias Index = CottageEvidenceIndex
  private typealias Assignment = Index.Assignment
  private typealias Evidence = Index.Evidence

  // Decoded only after the original event reader checks JSON tokens, positions,
  // time and event provenance. Assignments come from local scope, never the reply.
  private struct Envelope: Decodable {
    struct Agent: Decodable {
      struct Point: Decodable {
        let device_id: String
        let stream: Index.Stream
        let seq: UInt64
      }
      let agent_id, assignment_id: String
      let roles: [Index.Role]
      let evidence: [Point]
    }
    struct Event: Decodable {
      struct Ref: Decodable { let stream: Index.Stream? }
      let ref: Ref
    }
    let status: String
    let events: [Event]
    let redacted: [UInt64]?
    let agents: [Agent]?
  }

  private struct Row {
    let evidence: Evidence
    let executor: Assignment?
    let linked: [UInt64]
  }

  func project(_ data: Data, _ page: DocumentReadbackView.Snapshot) -> CottageEvidenceIndex.Snapshot? {
    var rows = [Row]()
    for event in page.events {
      guard let source = scope.sources[event.caseID], source.revision == event.sourceRevision,
            event.observedAt > scope.channel.since,
            let executor = source.assignments.first(where: { $0.agentID == event.executorID && $0.role == .executor }),
            let observer = source.assignments.first(where: { $0.agentID == event.observerID && $0.role == .observer })
      else { return nil }
      let item = Evidence(key: key, seq: event.reference.seq, measuredAt: event.measuredAt, caseID: event.caseID,
                          sourceRevision: event.sourceRevision, assignment: observer,
                          action: .readback(executor: .mac, observedAt: event.observedAt),
                          epoch: visible[event.reference.seq] ?? UUID())
      rows.append(Row(evidence: item, executor: executor, linked: []))
    }
    return validate(data, rows: rows, seq: page.seq, floor: page.retainedAfter, measuredAt: page.measuredAt)
  }

  func project(_ data: Data, _ page: CacheWorkView.Snapshot) -> CottageEvidenceIndex.Snapshot? {
    var rows = [Row]()
    for item in page.items {
      guard let source = scope.sources[item.caseID],
            let author = source.assignments.first(where: { $0.agentID == item.actorID }) else { return nil }
      func row(_ point: CacheWorkView.Point, _ actor: Assignment,
               _ action: Index.Action, _ linked: [UInt64] = []) -> Row {
        let event = Evidence(key: key, seq: point.seq, measuredAt: point.measuredAt, caseID: item.caseID,
                             sourceRevision: item.sourceRevision, assignment: actor, action: action,
                             epoch: visible[point.seq] ?? UUID())
        return Row(evidence: event, executor: nil, linked: linked)
      }
      switch item.activity {
      case .read: rows.append(row(item.point, author, .read))
      case .opinion: rows.append(row(item.point, author, .opinion))
      case .review(let vote, let reason): rows.append(row(item.point, author, .review(vote, reason)))
      case let .consultation(requester, request, read):
        // The event reader checked the actual request, read and reply of this case.
        // Each participant receives only their own points, never a peer's positions.
        guard let sender = source.assignments.first(where: { $0.agentID == requester }) else { return nil }
        let chain = [request.seq, read.seq, item.point.seq]
        rows.append(row(request, sender, .reviewRequested, chain))
        rows.append(row(read, author, .opinionRead(request: request.seq), chain))
        rows.append(row(item.point, author, .replied(read: read.seq), chain))
      }
    }
    rows.sort { $0.evidence.seq < $1.evidence.seq }
    return validate(data, rows: rows, seq: page.seq, floor: page.retainedAfter, measuredAt: page.measuredAt)
  }

  private func validate(_ data: Data, rows: [Row], seq: UInt64, floor: UInt64,
                        measuredAt: String) -> Index.Snapshot? {
    guard let page = try? JSONDecoder().decode(Envelope.self, from: data),
          (page.redacted != nil) == (key.stream == .cache),
          page.events.allSatisfy({ $0.ref.stream == nil || $0.ref.stream == key.stream }) else { return nil }
    var available = [UInt64: Row]()
    for row in rows {
      guard available.updateValue(row, forKey: row.evidence.seq) == nil else { return nil }
    }
    var assignments = Set<String>()
    var cited = [UInt64: Set<Assignment>]()
    for agent in page.agents ?? [] {
      guard assignments.insert(agent.assignment_id).inserted, agent.roles.count == 1,
            let role = agent.roles.first, !agent.evidence.isEmpty else { return nil }
      let assignment = Assignment(agentID: agent.agent_id, assignmentID: agent.assignment_id, role: role)
      var prior = floor
      for point in agent.evidence {
        guard point.seq > prior, point.device_id == key.deviceID, point.stream == key.stream,
              let row = available[point.seq], assignment == row.evidence.assignment || assignment == row.executor
        else { return nil }
        prior = point.seq
        cited[point.seq, default: []].insert(assignment)
      }
    }

    // agents is the complete retained roster even on an empty delta. Build afresh.
    // Suppress incomplete linked evidence and never regenerate a redacted position.
    let events = rows.compactMap { row -> Evidence? in
      let item = row.evidence
      guard let matches = cited[item.seq], matches.contains(item.assignment),
            row.executor.map(matches.contains) ?? true,
            row.linked.allSatisfy({ cited[$0] != nil }) else { return nil }
      return item
    }
    if page.status == "delta", let old = snapshot {
      let retained = Set(old.events.map(\.seq))
      guard events.allSatisfy({ $0.seq > old.seq || retained.contains($0.seq) }) else { return nil }
    }
    var positions = [Assignment: [UInt64]]()
    var ordered = [Assignment]()
    for item in events {
      if positions[item.assignment] == nil { ordered.append(item.assignment) }
      positions[item.assignment, default: []].append(item.seq)
    }
    let memberships = Dictionary(grouping: ordered, by: \.agentID)
    let members = memberships.keys.sorted().map { name in
      let identity = Index.AgentID(deviceID: key.deviceID, agentID: name, registration: scope.channel.registration)
      let evidence = (memberships[name] ?? []).map {
        Index.AssignmentEvidence(assignment: $0, positions: positions[$0] ?? [])
      }
      return Index.Agent(id: identity, assignments: evidence)
    }
    return Index.Snapshot(key: key, seq: seq, retainedAfter: floor, measuredAt: measuredAt,
                          agents: members, events: events, offline: false)
  }
}

extension CottageEvidenceIndex {
  /// A replay is a view of three currently visible public positions. It contains
  /// neither the content of the reply nor a decision about the underlying work.
  public struct Discussion: Hashable, Sendable {
    public let request, read, reply: Evidence
    public var events: [Evidence] { [request, read, reply] }

    // Scope the lifetime of decoded pictures to these exact references. Two
    // grants can publish identical positions, timestamps and public names.
    public func hash(into hasher: inout Hasher) {
      for event in events { hasher.combine(event.epoch) }
    }
  }

  /// Follow the verified previous references, never neighboring positions or times.
  /// The original cache reader consumes each predecessor once. A discussion is
  /// projected only after both peer aliases and all three public citations pass.
  public func discussion(containing selected: Evidence, current: Current?) -> Discussion? {
    guard selected.key.stream == .cache, let reader = synchronize(selected.key, current),
          reader.connection != nil, let page = reader.snapshot, !page.offline,
          page.events.contains(selected), let source = reader.scope.sources[selected.caseID],
          source.revision == selected.sourceRevision else { return nil }

    let requestID: UInt64
    switch selected.action {
    case .reviewRequested: requestID = selected.seq
    case .opinionRead(let request): requestID = request
    case .replied(let read):
      guard let prior = page.events.first(where: { $0.seq == read }),
            case .opinionRead(let request) = prior.action else { return nil }
      requestID = request
    default: return nil
    }

    guard let request = page.events.first(where: { $0.seq == requestID && $0.action == .reviewRequested }),
          let read = page.events.first(where: { $0.action == .opinionRead(request: request.seq) }),
          let reply = page.events.first(where: { $0.action == .replied(read: read.seq) }),
          request.seq < read.seq, read.seq < reply.seq,
          request.assignment.role == .researcher, read.assignment.role == .reviewer,
          read.assignment == reply.assignment, request.assignment.agentID != read.assignment.agentID,
          source.consultations.contains(where: {
            $0.researcher == request.assignment.agentID && $0.reviewer == read.assignment.agentID
          }) else { return nil }

    let result = Discussion(request: request, read: read, reply: reply)
    guard result.events.contains(selected), result.events.allSatisfy({
      $0.key == selected.key && $0.caseID == selected.caseID && $0.sourceRevision == source.revision &&
        source.assignments.contains($0.assignment) && reader.visible[$0.seq] == $0.epoch
    }) else { return nil }
    return result
  }
}
