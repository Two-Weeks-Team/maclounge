import Foundation

/// The workspaces Orca lists for the one repository bound to a chosen project, read as little as the scope check needs.
///
/// Nothing in the list says when an agent worked or stopped: the meaning, unit and source of `lastActivityAt`,
/// `createdAt` and `workspaceStatus` are not known, so a reading never says there was or was not activity in the
/// window, and never that an agent was idle when a commit was made. Names, paths, branches, comments, linked items and
/// commit heads in the list are not kept.
public enum OrcaWorkspaces {
  /// What a chosen project is bound to in Orca before anything is asked. Without it Orca is not called.
  public struct Binding: Equatable, Sendable {
    public let repoId: String
    public let projectId: String
    /// The workspace instances known to belong to the project; empty when every workspace of the repository does.
    public let instanceIds: Set<String>

    public init(repoId: String, projectId: String, instanceIds: Set<String> = []) {
      self.repoId = repoId
      self.projectId = projectId
      self.instanceIds = instanceIds
    }
  }

  /// What was done with the answer.
  public enum Handling: String, Equatable, Sendable {
    /// Not called: the project is not bound, not chosen, or the command was refused.
    case block
    /// Called, but a required link was missing or did not match, or the answer could not be read: nothing is kept.
    case discard
    /// Every row matched the binding; only the scope check passed, nothing about time.
    case retainScope = "retain-scope"
    /// The rows matched, but the list may be incomplete, so a missing workspace says nothing.
    case partial
  }

  /// One workspace that matched the binding: its IDs only.
  public struct Workspace: Equatable, Sendable {
    public let id: String
    public let instanceId: String
  }

  public struct Reading: Equatable, Sendable {
    public let handling: Handling
    public let workspaces: [Workspace]

    static func nothing(_ handling: Handling) -> Reading { Reading(handling: handling, workspaces: []) }

    /// Whether the project had activity in the past window: never known from this list.
    public var activityInPastWindow: Bool? { nil }
    /// Whether an agent was idle when a commit was made: never known from this list.
    public var agentAtCommit: AgentAtTime { .unknown }
    /// A workspace is evidence that it exists, with no time.
    public var evidence: [Evidence] {
      workspaces.map { Evidence(id: "orca:" + $0.id, source: .orca, at: nil) }
    }
  }

  /// An Orca ID as a selector may carry it: letters, digits, dot, dash and underscore, at most 128 characters.
  public static func isID(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 128
      && value.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || "._-".unicodeScalars.contains($0) }
  }

  /// Asks Orca for the bound repository's workspaces, only when the chosen project is bound, and reads the answer.
  public static func read(project: String, gate: ReadGate) -> Reading {
    guard let binding = gate.bindings[project], isID(binding.repoId) else { return .nothing(.block) }
    switch gate.run(.orcaWorkspaces(repo: binding.repoId), for: project) {
    case .failure: return .nothing(.block)
    case .success(let data): return interpret(data, binding: binding)
    }
  }

  /// The answer of `orca worktree list --repo id:<repo> --json` checked against the binding.
  public static func interpret(_ data: Data?, binding: Binding) -> Reading {
    guard let data, let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          top["ok"] as? Bool == true, let result = top["result"] as? [String: Any],
          let rows = result["worktrees"] as? [Any]
    else { return .nothing(.discard) }
    let hosts = ((result["hostScope"] as? [String: Any])?["hostIds"] as? [Any])?.compactMap { $0 as? String }
    var found: [Workspace] = []
    for case let row as [String: Any] in rows {
      guard let id = row["id"] as? String, isID(id),
            row["repoId"] as? String == binding.repoId,
            row["projectId"] as? String == binding.projectId,
            let instance = row["instanceId"] as? String, !instance.isEmpty,
            (row["identity"] as? [String: Any])?["instanceId"] as? String == instance,
            binding.instanceIds.isEmpty || binding.instanceIds.contains(instance),
            let host = row["hostId"] as? String, hosts.map({ $0.contains(host) }) ?? true
      else { return .nothing(.discard) }
      found.append(Workspace(id: id, instanceId: instance))
    }
    // A row that is not an object is a malformed answer, not a workspace to skip.
    guard found.count == rows.count else { return .nothing(.discard) }
    let truncated = result["truncated"] as? Bool
    let total = (result["totalCount"] as? NSNumber)?.intValue
    let complete = truncated == false && hosts != nil && (total.map { $0 <= found.count } ?? false)
    return Reading(handling: complete ? .retainScope : .partial, workspaces: found)
  }
}
