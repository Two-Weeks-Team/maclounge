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
  /// The user needs to save a choice again. Older Macs omit this field.
  public let unsaved: Bool?
  /// This Mac could not confirm the last run. Distinct from an answer that failed to save.
  public let paused: Bool?

  public init(id: UUID, projects: [ReadableProject], reading: [String], asking: [String], unsaved: Bool? = nil,
              paused: Bool? = nil) {
    self.id = id
    self.projects = projects
    self.reading = reading
    self.asking = asking
    self.unsaved = unsaved
    self.paused = paused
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
    /// Questions replaced after a change of scope. An answer to one is stale.
    public var retired: [UUID]? = nil
    /// Local catalog identity. Never sent to the phone or used as a memory-line key.
    public var repositories: [String: String]? = nil
    /// What each chosen project resolved to in Orca the first time it was read after the choice. Local only.
    public var registrations: [String: String]? = nil

    /// A grant can be resumed by a new process only after a clean quit. Old refusals need no marker.
    struct Run: Codable, Equatable, Sendable {
      let id: UUID
      var finished: Bool
    }
    var run: Run?

    fileprivate mutating func replaceQuestion() {
      retired = Array(((retired ?? []) + [question]).suffix(8))
      question = UUID()
    }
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
  private let run = UUID()
  private var finished = false
  private var openingFailure: ProjectReadingStore.Saved?
  public private(set) var paused = false
  // A temporary loss of the live registration must not discard an unsaved stop.
  private var suspended: (choice: ProjectReadingStore.Saved, receipt: SharingReceipt?, paused: Bool)?
  // A stored choice alone does not prove the current setup after a restart.
  private var verified = Set<String>()
  /// A failed explicit choice can narrow the running selection, never widen it.
  public private(set) var choiceUnsaved = false
  /// The stored catalog could not be verified. Nothing is read until it can be.
  public private(set) var failed = false
  public private(set) var projects: [ReadableProject] = []
  public private(set) var generation = 0
  public private(set) var receipt: SharingReceipt?

  public init(store: ProjectReadingStore) {
    self.store = store
  }

  /// The registration in use, or nil when none.
  public mutating func use(registration: String?) {
    guard !finished else { return }
    verified = []
    generation += 1
    if choiceUnsaved, let saved { suspended = (saved, receipt, paused) }
    choiceUnsaved = false
    paused = false
    self.registration = registration
    receipt = nil
    projects = []
    guard let registration else { saved = nil; failed = false; return }
    if let suspended, suspended.choice.registration == registration {
      saved = suspended.choice
      receipt = suspended.receipt
      paused = suspended.paused
      self.suspended = nil
      choiceUnsaved = true
      failed = false
      return
    }
    do {
      saved = try store.saved(for: registration)
      failed = false
    } catch {
      saved = nil
      failed = true
    }
    if var current = saved, !current.reading.isEmpty, current.run?.id != run {
      // Mark the run before any activity. Otherwise a later failed stop would look exactly
      // like an uninterrupted grant on disk. Never turn a failed stop into a saved refusal.
      if current.run?.finished != true || !write(current) {
        if current.run?.finished == true { openingFailure = current }
        if current.run == nil { current.answered.removeAll { current.reading.contains($0) } }
        current.reading = []
        current.replaceQuestion()
        saved = current
        choiceUnsaved = true
        paused = true
        return
      }
    }
    receipt = saved?.taken.last.map { SharingReceipt(id: $0, saved: true) }
  }

  /// Called only on final termination, after polling stops. Never seal a superseded choice.
  public mutating func finish() {
    guard !finished else { return }
    finished = true
    generation += 1
    verified = []
    defer { saved = nil; registration = nil }
    if var prior = openingFailure, (try? store.saved(for: prior.registration)) == prior {
      // Opening the run failed. If writes recovered, leave an unfinished marker, not a grant.
      prior.run = .init(id: run, finished: false)
      try? store.save(prior)
      return
    }
    guard var current = saved, !failed, !choiceUnsaved, current.run?.id == run,
          (try? store.saved(for: current.registration)) == current else { return }
    current.run?.finished = true
    try? store.save(current)
  }

  /// The registration was removed: its choice goes with it.
  public mutating func forget() {
    try? store.forget()
    use(registration: nil)
    suspended = nil
  }

  /// Keep the memory/deletion key stable, but never pass an old choice to a replacement at the same path.
  @discardableResult
  public mutating func update(catalog: [ProjectCatalog.Entry]) -> Bool {
    let byProject = Dictionary(grouping: catalog, by: { $0.project.id })
    let valid = catalog.filter { $0.repoId != nil && byProject[$0.project.id]?.count == 1 }
    let ids = Dictionary(uniqueKeysWithValues: valid.compactMap { row in row.identity.map { (row.project.id, $0) } })
    return update(projects: valid.map(\.project), repositories: ids)
  }

  /// The projects Orca has now. Returns whether the cat should ask: once for every project the user has not seen in
  /// a choice yet.
  @discardableResult
  public mutating func update(projects: [ReadableProject]) -> Bool {
    update(projects: projects, repositories: nil)
  }

  private mutating func update(projects: [ReadableProject], repositories: [String: String]?) -> Bool {
    self.projects = projects
    verified.formIntersection(reading)
    guard let registration, !failed else { return false }
    var current = saved ?? .init(registration: registration, question: UUID(), reading: [], answered: [], raised: [],
                                 taken: [])
    if let repositories {
      let seen = Set(current.raised + current.answered + current.reading)
      let replaced = Set(repositories.keys.filter { seen.contains($0) && current.repositories?[$0] != repositories[$0] })
      if !replaced.isEmpty {
        current.replaceQuestion()
        current.reading.removeAll(where: replaced.contains)
        // Keep an explicit refusal on upgrade. An old grant that did not record the remote needs a fresh choice.
        let declined = Set(current.answered).subtracting(saved?.reading ?? [])
        let before = current.repositories
        let upgraded = { (id: String) -> Bool in
          guard let old = before?[id] else { return true }
          return !old.contains("\u{1f}") && repositories[id]?.hasPrefix(old + "\u{1f}") == true
        }
        current.answered.removeAll { replaced.contains($0) && !(declined.contains($0) && upgraded($0)) }
        current.raised.removeAll(where: replaced.contains)
      }
      current.repositories = (current.repositories ?? [:]).merging(repositories) { _, new in new }
    }
    let fresh = projects.map(\.id).filter { !current.answered.contains($0) && !current.raised.contains($0) }
    guard !fresh.isEmpty || current != saved else { return false }
    current.raised += fresh
    if choiceUnsaved {
      // Refresh catalog identities without committing a partial choice in the background.
      apply(current)
      return false
    }
    guard write(current) else { failed = true; return false }
    return !fresh.isEmpty
  }

  /// The repository and remote a project was chosen as, nil when the choice did not record one.
  public func identity(of id: String) -> String? { saved?.repositories?[id] }

  /// What Orca named a chosen project the first time it was read, nil before that read.
  public func registration(of id: String) -> String? { saved?.registrations?[id] }

  /// The folders a change may be offered in, by project ID: only a list row that is the repository and remote the
  /// user chose, after the first read named it in Orca. The same condition as reading it; Orca is asked again just
  /// before the change itself.
  public func chosenFolders(in catalog: [ProjectCatalog.Entry]) -> [String: String] {
    let reading = self.reading
    let rows = catalog.filter { entry in
      let id = entry.project.id
      guard reading.contains(id), entry.remote != nil, let identity = entry.identity else { return false }
      return self.identity(of: id) == identity && registration(of: id) != nil
    }
    // A project listed twice names no one folder.
    return Dictionary(grouping: rows, by: \.project.id).compactMapValues { $0.count == 1 ? $0[0].folder : nil }
  }

  /// Local proof only. A saved folder list cannot establish a current Orca setup.
  public struct CacheFolders: Sendable {
    public let registration: String?
    public let paths: [String: String]
    public let bindings: [String: String]
  }

  public func cacheFolders(in catalog: [ProjectCatalog.Entry]) -> CacheFolders {
    // An effective, narrowed read permission is not a confirmed selection for file changes.
    guard !choiceUnsaved, !failed else { return CacheFolders(registration: registration, paths: [:], bindings: [:]) }
    let chosen = chosenFolders(in: catalog)
    let byID = Dictionary(grouping: catalog, by: \.project.id)
    var bindings = [String: String]()
    for (id, path) in chosen {
      guard byID[id]?.count == 1, ReadableProject.id(path: path) == id,
            let scope = activityScope(for: id, registration: registration) else { continue }
      bindings[id] = RoomSync.sha256("maclounge.cache:" + scope)
    }
    return CacheFolders(registration: registration, paths: chosen.filter { bindings[$0.key] != nil },
                        bindings: bindings)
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
                           asking: asking, unsaved: choiceUnsaved, paused: paused ? true : nil)
  }

  /// What a chosen project resolved to in Orca, just before anything is read there. The first one after the choice
  /// is kept with it. A different one later means the choice no longer names the same project: that choice is
  /// dropped, the user is asked again and nothing is read.
  @discardableResult
  public mutating func confirm(project id: String, registration key: String) -> Bool {
    guard !failed, var current = saved, reading.contains(id) else { return false }
    if let kept = current.registrations?[id] {
      if kept == key {
        verified.insert(id)
        return true
      }
      verified.remove(id)
      current.replaceQuestion()
      current.reading.removeAll { $0 == id }
      current.answered.removeAll { $0 == id }
      current.raised.removeAll { $0 == id }
      if choiceUnsaved { apply(current) }
      else if !write(current) { failed = true }
      return false
    }
    guard !choiceUnsaved else { return false }
    var registrations = current.registrations ?? [:]
    registrations[id] = key
    current.registrations = registrations
    guard write(current) else { return false }
    verified.insert(id)
    return true
  }

  /// Local only. The display name can change and the same folder can host a different setup.
  func activityScope(for id: String, registration: String?) -> String? {
    guard let registration, registration == self.registration, verified.contains(id), reading.contains(id),
          let binding = saved?.registrations?[id], !binding.isEmpty, let identity = identity(of: id) else { return nil }
    return RoomSync.sha256("maclounge.activity:" + RoomSync.sha256(identity) + binding)
  }

  /// Whether a read started in this generation may still be used.
  public func accepts(_ generation: Int) -> Bool { generation == self.generation }

  /// The user's change on this Mac: the whole set of projects that may be read.
  @discardableResult
  public mutating func choose(reading: [String]) -> Bool {
    guard var current = saved else { return false }
    current.replaceQuestion()
    current.reading = reading.filter { id in projects.contains { $0.id == id } }
    current.answered = Array(Set(current.answered).union(projects.map(\.id))).sorted()
    receipt = nil
    return saveChoice(current)
  }

  /// An answer from the registered iPhone's authenticated status.
  @discardableResult
  public mutating func receive(_ answer: ProjectAnswer) -> Outcome {
    guard var current = saved else { return .ignored }
    if receipt == SharingReceipt(id: answer.id, saved: false) { return .notSaved }
    if current.retired?.contains(answer.question) == true { return .stale }
    guard answer.question == current.question else { return .wrongRegistration }
    if current.taken.contains(answer.id) {
      receipt = SharingReceipt(id: answer.id, saved: true)
      return .stale
    }
    current.reading = answer.reading.filter { id in projects.contains { $0.id == id } }
    current.answered = Array(Set(current.answered).union(projects.map(\.id))).sorted()
    current.taken = Array((current.taken + [answer.id]).suffix(32))
    if choiceUnsaved || !Set(saved?.reading ?? []).isSubset(of: current.reading) {
      current.replaceQuestion()
    }
    guard saveChoice(current) else {
      receipt = SharingReceipt(id: answer.id, saved: false)
      return .notSaved
    }
    receipt = SharingReceipt(id: answer.id, saved: true)
    return .saved
  }

  private mutating func saveChoice(_ proposed: ProjectReadingStore.Saved) -> Bool {
    paused = false
    if write(proposed) {
      choiceUnsaved = false
      return true
    }
    // Do not acknowledge the failed answer or accept a delayed grant to its question.
    guard var limited = saved else { return false }
    limited.reading.removeAll { !proposed.reading.contains($0) }
    limited.replaceQuestion()
    choiceUnsaved = true
    apply(limited)
    return false
  }

  private mutating func apply(_ next: ProjectReadingStore.Saved) {
    let before = Set(saved?.reading ?? [])
    saved = next
    verified.formIntersection(reading)
    if Set(next.reading) != before { generation += 1 }
  }

  private mutating func write(_ proposed: ProjectReadingStore.Saved) -> Bool {
    var next = proposed
    next.run = next.reading.isEmpty ? nil : .init(id: run, finished: false)
    // A registration is kept only with a choice to read: a new choice starts from what Orca says then.
    if let kept = next.registrations {
      let left = kept.filter { next.reading.contains($0.key) }
      next.registrations = left.isEmpty ? nil : left
    }
    do {
      try store.save(next)
      openingFailure = nil
      apply(next)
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
    public let repoId: String?
    /// The remote Orca named for this registration in the list, lowercased. Local only: never sent to the iPhone.
    public let remote: String?

    /// What the user is asked about: this repository with this remote. Kept on this Mac as a digest only.
    public var identity: String? {
      repoId.map { $0 + "\u{1f}" + (remote.map { RoomSync.sha256("maclounge.remote:" + $0).prefix(16) } ?? "") }
    }
  }

  public static let arguments = ["repo", "list", "--json"]

  public static func parse(_ data: Data) -> [Entry] {
    guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let repos = ((value["result"] as? [String: Any])?["repos"] ?? value["repos"]) as? [[String: Any]]
    else { return [] }
    let ok = (value["ok"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
    let paths = repos.compactMap { repo -> String? in
      guard let path = repo["path"] as? String, path.hasPrefix("/") else { return nil }
      return URL(fileURLWithPath: path).standardizedFileURL.path
    }
    let byFolder = Dictionary(grouping: paths, by: { $0 })
    let byID = Dictionary(grouping: repos.compactMap { $0["id"] as? String }, by: { $0 })
    var seen = Set<String>()
    return repos.compactMap { repo in
      guard repo["kind"] as? String == "git", let path = repo["path"] as? String, path.hasPrefix("/"),
            let name = (repo["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !name.isEmpty else { return nil }
      let folder = URL(fileURLWithPath: path).standardizedFileURL.path
      let id = ReadableProject.id(path: folder)
      guard seen.insert(id).inserted else { return nil }
      let repoId = (repo["id"] as? String).flatMap { candidate in
        ok && path.utf8.elementsEqual(folder.utf8) && OrcaWorkspaces.isID(candidate) && byID[candidate]?.count == 1
          && byFolder[folder]?.count == 1 ? candidate : nil
      }
      let remote = ((repo["gitRemoteIdentity"] as? [String: Any])?["canonicalKey"] as? String)
        .flatMap { $0.isEmpty ? nil : $0.lowercased() }
      return Entry(project: ReadableProject(id: id, name: String(name.prefix(80))), folder: folder, repoId: repoId,
                   remote: remote)
    }
  }
}
