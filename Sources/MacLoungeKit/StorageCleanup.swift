import Darwin
import Foundation

/// What the Mac tells the lounge about cleanup: the one folder the person allowed, and a file in it they ask about.
/// Nothing here moves a file. The lounge reads the file again, asks for approval on a card that cannot be edited, and
/// checks it once more right before anything moves. With no folder allowed (the default) nothing is proposed.
public enum StorageCleanup {
  /// Where a move to the shelf goes, under the allowed folder; never proposed itself.
  public static let shelf = ".maclounge-shelf"
  public static let kinds = ["inspect", "trash", "restore"]

  /// The file's path under the folder, both read without links, or nil when it is not inside it, is the folder itself
  /// or sits on the shelf.
  public static func relative(_ file: URL, in folder: URL) -> String? {
    let base = real(folder)
    let path = real(file)
    guard base != "/", path.hasPrefix(base + "/") else { return nil }
    let rest = String(path.dropFirst(base.count + 1))
    let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
    guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }), parts[0] != shelf,
      !rest.unicodeScalars.contains(where: { $0.value < 0x20 })
    else { return nil }
    return rest
  }

  /// The storage_roots frame: the allowed folder, read without links, or none to close it.
  public static func roots(_ folder: URL?) -> [String: Any] {
    guard let folder else { return ["roots": [String]()] }
    let path = real(folder)
    return ["roots": path == "/" ? [String]() : [path]]
  }

  /// The path with every link read, as the lounge reads it (realpath). Foundation's own resolution drops a leading
  /// /private (/private/tmp becomes /tmp), which would never match the folder the lounge reports back.
  public static func real(_ url: URL) -> String {
    let path = url.standardizedFileURL.path
    guard let resolved = Darwin.realpath(path, nil) else { return url.resolvingSymlinksInPath().standardizedFileURL.path }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  /// The storage_candidate frame for one file: what to do with it, and what may be done to it at all.
  public static func candidate(_ relative: String, want: String, id: UUID = UUID()) -> [String: Any]? {
    guard kinds.contains(want) else { return nil }
    return ["id": "storage-candidate:" + id.uuidString.lowercased(), "path": relative, "want": want, "kinds": kinds]
  }

  /// How the approval card names each part of a storage action.
  public static func label(_ key: String) -> String? {
    switch key {
    case "kind": "Action"
    case "root": "Allowed folder"
    case "path": "File"
    case "identity": "File ID"
    case "sha256": "Content hash"
    default: nil
    }
  }

  /// What a kind does, in the person's words.
  public static func describe(_ kind: String) -> String {
    switch kind {
    case "inspect": "Check size only. No changes will be made."
    case "trash": "Move to the shelf. You can restore it. This does not free space yet."
    case "restore": "Restore to the original location"
    default: kind
    }
  }
}

/// A file on the shelf the lounge can put back, as the ledger holds it: a finished move not yet put back.
public struct ShelvedFile: Codable, Equatable, Hashable, Sendable {
  public let root: String
  public let path: String
  public let receipt: String

  public init(root: String, path: String, receipt: String) {
    self.root = root
    self.path = path
    self.receipt = receipt
  }
}

/// What the Mac knows about cleanup: the folder the person chose, whether the lounge has applied that choice, and
/// what it can put back. The shelf list comes only from the lounge's ledger (storage_state), never from what the Mac
/// asked for, so a refused, cancelled or failed move never shows as something to put back.
public struct CleanupState: Codable, Equatable, Sendable {
  /// The folder the person chose, read without links; nil means closed. Saved as chosen, applied or not.
  public private(set) var wanted: String?
  /// The frame that carries the choice, until the lounge applies it; nil once applied.
  public private(set) var pending: String?
  /// True when the choice could not be handed to the bridge at all; it is sent again on the next connection.
  public private(set) var unsent = false
  /// The folders the lounge last said it applied; nil before it has said anything.
  public private(set) var applied: [String]?
  /// Files the lounge can put back, as it last listed them.
  public private(set) var shelved: [ShelvedFile] = []
  /// The frame the lounge refused or could not apply (it answered with an error naming it); the choice is then sent
  /// again by hand or on the next connection. Only the frame still pending counts: a late error for an earlier one
  /// changes nothing.
  public private(set) var refused: String?

  public init() {}

  /// The person chose a folder, or closed cleanup (nil). Not applied until the lounge says so.
  public mutating func choose(_ folder: URL?) {
    wanted = (StorageCleanup.roots(folder)["roots"] as? [String])?.first
    pending = nil
    unsent = false
    refused = nil
  }

  /// The bridge took the frame (its id) or could not (nil).
  public mutating func sent(_ frame: String?) {
    pending = frame
    unsent = frame == nil
    refused = nil
  }

  /// The lounge answered a frame with an error or a refusal. Only the frame carrying the current choice matters: it
  /// is no longer on its way, so the choice can be sent again. The folder the lounge holds stays as it last said.
  public mutating func refused(frame: String) {
    guard frame == pending else { return }
    pending = nil
    refused = frame
  }

  /// The lounge's own account: the folders it applied, the frame it answered (if any), and what it can put back.
  public mutating func host(applied frame: String?, roots: [String], shelved: [ShelvedFile]) {
    if let frame, frame == pending { pending = nil }
    applied = roots
    self.shelved = shelved
    if confirmed { refused = nil }
  }

  /// The lounge holds exactly what the person chose, and nothing is on its way.
  public var confirmed: Bool {
    pending == nil && !unsent && applied == (wanted.map { [$0] } ?? [])
  }

  /// A new file may be asked about only once the lounge has applied an open folder.
  public var canPropose: Bool { confirmed && wanted != nil }

  /// The choice has to be sent (again): it never left, or the lounge has not applied it.
  public var needsSending: Bool { unsent || (pending == nil && !confirmed) }

  /// What can be put back in the chosen folder, only its own files.
  public var restorable: [ShelvedFile] {
    guard let wanted else { return [] }
    return shelved.filter { $0.root == wanted }
  }

  /// One line for the settings screen.
  public var status: String {
    if unsent { return wanted == nil ? "Could not send the request to disable suggestions. Retrying on reconnect." : "Could not send the approved folder. Retrying on reconnect." }
    if refused != nil, !confirmed {
      return wanted == nil
        ? "Lounge could not disable suggestions. Try again or wait for reconnection."
        : "Lounge could not apply this folder. Try again or wait for reconnection."
    }
    if pending != nil || !confirmed { return wanted == nil ? "Waiting for Lounge to disable cleanup suggestions." : "Waiting for Lounge to apply this folder." }
    return wanted == nil ? "Cleanup suggestions are off." : "Lounge suggests cleanup only in this folder."
  }

  /// The storage_state frame's body, as the lounge sends it.
  public static func shelved(_ body: [String: Any]) -> [ShelvedFile] {
    (body["shelved"] as? [[String: Any]] ?? []).compactMap {
      guard let root = $0["root"] as? String, let path = $0["path"] as? String, let receipt = $0["receipt_id"] as? String
      else { return nil }
      return ShelvedFile(root: root, path: path, receipt: receipt)
    }
  }
}
