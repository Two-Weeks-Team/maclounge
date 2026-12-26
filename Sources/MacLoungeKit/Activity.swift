import Foundation

/// The 14 days a line about the user looks back over, from `start` up to but not including `end`.
public struct ActivityWindow: Equatable, Sendable {
  public let start: Date
  public let end: Date

  public init(start: Date, end: Date) {
    self.start = start
    self.end = end
  }

  public static func last14Days(until end: Date) -> ActivityWindow {
    ActivityWindow(start: end.addingTimeInterval(-14 * 86_400), end: end)
  }

  /// A time that is not known is never inside.
  public func contains(_ at: Date?) -> Bool {
    guard let at else { return false }
    return at >= start && at < end
  }
}

/// Who did something, as far as the record shows. Only a commit with the user's own confirmed author address, no
/// agent marker, and proof that no agent worked in that workspace at the time is the user's; an agent marker makes it
/// an agent's; everything else is not known.
public enum Actor: String, Codable, Sendable {
  case human, agent, unknown
}

/// Whether an agent worked in the workspace when a commit was made. Only a record of that time can say idle: the
/// workspace's state now proves nothing about then.
public enum AgentAtTime: String, Codable, Sendable {
  case idle, working, unknown
}

/// One piece of evidence: a commit, an Orca workspace activity, or a decision the user made in MacLounge.
public struct Evidence: Codable, Equatable, Sendable {
  public let id: String
  public let source: EvidenceSource
  public let at: Date?
  /// For a commit: who made it.
  public let actor: Actor?

  public init(id: String, source: EvidenceSource, at: Date?, actor: Actor? = nil) {
    self.id = id
    self.source = source
    self.at = at
    self.actor = actor
  }

  public static func commit(_ head: CommitHead, confirmedAuthors: Set<String>, agentAtTime: AgentAtTime) -> Evidence {
    Evidence(id: head.id, source: .git, at: head.at,
             actor: actor(author: head.author, agentMarker: head.agentMarker, confirmedAuthors: confirmedAuthors,
                          agentAtTime: agentAtTime))
  }

  public static func actor(author: String, agentMarker: String?, confirmedAuthors: Set<String>,
                           agentAtTime: AgentAtTime) -> Actor {
    if agentMarker != nil { return .agent }
    return confirmedAuthors.contains(author.lowercased()) && agentAtTime == .idle ? .human : .unknown
  }

  /// Each piece once, in the order it is shown: MacLounge, Orca, git, and by time inside each.
  public static func ordered(_ all: [Evidence]) -> [Evidence] {
    var seen = Set<String>()
    let once = all.filter { seen.insert($0.id).inserted }
    return once.enumerated().sorted { a, b in
      if a.element.source != b.element.source { return a.element.source < b.element.source }
      switch (a.element.at, b.element.at) {
      case let (x?, y?) where x != y: return x < y
      case (nil, _?): return false
      case (_?, nil): return true
      default: return a.offset < b.offset
      }
    }.map(\.element)
  }
}

/// "There was activity in this project in the last 14 days": who did it is not asked. The counts of commits by
/// people, agents and not known are shown beside it; many unknowns do not make the line less true.
public struct ActivitySummary: Equatable, Sendable {
  /// true when something happened inside the window, false when nothing did, nil when the available records cannot establish inactivity.
  public let recent: Bool?
  public let people: Int
  public let agents: Int
  public let unknown: Int
  /// The evidence inside the window, in the order it is shown.
  public let evidence: [Evidence]

  public init(_ all: [Evidence], window: ActivityWindow, unknownActivity: Bool = false) {
    let ordered = Evidence.ordered(all)
    let inside = ordered.filter { window.contains($0.at) }
    evidence = inside
    if !inside.isEmpty { recent = true }
    else if unknownActivity || ordered.contains(where: { $0.at == nil }) { recent = nil }
    else { recent = false }
    let commits = inside.filter { $0.source == .git }
    people = commits.filter { $0.actor == .human }.count
    agents = commits.filter { $0.actor == .agent }.count
    unknown = commits.filter { $0.actor != .human && $0.actor != .agent }.count
  }

  /// The line the user is asked about, nil when there was no activity to speak of.
  public func line(project: String) -> String? {
    guard recent == true else { return nil }
    return "There was activity in \(project) in the last 14 days (people \(people), agents \(agents), unknown \(unknown))."
  }
}

/// A decision the user made in MacLounge, from its own record.
public struct DirectDecision: Codable, Equatable, Sendable {
  public enum Origin: String, Codable, Sendable { case iphone, mac, system }
  public enum Action: String, Codable, Sendable { case approve, reject, undo, correct, expired }

  public let id: String
  public let at: Date
  public let target: String
  public let origin: Origin
  public let action: Action
  /// Pressed by the user, not made by a timer or the system.
  public let manual: Bool

  public init(id: String, at: Date, target: String, origin: Origin, action: Action, manual: Bool) {
    self.id = id
    self.at = at
    self.target = target
    self.origin = origin
    self.action = action
    self.manual = manual
  }

  /// Only what the user pressed: an expiry, a system action or a timer is not a decision.
  public var isTheUsers: Bool { manual && origin != .system && action != .expired }
}

/// "You decided <target> requests yourself": counted only from the user's own decisions in the window. Activity in
/// git or Orca is shown after them as context and is never counted as a decision.
public struct DirectSummary: Equatable, Sendable {
  public let approved: Int
  public let rejected: Int
  public let undone: Int
  public let corrected: Int
  /// The decisions counted, by time.
  public let decisions: [String]
  /// All evidence shown with the line: the decisions first, then Orca, then git.
  public let evidence: [String]

  public init(decisions all: [DirectDecision], activity: [Evidence], target: String, window: ActivityWindow) {
    var seen = Set<String>()
    let counted = all.filter { $0.target == target && $0.isTheUsers && window.contains($0.at) }
      .filter { seen.insert($0.id).inserted }
      .sorted { $0.at < $1.at }
    approved = counted.filter { $0.action == .approve }.count
    rejected = counted.filter { $0.action == .reject }.count
    undone = counted.filter { $0.action == .undo }.count
    corrected = counted.filter { $0.action == .correct }.count
    decisions = counted.map(\.id)
    let context = Evidence.ordered(activity.filter { $0.source != .maclounge }).filter { window.contains($0.at) }
    evidence = decisions + context.map(\.id)
  }

  /// The line, nil when the user made no decision here: activity alone never says the user decided.
  public func line(target: String) -> String? {
    guard !decisions.isEmpty else { return nil }
    return "You decided \(target) requests yourself in the last 14 days: approved \(approved), rejected \(rejected), "
      + "undone \(undone), corrected \(corrected)."
  }
}

/// Reads commit heads of the allowed projects one at a time. Each read first asks whether that project may still be
/// read, so stopping or changing the choice reaches every read not started yet, and a cancelled collection starts none.
public enum ActivityCollector {
  /// Verify just the selected registration immediately before reading it. No git fallback for an unverified entry.
  /// `confirm` gets what the chosen project resolved to and says whether the user's choice was made for that one.
  public static func collectRegistered(_ entries: [ProjectCatalog.Entry], until now: Date,
                                       runner: ProjectRegistrationReader,
                                       confirm: @Sendable (String, String) async -> Bool,
                                       stillReads: @Sendable (String) async -> Bool) async -> [(String, ActivitySummary)] {
    var result: [(String, ActivitySummary)] = []
    for entry in entries {
      guard !Task.isCancelled else { break }
      let id = entry.project.id
      guard let binding = await OrcaWorkspaces.binding(for: entry, runner: runner, stillReads: stillReads),
            await confirm(id, binding.registrationKey), !Task.isCancelled else { continue }
      result += await collect(allowed: [id: entry.folder], bindings: [id: binding], until: now,
                              runner: runner, stillReads: stillReads)
    }
    return result
  }

  public static func collect(allowed: [String: String], bindings: [String: OrcaWorkspaces.Binding] = [:],
                             until now: Date, runner: ReadRunner,
                             stillReads: @Sendable (String) async -> Bool) async -> [(String, ActivitySummary)] {
    let window = ActivityWindow.last14Days(until: now)
    var found: [(String, ActivitySummary)] = []
    for (id, folder) in allowed.sorted(by: { $0.key < $1.key }) {
      guard !Task.isCancelled else { break }
      guard await stillReads(id), !Task.isCancelled else { continue }
      let gate = ReadGate(allowed: [id: folder], bindings: bindings[id].map { [id: $0] } ?? [:], runner: runner)
      // Orca only for a bound project; its list says a workspace exists, never when anyone worked.
      let workspaces = OrcaWorkspaces.read(project: id, gate: gate)
      let registered = gate.bindings[id]?.setupId != nil
      if registered && (workspaces.handling == .discard || workspaces.handling == .block) { continue }
      var evidence = workspaces.evidence
      // A stop or change while Orca answered throws the answer away and reads nothing more for this project.
      if gate.bindings[id] != nil {
        guard !Task.isCancelled, await stillReads(id), !Task.isCancelled else { continue }
      }
      let command = ReadCommand.gitLog(path: folder, since: Int64(window.start.timeIntervalSince1970),
                                       until: Int64(now.timeIntervalSince1970))
      guard case .success(let data?) = gate.run(command, for: id) else { continue }
      // No record here says when no agent worked, so no commit is counted as a person's.
      evidence += CommitHead.parse(data).map { Evidence.commit($0, confirmedAuthors: [], agentAtTime: .unknown) }
      if registered {
        guard await stillReads(id), !Task.isCancelled else { continue }
      }
      found.append((id, ActivitySummary(evidence, window: window, unknownActivity: registered)))
    }
    return found
  }
}
