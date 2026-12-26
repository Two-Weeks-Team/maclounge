import Foundation

/// Where a piece of evidence about the user came from, in the order it is shown and trusted: what the user did in
/// MacLounge first, then Orca, then git.
public enum EvidenceSource: String, Codable, Comparable, Sendable {
  case maclounge, orca, git

  private var rank: Int { [.maclounge, .orca, .git].firstIndex(of: self)! }
  public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
}

/// One of the read commands MacLounge runs, always for one project the user chose. Nothing else is ever run: no code,
/// diff, commit message, conversation, secret or file contents, and no command that writes.
public enum ReadCommand: Equatable, Sendable {
  /// `orca worktree list --repo id:<repo> --json`: the workspaces of the one Orca repository bound to the project.
  case orcaWorkspaces(repo: String)
  /// `git log` heads only in the window: commit, time, author and committer addresses, parents, and the
  /// Co-Authored-By trailer values. No message, no diff.
  case gitLog(path: String, since: Int64, until: Int64)

  public static let gitFormat = "--format=%H%x1f%at%x1f%ae%x1f%ce%x1f%P%x1f%(trailers:key=Co-Authored-By,valueonly,separator=%x1d)%x1e"
  /// Turns off index refreshes, the file system monitor and hooks for every git call.
  static let gitGuards = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"]

  public var source: EvidenceSource {
    switch self {
    case .orcaWorkspaces: .orca
    case .gitLog: .git
    }
  }

  /// The folder or Orca selector the command reads.
  public var scope: String {
    switch self {
    case .orcaWorkspaces(let repo): repo
    case .gitLog(let path, _, _): path
    }
  }

  public var executable: String {
    switch self {
    case .orcaWorkspaces: "orca"
    case .gitLog: "/usr/bin/git"
    }
  }

  public var arguments: [String] {
    switch self {
    case .orcaWorkspaces(let repo):
      ["worktree", "list", "--repo", "id:" + repo, "--json"]
    case .gitLog(let path, let since, let until):
      Self.gitGuards + ["-C", path, "log", "--all", "--no-patch", "--no-color", "--no-show-signature",
                        "--since=@\(since)", "--until=@\(until)", Self.gitFormat]
    }
  }

  /// The command these arguments are, only when they are exactly one of the forms above.
  public static func parse(executable: String, arguments a: [String]) -> ReadCommand? {
    if executable == "orca", a.count == 5, a[0] == "worktree", a[1] == "list", a[2] == "--repo", a[4] == "--json",
       a[3].hasPrefix("id:"), OrcaWorkspaces.isID(String(a[3].dropFirst(3))) {
      return .orcaWorkspaces(repo: String(a[3].dropFirst(3)))
    }
    if executable == "/usr/bin/git", a.count == gitGuards.count + 10, Array(a.prefix(gitGuards.count)) == gitGuards {
      let r = Array(a.dropFirst(gitGuards.count))
      guard r[0] == "-C", !r[1].isEmpty, !r[1].hasPrefix("-"),
            Array(r[2...6]) == ["log", "--all", "--no-patch", "--no-color", "--no-show-signature"],
            r[7].hasPrefix("--since=@"), r[8].hasPrefix("--until=@"), r[9] == gitFormat,
            let since = Int64(r[7].dropFirst("--since=@".count)), let until = Int64(r[8].dropFirst("--until=@".count))
      else { return nil }
      let command = ReadCommand.gitLog(path: r[1], since: since, until: until)
      return command.arguments == a ? command : nil
    }
    return nil
  }
}

/// Runs a read command and returns what it printed, or nil when it failed.
public protocol ReadRunner: Sendable {
  func run(_ command: ReadCommand) -> Data?
}

public protocol ProjectRegistrationReader: ReadRunner {
  func registration(_ request: OrcaWorkspaces.RegistrationQuery) -> Data?
}

/// The only way a read reaches a runner: the command must be one of the read forms, for a project the user chose,
/// in that project's own folder. Anything else is refused before it runs.
public struct ReadGate: Sendable {
  public enum Refusal: Error, Equatable, Sendable {
    case notAllowedCommand, projectNotChosen, outsideProject, notBound
  }

  /// Project ID to its folder, for the projects that may be read now.
  public let allowed: [String: String]
  /// Project ID to the Orca repository and project it is bound to, for the chosen projects whose binding is known.
  public let bindings: [String: OrcaWorkspaces.Binding]
  public let runner: ReadRunner

  public init(allowed: [String: String], bindings: [String: OrcaWorkspaces.Binding] = [:], runner: ReadRunner) {
    self.allowed = allowed
    self.bindings = bindings
    self.runner = runner
  }

  public func run(executable: String, arguments: [String], for project: String) -> Result<Data?, Refusal> {
    guard let command = ReadCommand.parse(executable: executable, arguments: arguments) else {
      return .failure(.notAllowedCommand)
    }
    return run(command, for: project)
  }

  public func run(_ command: ReadCommand, for project: String) -> Result<Data?, Refusal> {
    guard ReadCommand.parse(executable: command.executable, arguments: command.arguments) == command else {
      return .failure(.notAllowedCommand)
    }
    guard let folder = allowed[project] else { return .failure(.projectNotChosen) }
    if case .orcaWorkspaces(let repo) = command {
      // Orca is read only by the repository bound to this chosen project: a name, path or branch is never enough.
      guard let binding = bindings[project] else { return .failure(.notBound) }
      guard binding.repoId == repo else { return .failure(.outsideProject) }
      return .success(runner.run(command))
    }
    let own = URL(fileURLWithPath: folder).standardizedFileURL.resolvingSymlinksInPath().path
    let asked = URL(fileURLWithPath: command.scope).standardizedFileURL.resolvingSymlinksInPath().path
    guard own == asked else { return .failure(.outsideProject) }
    return .success(runner.run(command))
  }
}

/// Runs the read commands on this Mac: git without locks, hooks, the file system monitor or the user's git settings,
#if os(macOS)
/// with no terminal and a time limit.
public struct SystemReadRunner: ProjectRegistrationReader {
  /// Where the Orca command line is, nil when it can't be found; Orca is then not read.
  public let orca: String?
  public let timeout: TimeInterval

  public init(orca: String? = nil, timeout: TimeInterval = 20) {
    self.orca = orca
    self.timeout = timeout
  }

  /// The project list for the question, or nil without Orca.
  public func catalog() -> Data? {
    guard let orca else { return nil }
    return launch(orca, ProjectCatalog.arguments + ["--environment", "local"])
  }

  public func registration(_ request: OrcaWorkspaces.RegistrationQuery) -> Data? {
    guard let orca else { return nil }
    return launch(orca, request.arguments)
  }

  public func run(_ command: ReadCommand) -> Data? {
    let path: String
    switch command {
    case .orcaWorkspaces:
      guard let orca else { return nil }
      return launch(orca, command.arguments + ["--environment", "local"])
    case .gitLog:
      path = command.executable
    }
    return launch(path, command.arguments)
  }

  private func launch(_ path: String, _ arguments: [String]) -> Data? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = arguments
    var environment = ["PATH": "/usr/bin:/bin", "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0",
                       "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "LC_ALL": "C"]
    // Orca's command line finds the running app through the home folder.
    if path == orca { environment["HOME"] = NSHomeDirectory() }
    p.environment = environment
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    let deadline = DispatchTime.now() + timeout
    let done = DispatchSemaphore(value: 0)
    var data = Data()
    DispatchQueue.global().async {
      data = out.fileHandleForReading.readDataToEndOfFile()
      done.signal()
    }
    if done.wait(timeout: deadline) == .timedOut {
      p.terminate()
      return nil
    }
    p.waitUntilExit()
    return p.terminationStatus == 0 ? data : nil
  }
}

#endif

/// A commit as git log printed it: heads only.
public struct CommitHead: Equatable, Sendable {
  public let id: String
  public let at: Date?
  public let author: String
  public let committer: String
  public let coauthors: [String]
  public let merge: Bool

  /// The commits in `git log` output printed with `ReadCommand.gitFormat`.
  public static func parse(_ data: Data) -> [CommitHead] {
    String(decoding: data, as: UTF8.self).split(separator: "\u{1e}").compactMap { record in
      let f = record.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\u{1f}")
      guard f.count == 6, f[0].count >= 7, f[0].allSatisfy(\.isHexDigit) else { return nil }
      return CommitHead(id: f[0], at: TimeInterval(f[1]).map(Date.init(timeIntervalSince1970:)),
                        author: f[2].lowercased(), committer: f[3].lowercased(),
                        coauthors: f[5].split(separator: "\u{1d}").map { $0.trimmingCharacters(in: .whitespaces) }
                          .filter { !$0.isEmpty },
                        merge: f[4].split(separator: " ").count > 1)
    }
  }

  /// The agent named in a Co-Authored-By value or a bot author, nil when there is none.
  public var agentMarker: String? {
    let names = ["claude", "codex", "copilot", "cursor", "anthropic", "openai", "gemini", "devin", "[bot]"]
    for value in coauthors + [author] {
      let lower = value.lowercased()
      if let name = names.first(where: lower.contains) { return name }
    }
    return nil
  }
}
