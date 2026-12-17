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
    let base = folder.resolvingSymlinksInPath().standardizedFileURL.path
    let path = file.resolvingSymlinksInPath().standardizedFileURL.path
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
    let path = folder.resolvingSymlinksInPath().standardizedFileURL.path
    return ["roots": path == "/" ? [String]() : [path]]
  }

  /// The storage_candidate frame for one file: what to do with it, and what may be done to it at all.
  public static func candidate(_ relative: String, want: String, id: UUID = UUID()) -> [String: Any]? {
    guard kinds.contains(want) else { return nil }
    return ["id": "storage-candidate:" + id.uuidString.lowercased(), "path": relative, "want": want, "kinds": kinds]
  }

  /// How the approval card names each part of a storage action.
  public static func label(_ key: String) -> String? {
    switch key {
    case "kind": "할 일"
    case "root": "허용한 폴더"
    case "path": "파일"
    case "identity": "파일 식별값"
    case "sha256": "내용 해시"
    default: nil
    }
  }

  /// What a kind does, in the person's words.
  public static func describe(_ kind: String) -> String {
    switch kind {
    case "inspect": "크기만 확인 (아무것도 바꾸지 않음)"
    case "trash": "선반으로 옮기기 (되돌릴 수 있음, 공간은 아직 비지 않음)"
    case "restore": "원래 자리로 되돌리기"
    default: kind
    }
  }
}
