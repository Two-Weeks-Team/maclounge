import Foundation

/// Whether the Mac sends lounge cards and approval requests to the registered iPhone, as that iPhone chose.
public enum PhoneSharing: String, Codable, Equatable, Sendable {
  /// Nothing chosen for this registration yet: the Mac asks the iPhone once and sends nothing else.
  case notAsked
  case receive
  /// Never asked again; the user can change it later from either side.
  case decline
  /// The saved choice can't be read or understood. Nothing is sent and nothing is asked.
  case unreadable

  /// Whether cards and approval requests go to the iPhone.
  public var sends: Bool { self == .receive }
  /// Whether the Mac asks the iPhone to choose.
  public var asks: Bool { self == .notAsked }
  /// Whether the iPhone may send this as the user's choice.
  public var isAnswer: Bool { self == .receive || self == .decline }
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
  }

  /// What was chosen for this registration: `notAsked` when nothing is saved or the file belongs to another
  /// registration, `unreadable` when the file can't be read or names no choice this app knows.
  public func choice(for registration: String) -> PhoneSharing {
    let data: Data?
    do { data = try file.read() } catch { return .unreadable }
    guard let data else { return .notAsked }
    guard let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.choice.isAnswer else {
      return .unreadable
    }
    return saved.registration == registration ? saved.choice : .notAsked
  }

  /// Saves the user's answer for this registration, replacing any other registration's. Throws when it could not be
  /// saved; the earlier file stays as it was, so nothing reads as receive that was not saved.
  public func save(_ choice: PhoneSharing, for registration: String) throws {
    guard choice.isAnswer else { throw CocoaError(.coderInvalidValue) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    try file.write(encoder.encode(Saved(registration: registration, choice: choice)))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.url.path)
  }

  /// The registration was removed: its choice goes with it.
  public func forget() throws {
    try file.remove()
  }
}
