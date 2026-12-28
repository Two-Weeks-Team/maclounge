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

  public init(id: UUID = UUID(), choice: PhoneSharing) {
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

  private struct Saved: Codable {
    let registration: String
    let choice: PhoneSharing
    /// The last answer from the iPhone that the Mac took, kept with the choice so a copy of it is not taken again,
    /// also after the Mac app restarts.
    let answer: UUID?
  }

  /// What was chosen for this registration: `notAsked` when nothing is saved or the file belongs to another
  /// registration, `unreadable` when the file can't be read or names no choice this app knows.
  public func choice(for registration: String) -> PhoneSharing { saved(for: registration).choice }

  /// The choice and the ID of the last iPhone answer taken for this registration.
  public func saved(for registration: String) -> (choice: PhoneSharing, answer: UUID?) {
    let data: Data?
    do { data = try file.read() } catch { return (.unreadable, nil) }
    guard let data else { return (.notAsked, nil) }
    guard let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.choice.isAnswer else {
      return (.unreadable, nil)
    }
    return saved.registration == registration ? (saved.choice, saved.answer) : (.notAsked, nil)
  }

  /// Saves the user's answer for this registration, replacing any other registration's, with the ID of the last
  /// iPhone answer taken. Throws when it could not be saved; the earlier file stays as it was, so nothing reads as
  /// receive that was not saved. The file is the owner's only before it takes the earlier one's place.
  public func save(_ choice: PhoneSharing, for registration: String, answer: UUID? = nil) throws {
    guard choice.isAnswer else { throw CocoaError(.coderInvalidValue) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    try file.write(encoder.encode(Saved(registration: registration, choice: choice, answer: answer)), permissions: 0o600)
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
  private var registration: String?
  /// The last iPhone answer taken, as saved.
  private var taken: UUID?

  // Reconnecting can reload the file before the user has retried. A failed enable must not lift a stop.
  private struct Failure {
    var stop: UUID?
    let taken: UUID?
  }
  private var failures: [String: Failure] = [:]
  /// Only a stop that is still in memory can be saved by the stop-only button.
  public var stopRetryID: UUID? { registration.flatMap { failures[$0]?.stop } }

  // A later change on the Mac does not turn a failed iPhone answer into a saved answer.
  private var refused: [String: UUID] = [:]

  public init(store: PhoneSharingStore) {
    self.store = store
  }

  /// The registration in use, or nil when none. A new registration has its own choice, so a choice made for one
  /// iPhone never goes to another.
  public mutating func use(registration: String?) {
    if let registration, self.registration != registration, failures[registration]?.stop != nil {
      failures[registration]?.stop = UUID()
    }
    self.registration = registration
    let saved = registration.map(store.saved(for:)) ?? (.notAsked, nil)
    let failure = registration.flatMap { failures[$0] }
    let rejected = registration.flatMap { refused[$0] }
    value = failure?.stop != nil ? .decline : saved.choice
    taken = saved.answer ?? failure?.taken
    receipt = rejected.map { SharingReceipt(id: $0, saved: false) }
      ?? saved.answer.map { SharingReceipt(id: $0, saved: true) }
    failed = failure != nil
  }

  /// The registration was removed: its choice goes with it.
  public mutating func forget() {
    if (try? store.forget()) != nil {
      failures.removeAll()
      refused.removeAll()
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
  public mutating func receive(_ answer: SharingAnswer) {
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
    _ = save(answer.choice, for: registration, answering: answer.id)
  }

  private mutating func save(_ choice: PhoneSharing, for registration: String, answering id: UUID? = nil) -> Bool {
    do {
      try store.save(choice, for: registration, answer: id ?? taken)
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
      let stopped = choice == .decline || stopRetryID != nil
      failures[registration] = Failure(stop: stopped ? UUID() : nil, taken: taken)
      if stopped { value = .decline }
      else if value.sends { value = store.choice(for: registration) }
      failed = true
      if let id {
        refused[registration] = id
        receipt = SharingReceipt(id: id, saved: false)
      }
      return false
    }
  }
}
