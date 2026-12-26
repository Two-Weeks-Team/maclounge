import Foundation

/// A project on this Mac that the user may let MacLounge read. It goes to the iPhone by an opaque ID and the name Orca
/// shows, never by its path.
public struct ReadableProject: Codable, Equatable, Hashable, Sendable {
  public let id: String
  public let name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }

  /// The ID for a project folder: the same folder always has the same ID on this Mac, and the ID does not show the
  /// path or the user's name.
  public static func id(path: String) -> String {
    "p-" + RoomSync.sha256("maclounge.project:" + URL(fileURLWithPath: path).standardizedFileURL.path).prefix(16)
  }
}

/// What the Mac asks the registered iPhone about reading projects: every project Orca has, which ones are read now,
/// and which ones the user has not been asked about yet. The question ID belongs to this registration, so an answer
/// given to another registration is never taken.
public struct ProjectQuestion: Codable, Equatable, Sendable {
  public let id: UUID
  public let projects: [ReadableProject]
  public let reading: [String]
  /// Projects added since the user last chose, or all of them before the first choice.
  public let asking: [String]

  public init(id: UUID, projects: [ReadableProject], reading: [String], asking: [String]) {
    self.id = id
    self.projects = projects
    self.reading = reading
    self.asking = asking
  }
}

/// The user's choice on the iPhone: the whole set of projects that may be read, an empty set for none. Each answer has
/// its own ID and names the question it answers.
public struct ProjectAnswer: Codable, Equatable, Sendable {
  public let id: UUID
  public let question: UUID
  public let reading: [String]

  public init(id: UUID = UUID(), question: UUID, reading: [String]) {
    self.id = id
    self.question = question
    self.reading = reading
  }
}

/// Which projects MacLounge may read for the current registration, kept in an owner-only file next to the sharing
/// choice. Nothing is read before the user chose, and a project the user has not been asked about is never read.
public struct ProjectReadingStore: Sendable {
  public static let fileName = "project-reading.json"
  private let folder: URL

  public init(folder: URL) {
    self.folder = folder
  }

  public static func applicationSupport() -> ProjectReadingStore {
    ProjectReadingStore(folder: DurableFile.applicationSupport(fileName, folder: "MacLounge").url.deletingLastPathComponent())
  }

  private var file: DurableFile { DurableFile(url: folder.appendingPathComponent(Self.fileName)) }

  public struct Saved: Codable, Equatable, Sendable {
    public var registration: String
    public var question: UUID
    public var reading: [String]
    /// Projects the user has seen in a choice: not asked about again.
    public var answered: [String]
    /// Projects the cat has asked about: asked once, also when the user has not answered yet.
    public var raised: [String]
    /// The last iPhone answers taken, so a copy is never taken again, also after a restart.
    public var taken: [UUID]
    /// Questions the Mac replaced by changing the choice itself: an answer to one is stale.
    public var retired: [UUID]? = nil
  }

  /// What was saved for this registration, nil when nothing is or the file belongs to another registration. Throws
  /// when the file can't be read: then nothing is read at all.
  public func saved(for registration: String) throws -> Saved? {
    guard let data = try file.read() else { return nil }
    let saved = try JSONDecoder().decode(Saved.self, from: data)
    return saved.registration == registration ? saved : nil
  }

  public func save(_ saved: Saved) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    try file.write(encoder.encode(saved), permissions: 0o600)
  }

  public func forget() throws {
    try file.remove()
  }
}

/// The Mac's side of the reading choice for the registration in use: the projects there are, what the user allowed,
/// the iPhone's answers each taken once, and a generation that changes with every change of choice so a read started
/// before the change is thrown away.
public struct ProjectReadingKeeper {
  public enum Outcome: Equatable, Sendable {
    case saved, stale, wrongRegistration, notSaved, ignored
  }

  private let store: ProjectReadingStore
  private var saved: ProjectReadingStore.Saved?
  private var registration: String?
  /// The file could not be read or written: nothing is read until it can be.
  public private(set) var failed = false
  public private(set) var projects: [ReadableProject] = []
  public private(set) var generation = 0
  public private(set) var receipt: SharingReceipt?

  public init(store: ProjectReadingStore) {
    self.store = store
  }

  /// The registration in use, or nil when none.
  public mutating func use(registration: String?) {
    self.registration = registration
    generation += 1
    receipt = nil
    projects = []
    guard let registration else { saved = nil; failed = false; return }
    do {
      saved = try store.saved(for: registration)
      failed = false
    } catch {
      saved = nil
      failed = true
    }
    receipt = saved?.taken.last.map { SharingReceipt(id: $0, saved: true) }
  }

  /// The registration was removed: its choice goes with it.
  public mutating func forget() {
    try? store.forget()
    use(registration: nil)
  }

  /// The projects Orca has now. Returns whether the cat should ask: once for every project the user has not seen in
  /// a choice yet.
  @discardableResult
  public mutating func update(projects: [ReadableProject]) -> Bool {
    self.projects = projects
    guard let registration, !failed else { return false }
    var current = saved ?? .init(registration: registration, question: UUID(), reading: [], answered: [], raised: [],
                                 taken: [])
    let fresh = asking.filter { !current.raised.contains($0) }
    guard !fresh.isEmpty || saved == nil else { return false }
    current.raised += fresh
    guard write(current) else { return false }
    return !fresh.isEmpty
  }

  /// The project IDs that may be read now: chosen by the user and still in Orca.
  public var reading: Set<String> {
    guard !failed, let saved else { return [] }
    return Set(saved.reading).intersection(projects.map(\.id))
  }

  /// Projects the user has not seen in a choice yet.
  public var asking: [String] {
    guard registration != nil, !failed else { return [] }
    let answered = Set(saved?.answered ?? [])
    return projects.map(\.id).filter { !answered.contains($0) }
  }

  /// What goes to the iPhone, nil without a registration or when the choice can't be kept.
  public var question: ProjectQuestion? {
    guard registration != nil, !failed, let saved else { return nil }
    return ProjectQuestion(id: saved.question, projects: projects, reading: projects.map(\.id).filter(reading.contains),
                           asking: asking)
  }

  /// Whether a read started in this generation may still be used.
  public func accepts(_ generation: Int) -> Bool { generation == self.generation }

  /// The user's change on this Mac: the whole set of projects that may be read.
  @discardableResult
  public mutating func choose(reading: [String]) -> Bool {
    guard var current = saved else { return false }
    // A new question, so an iPhone answer still on its way to the old one can't undo this change.
    current.retired = Array(((current.retired ?? []) + [current.question]).suffix(8))
    current.question = UUID()
    current.reading = reading.filter { id in projects.contains { $0.id == id } }
    current.answered = Array(Set(current.answered).union(projects.map(\.id))).sorted()
    return write(current)
  }

  /// An answer from the registered iPhone's authenticated status.
  @discardableResult
  public mutating func receive(_ answer: ProjectAnswer) -> Outcome {
    guard var current = saved else { return .ignored }
    if current.retired?.contains(answer.question) == true { return .stale }
    guard answer.question == current.question else { return .wrongRegistration }
    if current.taken.contains(answer.id) {
      receipt = SharingReceipt(id: answer.id, saved: true)
      return .stale
    }
    if receipt == SharingReceipt(id: answer.id, saved: false) { return .notSaved }
    current.reading = answer.reading.filter { id in projects.contains { $0.id == id } }
    current.answered = Array(Set(current.answered).union(projects.map(\.id))).sorted()
    current.taken = Array((current.taken + [answer.id]).suffix(32))
    guard write(current) else {
      receipt = SharingReceipt(id: answer.id, saved: false)
      return .notSaved
    }
    receipt = SharingReceipt(id: answer.id, saved: true)
    return .saved
  }

  private mutating func write(_ next: ProjectReadingStore.Saved) -> Bool {
    let before = Set(saved?.reading ?? [])
    do {
      try store.save(next)
      saved = next
      if Set(next.reading) != before { generation += 1 }
      return true
    } catch {
      return false
    }
  }
}

/// The projects Orca knows on this Mac, from `orca repo list --json`: only git projects, by name and folder. Listing
/// them is what the question shows; nothing inside a project is read for it.
public enum ProjectCatalog {
  public struct Entry: Equatable, Sendable {
    public let project: ReadableProject
    public let folder: String
  }

  public static let arguments = ["repo", "list", "--json"]

  public static func parse(_ data: Data) -> [Entry] {
    guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let repos = ((value["result"] as? [String: Any])?["repos"] ?? value["repos"]) as? [[String: Any]]
    else { return [] }
    var seen = Set<String>()
    return repos.compactMap { repo in
      guard repo["kind"] as? String == "git", let path = repo["path"] as? String, path.hasPrefix("/"),
            let name = (repo["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !name.isEmpty else { return nil }
      let folder = URL(fileURLWithPath: path).standardizedFileURL.path
      let id = ReadableProject.id(path: folder)
      guard seen.insert(id).inserted else { return nil }
      return Entry(project: ReadableProject(id: id, name: String(name.prefix(80))), folder: folder)
    }
  }
}
