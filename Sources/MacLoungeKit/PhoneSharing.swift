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

/// The Mac's side of the choice: what is saved for the registration in use, the user's changes on the Mac, and the
/// iPhone's answers, each taken once.
public struct PhoneSharingKeeper {
  public private(set) var value: PhoneSharing = .notAsked
  /// What the Mac tells the iPhone about its latest answer.
  public private(set) var receipt: SharingReceipt?
  /// Whether the last change could not be saved; the earlier choice stays.
  public private(set) var failed = false
  private let store: PhoneSharingStore
  private var registration: String?
  /// The last iPhone answer taken, as saved.
  private var taken: UUID?

  public init(store: PhoneSharingStore) {
    self.store = store
  }

  /// The registration in use, or nil when none. A new registration has its own choice, so a choice made for one
  /// iPhone never goes to another.
  public mutating func use(registration: String?) {
    self.registration = registration
    let saved = registration.map(store.saved(for:)) ?? (.notAsked, nil)
    value = saved.choice
    taken = saved.answer
    receipt = saved.answer.map { SharingReceipt(id: $0, saved: true) }
    failed = false
  }

  /// The registration was removed: its choice goes with it.
  public mutating func forget() {
    try? store.forget()
    use(registration: nil)
  }

  /// The user's change on this Mac. Returns whether it was saved.
  @discardableResult
  public mutating func choose(_ choice: PhoneSharing) -> Bool {
    guard let registration, choice.isAnswer, choice != value else { return !failed }
    do {
      try store.save(choice, for: registration, answer: taken)
      value = choice
      failed = false
      return true
    } catch {
      value = store.choice(for: registration)
      failed = true
      return false
    }
  }

  /// An answer from the registered iPhone's authenticated status.
  public mutating func receive(_ answer: SharingAnswer) {
    guard let registration, answer.choice.isAnswer else { return }
    // Taken already, before a restart too: a copy changes nothing, whatever was chosen on the Mac since.
    if answer.id == taken {
      receipt = SharingReceipt(id: answer.id, saved: true)
      return
    }
    // Could not be saved: the iPhone is told so and sends it no more; only a new answer is tried again.
    if receipt == SharingReceipt(id: answer.id, saved: false) { return }
    do {
      try store.save(answer.choice, for: registration, answer: answer.id)
      value = answer.choice
      taken = answer.id
      receipt = SharingReceipt(id: answer.id, saved: true)
      failed = false
    } catch {
      value = store.choice(for: registration)
      receipt = SharingReceipt(id: answer.id, saved: false)
      failed = true
    }
  }
}
