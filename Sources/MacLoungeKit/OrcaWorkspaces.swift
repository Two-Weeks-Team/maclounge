import Foundation

/// The workspaces Orca lists for the one repository bound to a chosen project, read as little as the scope check needs.
///
/// Nothing in the list says when an agent worked or stopped: the meaning, unit and source of `lastActivityAt`,
/// `createdAt` and `workspaceStatus` are not known, so a reading never says there was or was not activity in the
/// window, and never that an agent was idle when a commit was made. Names, paths, branches, comments, linked items and
/// commit heads in the list are not kept.
public enum OrcaWorkspaces {
  /// Only the vetted selectors below can become registration queries. Neither reads workspaces.
  public struct RegistrationQuery: Sendable {
    public let arguments: [String]
    fileprivate init(_ arguments: [String]) {
      self.arguments = arguments + ["--environment", "local", "--json"]
    }
  }

  private struct Envelope<Value: Decodable>: Decodable {
    let ok: Bool
    let result: Value
  }
  private struct Show: Decodable {
    struct Repo: Decodable {
      struct Identity: Decodable { let canonicalKey: String }
      let id, path, kind: String
      let gitRemoteIdentity: Identity
    }
    let repo: Repo
  }
  private struct Setups: Decodable {
    struct Setup: Decodable {
      let id, repoId, projectId, hostId, path, kind, setupState: String
    }
    let setups: [Setup]
  }

  static func binding(for entry: ProjectCatalog.Entry, runner: ProjectRegistrationReader,
                      stillReads: @Sendable (String) async -> Bool) async -> Binding? {
    // The remote shown with the question must be the one Orca has now; without one, nothing is asked.
    guard let repoId = entry.repoId, isID(repoId), let remote = entry.remote,
          await stillReads(entry.project.id), !Task.isCancelled,
          let data = runner.registration(.init(["repo", "show", "--repo", "id:" + repoId])),
          let shown = try? JSONDecoder().decode(Envelope<Show>.self, from: data), shown.ok else { return nil }
    let repo = shown.result.repo
    guard repo.kind == "git", repo.id == repoId, repo.path.utf8.elementsEqual(entry.folder.utf8),
          repo.gitRemoteIdentity.canonicalKey.lowercased() == remote else { return nil }

    // The remote key is only a lookup hint. Only a unique ready setup can supply the binding.
    let parts = repo.gitRemoteIdentity.canonicalKey.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "github.com",
          parts.dropFirst().allSatisfy({ isID(String($0)) && $0 != "." && $0 != ".." }) else { return nil }
    let selector = "github:" + parts.dropFirst().joined(separator: "/").lowercased()
    guard await stillReads(entry.project.id), !Task.isCancelled,
          let data = runner.registration(.init(["project", "setups", "--project", selector, "--host", "local"])),
          let result = try? JSONDecoder().decode(Envelope<Setups>.self, from: data), result.ok,
          result.result.setups.count == 1, let setup = result.result.setups.first,
          setup.hostId == "local", setup.kind == "git", setup.setupState == "ready", !setup.id.isEmpty,
          setup.repoId == repo.id, setup.projectId == selector, setup.path.utf8.elementsEqual(repo.path.utf8)
    else { return nil }
    return Binding(repoId: setup.repoId, projectId: setup.projectId, setupId: setup.id)
  }

  /// Just before a change in a chosen project's folder.
  /// Orca must name the same registration the first read of this project named, from the same remote. Nothing read
  /// yet, a row without a remote or any other answer allows nothing. Reads no workspace and no commit.
  public static func confirmsAction(_ entry: ProjectCatalog.Entry, pinned: String?,
                                    runner: ProjectRegistrationReader) async -> Bool {
    guard let pinned, entry.remote != nil,
          let binding = await binding(for: entry, runner: runner, stillReads: { _ in true }) else { return false }
    return binding.registrationKey == pinned
  }

  /// What a chosen project is bound to in Orca before anything is asked. Without it Orca is not called.
  public struct Binding: Equatable, Sendable {
    public let repoId: String
    public let projectId: String
    let setupId: String?
    /// The workspace instances known to belong to the project; empty when every workspace of the repository does.
    public let instanceIds: Set<String>

    /// The repository, project and setup together: a change in any of them is a different project to read.
    public var registrationKey: String { [repoId, projectId, setupId ?? ""].joined(separator: "\u{1f}") }

    public init(repoId: String, projectId: String, instanceIds: Set<String> = [], setupId: String? = nil) {
      self.setupId = setupId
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

  /// A response may identify a worktree by repo::absolute-path. Compare the original bytes in memory only.
  /// Use its checked instance for evidence, with a prefix that cannot collide with a simple workspace ID.
  private static func workspaceID(_ row: [String: Any], repo: String, instance: String) -> String? {
    guard let id = row["id"] as? String else { return nil }
    if isID(id) { return id }
    guard isID(repo), let path = row["path"] as? String, path.hasPrefix("/"), !path.utf8.contains(0),
          id.utf8.elementsEqual((repo + "::" + path).utf8) else { return nil }
    return "instance:" + instance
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
      guard row["repoId"] as? String == binding.repoId,
            row["projectId"] as? String == binding.projectId,
            let instance = row["instanceId"] as? String, !instance.isEmpty, !instance.unicodeScalars.contains("/"),
            (row["identity"] as? [String: Any])?["instanceId"] as? String == instance,
            binding.instanceIds.isEmpty || binding.instanceIds.contains(instance),
            let host = row["hostId"] as? String, hosts.map({ $0.contains(host) }) ?? true
      else { return .nothing(.discard) }
      if let setup = binding.setupId {
        guard host == "local", row["projectHostSetupId"] as? String == setup,
              (row["identity"] as? [String: Any])?["executionHostId"] as? String == host
        else { return .nothing(.discard) }
      }
      guard let id = workspaceID(row, repo: binding.repoId, instance: instance) else { return .nothing(.discard) }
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
