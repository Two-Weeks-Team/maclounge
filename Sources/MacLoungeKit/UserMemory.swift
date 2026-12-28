import Foundation

/// What a line is about: a fixed rule name and its target. The evidence behind a line changes; its key does not, so a
/// line the user deleted stays deleted however much new evidence comes.
public struct MemoryKey: Codable, Hashable, Sendable {
  public let kind: String
  public let target: String

  public init(kind: String, target: String) {
    self.kind = kind
    self.target = target
  }

  public static func activity(project: String) -> MemoryKey { MemoryKey(kind: "project_activity", target: project) }
  public static func decisions(target: String) -> MemoryKey { MemoryKey(kind: "decides_requests", target: target) }
}

/// One line MacLounge understood about the user, with the evidence it came from and what the user said about it.
public struct MemoryLine: Codable, Equatable, Sendable {
  public enum State: String, Codable, Sendable { case proposed, confirmed, corrected, deleted }

  public let id: UUID
  public let key: MemoryKey
  /// The project whose reading this line needs, nil for a line from MacLounge's own record.
  public let project: String?
  /// Local discriminator for activity at a reused folder. Absent on legacy lines and other rules.
  fileprivate var activityScope: String?
  public var text: String
  public var evidence: [Evidence]
  public var state: State
  /// The user's own sentence, kept as written.
  public var corrected: String?
  public var decidedAt: Date?
  /// The user asked to be offered this line again; it is, once, with the next evidence.
  public var suggestAgain: Bool
  /// Changes with every change, so an answer to an earlier card changes nothing.
  public var revision: Int

  /// The sentence shown: the user's correction when there is one.
  public var shown: String { corrected ?? text }

  /// Keep the key and answer history that prevent a deleted line from coming back.
  fileprivate var withoutDeletedContent: Self {
    guard state == .deleted else { return self }
    var mark = self
    mark.text = ""
    mark.corrected = nil
    mark.evidence = []
    return mark
  }

  public init(id: UUID, key: MemoryKey, project: String?, text: String, evidence: [Evidence], state: State,
              corrected: String?, decidedAt: Date?, suggestAgain: Bool, revision: Int) {
    self.id = id
    self.key = key
    self.project = project
    self.text = text
    self.evidence = evidence
    self.state = state
    self.corrected = corrected
    self.decidedAt = decidedAt
    self.suggestAgain = suggestAgain
    self.revision = revision
  }
}

/// A line as it goes to the iPhone: the sentence, how many pieces of evidence and from where, never the evidence
/// itself.
public struct MemoryEntry: Codable, Equatable, Sendable {
  public let id: UUID
  public let revision: Int
  public let text: String
  public let state: MemoryLine.State
  public let evidenceCount: Int
  public let sources: [EvidenceSource]
  public let suggestAgain: Bool

  public init(_ line: MemoryLine) {
    let line = line.withoutDeletedContent
    id = line.id
    revision = line.revision
    text = line.shown
    state = line.state
    evidenceCount = line.evidence.count
    sources = Array(Set(line.evidence.map(\.source))).sorted()
    suggestAgain = line.suggestAgain
  }
}

/// What the iPhone shows: one line to answer at a time, the lines kept, and the lines deleted.
public struct MemoryView: Codable, Equatable, Sendable {
  public let card: MemoryEntry?
  public let kept: [MemoryEntry]
  public let deleted: [MemoryEntry]

  public init(card: MemoryEntry?, kept: [MemoryEntry], deleted: [MemoryEntry]) {
    self.card = card
    self.kept = kept
    self.deleted = deleted
  }
}

/// What the user did with a line on the iPhone. Each answer has its own ID and names the line's revision it saw.
public struct MemoryAnswer: Codable, Equatable, Sendable {
  public enum Action: String, Codable, Sendable { case confirm, correct, delete, suggestAgain }

  public let id: UUID
  public let line: UUID
  public let revision: Int
  public let action: Action
  /// The user's sentence for `correct`.
  public let text: String?

  public init(id: UUID = UUID(), line: UUID, revision: Int, action: Action, text: String? = nil) {
    self.id = id
    self.line = line
    self.revision = revision
    self.action = action
    self.text = text
  }
}

/// The lines for the registration in use, in an owner-only file on this Mac. They are about this user on this Mac, so
/// they stay in MacLounge; no copy goes to AgentCottage.
public struct UserMemoryStore: Sendable {
  public static let fileName = "user-memory.json"
  private let folder: URL

  public init(folder: URL) {
    self.folder = folder
  }

  public static func applicationSupport() -> UserMemoryStore {
    UserMemoryStore(folder: DurableFile.applicationSupport(fileName, folder: "MacLounge").url.deletingLastPathComponent())
  }

  private var file: DurableFile { DurableFile(url: folder.appendingPathComponent(Self.fileName)) }

  public struct Saved: Codable, Equatable, Sendable {
    public var registration: String
    public var lines: [MemoryLine]
    public var taken: [UUID]
    /// The user's own decisions in MacLounge, the last 14 days. Earlier saves have none.
    public var decisions: [DirectDecision]?
  }

  public func saved(for registration: String) throws -> Saved? {
    guard let data = try file.read() else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var saved = try decoder.decode(Saved.self, from: data)
    guard saved.registration == registration else { return nil }
    // Older versions left the original sentence on deleted lines. Persist the cleanup before publishing.
    let cleaned = saved.lines.map(\.withoutDeletedContent)
    if cleaned != saved.lines {
      saved.lines = cleaned
      try save(saved)
    }
    return saved
  }

  public func save(_ saved: Saved) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    encoder.dateEncodingStrategy = .iso8601
    try file.write(encoder.encode(saved), permissions: 0o600)
  }

  public func forget() throws {
    try file.remove()
  }
}

/// The Mac's side of the lines: new lines from fixed rules, the user's answers each taken once, and which lines may
/// be used for a decision.
public struct UserMemoryKeeper {
  private let store: UserMemoryStore
  private var saved: UserMemoryStore.Saved?
  private var registration: String?
  public private(set) var failed = false
  /// What the Mac tells the iPhone about its latest answer.
  public private(set) var receipt: SharingReceipt?

  public init(store: UserMemoryStore) {
    self.store = store
  }

  public mutating func use(registration: String?) {
    self.registration = registration
    receipt = nil
    guard let registration else { saved = nil; failed = false; return }
    do {
      saved = try store.saved(for: registration) ?? .init(registration: registration, lines: [], taken: [], decisions: [])
      failed = false
    } catch {
      saved = nil
      failed = true
    }
  }

  public mutating func forget() {
    try? store.forget()
    use(registration: nil)
  }

  public var lines: [MemoryLine] { saved?.lines ?? [] }
  public var decisions: [DirectDecision] { saved?.decisions ?? [] }

  /// Keeps one decision the user made in MacLounge, and only the last 14 days of them.
  @discardableResult
  public mutating func record(_ decision: DirectDecision, at now: Date) -> Bool {
    guard var current = saved, decision.isTheUsers else { return false }
    let since = ActivityWindow.last14Days(until: now).start
    current.decisions = ((current.decisions ?? []) + [decision]).filter { $0.at >= since }.suffix(500).map { $0 }
    return write(current)
  }

  /// A rule found this line in evidence it was allowed to read. Returns how many new lines the user will be asked
  /// about: none for a key that is already asked, kept or corrected, none for a deleted key unless the user asked to
  /// be offered it again, and then once.
  @discardableResult
  public mutating func observe(_ key: MemoryKey, text: String, evidence: [Evidence], project: String?,
                               at now: Date, projects: ProjectReadingKeeper? = nil) -> Int {
    guard var current = saved, !evidence.isEmpty else { return 0 }
    var scope: String?
    if let projects, key.kind == "project_activity" {
      guard let project, key.target == project,
            let verified = projects.activityScope(for: project, registration: registration) else { return 0 }
      scope = verified
    }
    if let i = current.lines.firstIndex(where: { $0.key == key && $0.activityScope == scope }) {
      var line = current.lines[i]
      guard line.state == .deleted, line.suggestAgain else { return 0 }
      line.text = text
      line.evidence = Evidence.ordered(evidence)
      line.state = .proposed
      line.corrected = nil
      line.decidedAt = nil
      line.suggestAgain = false
      line.revision += 1
      current.lines[i] = line
    } else {
      // A legacy decision has no trustworthy setup. Keep its veto at the old folder
      // until the user opts in. Consume that opt-in once, without reusing its ID or proof.
      if scope != nil, let i = current.lines.firstIndex(where: { $0.key == key && $0.activityScope == nil }) {
        let old = current.lines[i]
        if old.state == .corrected { return 0 }
        if old.state == .deleted {
          guard old.suggestAgain else { return 0 }
          current.lines[i].suggestAgain = false
          current.lines[i].revision += 1
        }
      }
      var line = MemoryLine(id: UUID(), key: key, project: project, text: text,
                            evidence: Evidence.ordered(evidence), state: .proposed, corrected: nil,
                            decidedAt: nil, suggestAgain: false, revision: 1)
      line.activityScope = scope
      current.lines.append(line)
    }
    return write(current) ? 1 : 0
  }

  /// Without a verified reading context, only unscoped cards are available.
  public var card: MemoryLine? { nextCard(projects: nil) }

  private func nextCard(projects: ProjectReadingKeeper?) -> MemoryLine? {
    lines.first { $0.state == .proposed && matches($0, projects) }
  }

  private func matches(_ line: MemoryLine, _ projects: ProjectReadingKeeper?) -> Bool {
    guard line.key.kind == "project_activity" else { return true }
    guard let projects else { return line.activityScope == nil }
    guard let id = line.project, id == line.key.target, let scope = line.activityScope else { return false }
    return projects.activityScope(for: id, registration: registration) == scope
  }

  public var view: MemoryView? { view(projects: nil) }

  /// Saved decisions remain available for deletion even when the user stops reading a project.
  public func view(projects: ProjectReadingKeeper?) -> MemoryView? {
    guard saved != nil else { return nil }
    return MemoryView(card: nextCard(projects: projects).map(MemoryEntry.init),
                      kept: lines.filter { $0.state == .confirmed || $0.state == .corrected }.map(MemoryEntry.init),
                      deleted: lines.filter { $0.state == .deleted }.map(MemoryEntry.init))
  }

  public enum Outcome: Equatable, Sendable { case saved, stale, ignored, notSaved }

  /// An answer from the registered iPhone's authenticated status.
  @discardableResult
  public mutating func receive(_ answer: MemoryAnswer, at now: Date, projects: ProjectReadingKeeper? = nil) -> Outcome {
    let outcome = take(answer, at: now, projects: projects)
    receipt = SharingReceipt(id: answer.id, saved: outcome != .notSaved)
    return outcome
  }

  private mutating func take(_ answer: MemoryAnswer, at now: Date, projects: ProjectReadingKeeper?) -> Outcome {
    guard var current = saved else { return failed ? .notSaved : .ignored }
    if current.taken.contains(answer.id) { return .stale }
    guard let i = current.lines.firstIndex(where: { $0.id == answer.line }), current.lines[i].revision == answer.revision
    else { return .ignored }
    var line = current.lines[i]
    if answer.action == .confirm || answer.action == .correct, !matches(line, projects) {
      return .ignored
    }
    switch (answer.action, line.state) {
    case (.confirm, .proposed):
      line.state = .confirmed
    case (.correct, .proposed), (.correct, .confirmed), (.correct, .corrected):
      let text = answer.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !text.isEmpty else { return .ignored }
      line.state = .corrected
      line.corrected = text
    case (.delete, .proposed), (.delete, .confirmed), (.delete, .corrected):
      line.state = .deleted
      line = line.withoutDeletedContent
      line.suggestAgain = false
    case (.suggestAgain, .deleted):
      line.suggestAgain = true
    default:
      return .ignored
    }
    line.decidedAt = now
    line.revision += 1
    current.lines[i] = line
    current.taken = Array((current.taken + [answer.id]).suffix(64))
    return write(current) ? .saved : .notSaved
  }

  /// The lines a decision may use: confirmed by the user, for a project that may still be read. A corrected line is
  /// kept and shown but not used: what the user's sentence means for a decision is not decided here.
  public func usable(reading: Set<String>) -> [MemoryLine] {
    lines.filter { $0.state == .confirmed && $0.activityScope == nil && ($0.project.map(reading.contains) ?? true) }
  }

  public func usable(projects: ProjectReadingKeeper) -> [MemoryLine] {
    let reading = projects.reading
    return lines.filter {
      $0.state == .confirmed && ($0.project.map(reading.contains) ?? true) && matches($0, projects)
    }
  }

  private mutating func write(_ next: UserMemoryStore.Saved) -> Bool {
    do {
      try store.save(next)
      saved = next
      return true
    } catch {
      return false
    }
  }
}
