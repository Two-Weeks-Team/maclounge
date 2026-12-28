import Foundation

/// Whether the Mac sends requests and updates to the registered iPhone, as that iPhone chose.
public enum PhoneSharing: String, Codable, Equatable, Sendable {
  /// Nothing chosen for this registration yet: the Mac asks the iPhone once and sends nothing else.
  case notAsked
  case receive
  /// Never asked again; the user can change it later from either side.
  case decline
  /// The saved choice can't be read or understood. Nothing is sent and nothing is asked.
  case unreadable

  /// Whether requests and updates go to the iPhone.
  public var sends: Bool { self == .receive }
  /// Whether the Mac asks the iPhone to choose.
  public var asks: Bool { self == .notAsked }
  /// Whether the iPhone may send this as the user's choice.
  public var isAnswer: Bool { self == .receive || self == .decline }
}

/// One answer the user gave on the iPhone. Each answer has its own ID, so the Mac takes it once however often it
/// arrives, and a copy that arrives after the user changed the choice on the Mac changes nothing.
public struct SharingAnswer: Codable, Equatable, Sendable {
  public let id: UUID
  public let choice: PhoneSharing

  /// The Mac setting on screen when the user chose. Earlier peers omit this.
  public let revision: UUID?

  public init(id: UUID = UUID(), choice: PhoneSharing, revision: UUID? = nil) {
    self.revision = revision
    self.id = id
    self.choice = choice
  }
}

/// What the Mac did with the iPhone's answer with this ID: saved it (or had already), or could not save it.
public struct SharingReceipt: Codable, Equatable, Sendable {
  public let id: UUID
  public let saved: Bool

  public init(id: UUID, saved: Bool) {
    self.id = id
    self.saved = saved
  }
}

/// The choice for the current registration, kept in an owner-only file. The file names the registration only by a tag
/// derived from its key (`VisitRegistration.tag`), never the key, so another registration finds nothing chosen.
public struct PhoneSharingStore: Sendable {
  public static let fileName = "phone-sharing.json"
  private let folder: URL

  public init(folder: URL) {
    self.folder = folder
  }

  /// The store in the app's Application Support folder, kept apart per registration by the tag.
  public static func applicationSupport() -> PhoneSharingStore {
    PhoneSharingStore(folder: DurableFile.applicationSupport(fileName, folder: "MacLounge").url.deletingLastPathComponent())
  }

  private var file: DurableFile { DurableFile(url: folder.appendingPathComponent(Self.fileName)) }

  /// While this Mac is allowed to send, the file cannot by itself authorize another launch.
  /// An older Mac also understands the outer unreadable choice as a hold.
  private struct Receiving: Codable {
    let id: UUID
    let completed: Bool
  }

  private struct Saved: Codable {
    let registration: String
    let choice: PhoneSharing
    /// The last answer from the iPhone that the Mac took, kept with the choice so a copy of it is not taken again,
    /// also after the Mac app restarts.
    let answer: UUID?
    var receiving: Receiving?

    var valid: Bool {
      guard let receiving else { return choice.isAnswer }
      return choice == (receiving.completed ? .receive : .unreadable)
    }
  }

  /// What was chosen for this registration: `notAsked` when nothing is saved or the file belongs to another
  /// registration, `unreadable` when the file can't be read or names no choice this app knows.
  public func choice(for registration: String) -> PhoneSharing { saved(for: registration).choice }

  /// The choice and the ID of the last iPhone answer taken for this registration.
  public func saved(for registration: String) -> (choice: PhoneSharing, answer: UUID?) {
    let state = load(for: registration, opening: nil)
    return (state.choice, state.answer)
  }

  /// A start I/O error leaves no guarantee that this launch changed the old file.
  fileprivate func load(for registration: String, opening run: UUID?)
    -> (choice: PhoneSharing, answer: UUID?, unavailable: Bool, unguardedRun: UUID?) {
    let data: Data?
    do { data = try file.read() } catch { return (.unreadable, nil, true, nil) }
    guard let data else { return (.notAsked, nil, false, nil) }
    guard let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.valid else {
      return (.unreadable, nil, false, nil)
    }
    guard saved.registration == registration else { return (.notAsked, nil, false, nil) }
    guard let run, saved.choice != .decline else { return (saved.choice, saved.answer, false, nil) }
    // Pre-guard receive and an unsaved stop left identical bytes. Preserve them for confirmation.
    guard let previous = saved.receiving else { return (.unreadable, saved.answer, false, nil) }
    if !previous.completed {
      // A second connection in this run may continue. A different run needs a new choice.
      return (previous.id == run ? .receive : .unreadable, saved.answer, false, nil)
    }
    do {
      try save(.receive, for: registration, answer: saved.answer, running: run)
      return (.receive, saved.answer, false, nil)
    } catch { return (.unreadable, saved.answer, true, previous.id) }
  }

  /// A clean permission was read, but marking it in use failed. If storage has recovered
  /// at quit, invalidate only that exact permission. This never records a user answer.
  fileprivate func hold(_ registration: String, answer: UUID?, previous: UUID, run: UUID) throws {
    guard try file.read() == receiving(registration, answer, previous, completed: true) else { return }
    try file.write(receiving(registration, answer, run, completed: false), permissions: 0o600)
  }

  /// Saves the user's answer for this registration, replacing any other registration's, with the ID of the last
  /// iPhone answer taken. Throws when it could not be saved; the earlier file stays as it was, so nothing reads as
  /// receive that was not saved. The file is the owner's only before it takes the earlier one's place.
  public func save(_ choice: PhoneSharing, for registration: String, answer: UUID? = nil) throws {
    try save(choice, for: registration, answer: answer, running: nil)
  }

  fileprivate func save(_ choice: PhoneSharing, for registration: String, answer: UUID?, running run: UUID?) throws {
    guard choice.isAnswer else { throw CocoaError(.coderInvalidValue) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let record: Data
    if let run, choice == .receive {
      record = try receiving(registration, answer, run, completed: false)
    } else {
      record = try encode(Saved(registration: registration, choice: choice, answer: answer))
    }
    try file.write(record, permissions: 0o600)
  }

  /// Only the lock owner in applicationWillTerminate can finish its own active setting.
  fileprivate func finish(_ registration: String, answer: UUID?, run: UUID) throws {
    guard try file.read() == receiving(registration, answer, run, completed: false) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    try file.write(receiving(registration, answer, run, completed: true), permissions: 0o600)
  }

  private func receiving(_ registration: String, _ answer: UUID?, _ run: UUID, completed: Bool) throws -> Data {
    try encode(Saved(registration: registration, choice: completed ? .receive : .unreadable, answer: answer,
                     receiving: Receiving(id: run, completed: completed)))
  }

  private func encode(_ saved: Saved) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(saved)
  }

  /// The registration was removed: its choice goes with it.
  public func forget() throws {
    try file.remove()
  }
}

/// The Mac applies a stop immediately. Permission to send must be saved first.
public struct PhoneSharingKeeper {
  public private(set) var value: PhoneSharing = .notAsked
  /// What the Mac tells the iPhone about its latest answer.
  public private(set) var receipt: SharingReceipt?
  /// The last write failed. The effective choice can be off while the file still says receive.
  public private(set) var failed = false
  private let store: PhoneSharingStore
  private let run: UUID?
  private var finished = false
  private struct Pause {
    var id = UUID()
    let unavailable: Bool
    var unguardedRun: UUID?
  }
  private var paused: [String: Pause] = [:]
  /// Even the first marker could not be saved. There may still be a clean choice on disk.
  public var couldResumeAfterQuit: Bool {
    registration.flatMap { paused[$0]?.unavailable } ?? false
  }
  private var registration: String?
  /// The last iPhone answer taken, as saved.
  private var taken: UUID?
  /// Changes on a new registration, relaunch or explicit choice, even if the write fails.
  public private(set) var revision = UUID()
  // Older phones cannot echo a revision. Remember their superseded IDs for this run.
  private var legacyAnswers: [String: Set<UUID>] = [:]

  // Reconnecting can reload the file before the user has retried. A failed enable must not lift a stop.
  private struct Failure {
    var stop: UUID?
    let taken: UUID?
  }
  private var failures: [String: Failure] = [:]
  /// Saving Off is an explicit choice even when the previous run's intent is unknown.
  public var stopRetryID: UUID? { registration.flatMap { failures[$0]?.stop ?? paused[$0]?.id } }

  // A later change on the Mac does not turn a failed iPhone answer into a saved answer.
  private var refused: [String: UUID] = [:]

  public init(store: PhoneSharingStore) {
    self.store = store
    run = nil
  }

  /// Use once under the Mac app lock, before the first registration can send.
  public init(startingMacWith store: PhoneSharingStore) {
    self.store = store
    run = UUID()
  }

  /// Only after quit is final. A failed stop must never certify a clean permission.
  @discardableResult
  public mutating func finish() -> Bool {
    guard let run, !finished else { return false }
    defer {
      finished = true
      registration = nil
      value = .unreadable
      receipt = nil
      failed = false
    }
    guard let registration else { return false }
    if let previous = paused[registration]?.unguardedRun {
      try? store.hold(registration, answer: taken, previous: previous, run: run)
      return false
    }
    guard !failed else { return false }
    guard value.sends else { return value == .decline && store.choice(for: registration) == .decline }
    do {
      try store.finish(registration, answer: taken, run: run)
      return true
    } catch { return false }
  }

  /// The registration in use, or nil when none. A new registration has its own choice, so a choice made for one
  /// iPhone never goes to another.
  public mutating func use(registration: String?) {
    guard !finished else { return }
    let changed = self.registration != registration
    if changed { revision = UUID() }
    if let registration, changed, failures[registration]?.stop != nil {
      failures[registration]?.stop = UUID()
    }
    self.registration = registration
    let failure = registration.flatMap { failures[$0] }
    let rejected = registration.flatMap { refused[$0] }
    let saved = registration.map { tag in
      store.load(for: tag, opening: paused[tag] == nil && failure?.stop == nil ? run : nil)
    } ?? (.notAsked, nil, false, nil)
    if let registration, run != nil, failure?.stop == nil,
       saved.choice == .unreadable || paused[registration] != nil {
      if paused[registration] == nil { paused[registration] = Pause(unavailable: saved.unavailable, unguardedRun: saved.unguardedRun) }
      else if changed { paused[registration]?.id = UUID() }
      value = .unreadable
    } else {
      value = failure?.stop != nil ? .decline : saved.choice
    }
    taken = saved.answer ?? failure?.taken
    if let registration, let taken { legacyAnswers[registration, default: []].insert(taken) }
    receipt = rejected.map { SharingReceipt(id: $0, saved: false) }
      ?? saved.answer.map { SharingReceipt(id: $0, saved: true) }
    failed = failure != nil
  }

  /// The registration was removed: its choice goes with it.
  public mutating func forget() {
    guard !finished else { return }
    if (try? store.forget()) != nil {
      paused.removeAll()
      failures.removeAll()
      refused.removeAll()
      legacyAnswers.removeAll()
    }
    use(registration: nil)
  }

  /// The Mac may explicitly retry a stop even though the switch is already off.
  @discardableResult
  public mutating func choose(_ choice: PhoneSharing) -> Bool {
    guard let registration, choice.isAnswer else { return false }
    guard choice != value || failed else { return true }
    return save(choice, for: registration)
  }

  /// An answer from the registered iPhone's authenticated status.
  public mutating func receive(_ answer: SharingAnswer, respondingTo pollRevision: UUID? = nil) {
    guard let registration, answer.choice.isAnswer else { return }
    if answer.id == refused[registration] {
      receipt = SharingReceipt(id: answer.id, saved: false)
      return
    }
    // A copy changes nothing, whatever was chosen on the Mac since.
    if answer.id == taken {
      receipt = SharingReceipt(id: answer.id, saved: true)
      return
    }
    if let source = answer.revision {
      guard source == revision else {
        receipt = SharingReceipt(id: answer.id, saved: false)
        return
      }
    } else if !legacyAnswers[registration, default: []].insert(answer.id).inserted {
      receipt = SharingReceipt(id: answer.id, saved: false)
      return
    }
    // Even when the phone cannot echo a revision, the Mac knows which poll it answered.
    if let pollRevision, pollRevision != revision {
      receipt = SharingReceipt(id: answer.id, saved: false)
      return
    }
    _ = save(answer.choice, for: registration, answering: answer.id)
  }

  private mutating func save(_ choice: PhoneSharing, for registration: String, answering id: UUID? = nil) -> Bool {
    revision = UUID()
    do {
      try store.save(choice, for: registration, answer: id ?? taken, running: run)
      paused[registration] = nil
      value = choice
      failures[registration] = nil
      failed = false
      if let id {
        taken = id
        refused[registration] = nil
        receipt = SharingReceipt(id: id, saved: true)
      }
      return true
    } catch {
      let stopped = choice == .decline || failures[registration]?.stop != nil
      failures[registration] = Failure(stop: stopped ? UUID() : nil, taken: taken)
      if stopped { value = .decline }
      else if value.sends {
        if run != nil {
          paused[registration] = Pause(unavailable: false)
          value = .unreadable
        } else {
          value = store.choice(for: registration)
        }
      }
      failed = true
      if let id {
        refused[registration] = id
        receipt = SharingReceipt(id: id, saved: false)
      }
      return false
    }
  }
}
