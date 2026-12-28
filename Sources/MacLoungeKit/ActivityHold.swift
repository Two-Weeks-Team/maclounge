import Foundation

/// Where a line the user confirmed is used: a project's build products are kept out of the cleanup candidates while
/// the user's line says there was recent activity there. The line only narrows the candidates; it never approves,
/// runs or allows anything.
public struct ActivityHold: Equatable, Sendable {
  /// The project's build products stay out of the candidates.
  public let held: Bool
  /// What the approval screen says about it.
  public let reason: String
  /// The evidence the hold rests on, empty when there is none.
  public let evidence: [Evidence]

  /// The hold for a project from the lines a decision may use (see `UserMemoryKeeper.usable(projects:)`, which keeps
  /// only the current setup's activity). Only a confirmed activity line whose evidence is still inside the window holds.
  public static func evaluate(project: String, name: String, usable: [MemoryLine], window: ActivityWindow)
    -> ActivityHold
  {
    let line = usable.first { $0.key == .activity(project: project) && $0.state == .confirmed }
    let recent = line?.evidence.filter { window.contains($0.at) } ?? []
    guard !recent.isEmpty else {
      return ActivityHold(held: false, reason: "No confirmed recent activity in \(name).", evidence: [])
    }
    let sources = Array(Set(recent.map(\.source))).sorted().map(\.label).joined(separator: ", ")
    return ActivityHold(held: true,
                        reason: "Kept: you confirmed recent activity in \(name) (\(recent.count) from \(sources)).",
                        evidence: recent)
  }

  /// Whether a build product's project folder lies in a held project's folder.
  public static func holds(projectFolder: String, folders: [String: String], held: Set<String>) -> Bool {
    let path = URL(fileURLWithPath: projectFolder).standardizedFileURL.path
    return folders.contains { id, folder in
      let root = URL(fileURLWithPath: folder).standardizedFileURL.path
      return held.contains(id) && (path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/"))
    }
  }
}

extension EvidenceSource {
  public var label: String {
    switch self {
    case .maclounge: "MacLounge"
    case .orca: "Orca"
    case .git: "git"
    }
  }
}

/// The lines an agent may read for one job: only lines the user confirmed, for the job's targets, as plain text. The
/// agent gets them read-only for that job; nothing is kept on the agent's side.
public enum MemoryHandoff {
  public struct Line: Codable, Equatable, Sendable {
    public let kind: String
    public let target: String
    public let text: String
    public let evidenceCount: Int
    public let sources: [EvidenceSource]
  }

  public static func lines(_ usable: [MemoryLine], targets: Set<String>) -> [Line] {
    usable.filter { $0.state == .confirmed && targets.contains($0.key.target) }.map {
      Line(kind: $0.key.kind, target: $0.key.target, text: $0.shown, evidenceCount: $0.evidence.count,
           sources: Array(Set($0.evidence.map(\.source))).sorted())
    }
  }

  public static func json(_ lines: [Line]) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.keyEncodingStrategy = .convertToSnakeCase
    return try encoder.encode(["lines": lines])
  }
}
