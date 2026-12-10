import CryptoKit
import Darwin
import Foundation
import MacLoungeKit

/// How far a move got. A move saves each phase before the step that follows it.
public enum MovePhase: String, Codable, Sendable {
    /// About to copy. Nothing on the destination has the file's name yet.
    case started
    /// The checked copy has the file's name on the destination. The original is still in place.
    case named
    /// The move ended and its reply is saved.
    case finished
}

/// The outcome of one move, with a reason the person can act on when the outcome alone does not say it.
public struct MoveResult: Equatable, Sendable {
    public let outcome: StorageReply.Outcome
    public let detail: String?

    public init(_ outcome: StorageReply.Outcome, _ detail: String? = nil) {
        self.outcome = outcome
        self.detail = detail
    }
}

/// Moves one file to an approved disk. Every step works through descriptors opened once: the original
/// file, its folder, the disk and the "MacLounge Moved" folder cannot be swapped for others by a rename,
/// a link or a different disk at the same path. The copy keeps the file's bytes and its metadata
/// (permissions, flags, extended attributes including a resource fork, access control and modification
/// time), is checked against the original on the destination, and takes the file's name only where no
/// other file has it. Only then is the original removed, and only if it is still the file that was chosen.
public enum FileMove {
    /// File systems that keep everything the move checks and can name a file without replacing another.
    public static let supportedFormats: Set<String> = ["apfs", "hfs"]
    /// Space the destination keeps free beyond the file.
    public static let headroom: UInt64 = 64 * 1024 * 1024
    private static let chunk = 4 * 1024 * 1024
    /// Extended attributes the system sets for itself, which a copy may not carry over.
    private static let systemAttributes: Set<String> = ["com.apple.provenance"]

    /// `record` saves a phase durably and returns false when it cannot. Nothing irreversible happens
    /// before the phase it depends on is saved.
    public static func move(_ source: URL, identity: FileIdentity, into root: URL, volume: StorageVolume?,
                            draft: String, tag: String, freeOnDestination: UInt64? = nil,
                            record: (MovePhase, String?) -> Bool) -> MoveResult {
        let name = source.lastPathComponent
        let diskName = volume?.name ?? root.lastPathComponent
        let folderName = source.deletingLastPathComponent().lastPathComponent
        let both = "The copy is in \(StorageDestination.folderName) on \(diskName), and the original is still in \(folderName)."

        // The original, held open from here on.
        let sourceFolder = open(source.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard sourceFolder >= 0 else { return MoveResult(.sourceChanged) }
        defer { close(sourceFolder) }
        let input = openat(sourceFolder, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard input >= 0 else { return MoveResult(.sourceChanged) }
        defer { close(input) }
        var original = stat()
        guard fstat(input, &original) == 0, FileIdentity(original) == identity else { return MoveResult(.sourceChanged) }
        let locks = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
        guard original.st_flags & locks == 0 else {
            return MoveResult(.failed, "\(name) is locked, so MacLounge leaves it in place. Nothing was moved.")
        }

        // The approved disk, held open from here on.
        let disk = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard disk >= 0 else { return MoveResult(.failed, "\(diskName) is not available. Nothing was moved.") }
        defer { close(disk) }
        var diskInfo = statfs()
        var diskRoot = stat()
        guard fstatfs(disk, &diskInfo) == 0, fstat(disk, &diskRoot) == 0 else {
            return MoveResult(.failed, "\(diskName) is not available. Nothing was moved.")
        }
        if let volume, !isSameVolume(diskRoot, root: root, as: volume) {
            return MoveResult(.failed, "\(diskName) is not the disk you approved. Nothing was moved.")
        }
        let format = formatName(diskInfo)
        guard supportedFormats.contains(format) else {
            return MoveResult(.unsupportedDisk, unsupportedReason(disk: diskName, format: format))
        }
        let available = freeOnDestination ?? UInt64(diskInfo.f_bavail) &* UInt64(diskInfo.f_bsize)
        guard available >= identity.size &+ headroom else { return MoveResult(.noRoom) }

        // The "MacLounge Moved" folder: a real folder on this disk, never a link to somewhere else.
        let refused = "\(StorageDestination.folderName) on \(diskName) is not a plain folder on that disk. Nothing was moved."
        if mkdirat(disk, StorageDestination.folderName, 0o755) != 0, errno != EEXIST { return MoveResult(.failed, refused) }
        let folder = openat(disk, StorageDestination.folderName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return MoveResult(.failed, refused) }
        defer { close(folder) }
        var folderInfo = stat()
        guard fstat(folder, &folderInfo) == 0, folderInfo.st_dev == diskRoot.st_dev else {
            return MoveResult(.failed, refused)
        }
        var existing = stat()
        if fstatat(folder, name, &existing, AT_SYMLINK_NOFOLLOW) == 0 { return MoveResult(.conflict) }
        guard record(.started, nil) else {
            return MoveResult(.failed, "MacLounge could not record the move on your Mac. Nothing was moved.")
        }

        // The copy, under a hidden name only this move uses.
        let output = openat(folder, draft, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { return MoveResult(.failed, "MacLounge could not write to \(diskName). Nothing was moved.") }
        defer { close(output) }
        var draftInfo = stat()
        _ = fstat(output, &draftInfo)
        func discard() { removeEntry(draft, in: folder, ifInode: draftInfo.st_ino) }

        guard let digest = copyBytes(from: input, to: output, size: identity.size) else {
            discard()
            var now = stat()
            if fstat(input, &now) != 0 || FileIdentity(now) != identity { return MoveResult(.sourceChanged) }
            return MoveResult(.failed, "MacLounge could not copy \(name) to \(diskName). The original is unchanged.")
        }
        let metadata = copyfile_flags_t(COPYFILE_SECURITY | COPYFILE_XATTR | COPYFILE_STAT)
        guard fcopyfile(input, output, nil, metadata) == 0 else {
            discard()
            return MoveResult(.unsupportedDisk, "\(diskName) did not accept the file's permissions and attributes. Nothing was moved.")
        }
        guard fcntl(output, F_FULLFSYNC) == 0 else {
            discard()
            return MoveResult(.unsupportedDisk, "\(diskName) could not confirm the copy is saved. Nothing was moved.")
        }
        guard self.digest(of: output) == digest else {
            discard()
            return MoveResult(.failed, "The copy on \(diskName) did not match \(name). The original is unchanged.")
        }
        if let lost = missingMetadata(from: input, in: output) {
            discard()
            return MoveResult(.unsupportedDisk, "\(diskName) did not keep the file's \(lost). Nothing was moved.")
        }

        // The original must still be the chosen file, unchanged, under its name.
        var now = stat()
        guard fstat(input, &now) == 0, FileIdentity(now) == identity,
              fstatat(sourceFolder, name, &now, AT_SYMLINK_NOFOLLOW) == 0,
              now.st_ino == original.st_ino, now.st_dev == original.st_dev else {
            discard()
            return MoveResult(.sourceChanged)
        }

        // The copy takes the file's name only if nothing else has it.
        if renameatx_np(folder, draft, folder, name, UInt32(RENAME_EXCL)) != 0 {
            let error = errno
            discard()
            if error == EEXIST { return MoveResult(.conflict) }
            if error == ENOTSUP || error == EINVAL {
                return MoveResult(.unsupportedDisk, "\(diskName) cannot name the copy without risking another file. Nothing was moved.")
            }
            return MoveResult(.failed, "MacLounge could not name the copy on \(diskName). The original is unchanged.")
        }
        var named = stat()
        guard fcntl(folder, F_FULLFSYNC) == 0, fstatat(folder, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_ino == draftInfo.st_ino else {
            return MoveResult(.needsAttention, both)
        }
        guard record(.named, hex(digest)) else { return MoveResult(.needsAttention, both) }
        return removeOriginal(name, in: sourceFolder, original: original, identity: identity, tag: tag, both: both)
    }

    /// Removes the original only if the name still leads to the same, unchanged file. The name is first
    /// moved aside in one step, so a file put in its place meanwhile is never the one removed.
    private static func removeOriginal(_ name: String, in folder: Int32, original: stat, identity: FileIdentity,
                                       tag: String, both: String) -> MoveResult {
        let aside = removingName(name, tag: tag)
        guard renameatx_np(folder, name, folder, aside, UInt32(RENAME_EXCL)) == 0 else {
            return MoveResult(.needsAttention, both)
        }
        var held = stat()
        if fstatat(folder, aside, &held, AT_SYMLINK_NOFOLLOW) == 0, held.st_ino == original.st_ino,
           held.st_dev == original.st_dev, FileIdentity(held) == identity, unlinkat(folder, aside, 0) == 0 {
            _ = fcntl(folder, F_FULLFSYNC)
            return MoveResult(.moved)
        }
        // Something else is under the name now, or removing failed: everything goes back as it was.
        _ = renameatx_np(folder, aside, folder, name, UInt32(RENAME_EXCL))
        return MoveResult(.needsAttention, both)
    }

    static func removingName(_ name: String, tag: String) -> String { ".\(name).\(tag).maclounge-removing" }

    // MARK: Restart

    /// Works out what happened to a move an earlier run of the app did not finish, from the files themselves.
    /// It never copies or removes the chosen file; it only puts a set-aside original back and removes its
    /// own hidden partial copy.
    public static func reconcile(_ entry: MoveJournal.Entry) -> MoveResult {
        let source = URL(fileURLWithPath: entry.source)
        let name = source.lastPathComponent
        let folderPath = source.deletingLastPathComponent().path
        let folderName = source.deletingLastPathComponent().lastPathComponent
        let both = "The copy is in \(StorageDestination.folderName) on \(entry.volumeName), and the original is still in \(folderName)."
        // An original set aside just before removal goes back under its name.
        let aside = URL(fileURLWithPath: folderPath).appendingPathComponent(removingName(name, tag: entry.tag))
        if let held = FileIdentity(aside), held == entry.identity, FileIdentity(source) == nil {
            _ = renamex_np(aside.path, source.path, UInt32(RENAME_EXCL))
        }
        let originalStays = FileIdentity(source) == entry.identity
        guard let root = mountedRoot(for: entry) else {
            if originalStays {
                return MoveResult(.interrupted, "\(entry.volumeName) is not connected. Its \(StorageDestination.folderName) folder may hold a hidden partial copy.")
            }
            return MoveResult(.needsAttention, "Connect \(entry.volumeName) and check \(StorageDestination.folderName) and \(folderName).")
        }
        let movedFolder = root.appendingPathComponent(StorageDestination.folderName, isDirectory: true)
        let target = movedFolder.appendingPathComponent(name)
        let draft = movedFolder.appendingPathComponent(entry.draft)
        if let partial = FileIdentity(draft), partial.size <= entry.identity.size {
            _ = unlink(draft.path)
        }
        // The copy counts only if its bytes are the original's: by the digest saved once it was named,
        // or, before that, by the original itself.
        var copyMatches = false
        if let copy = FileIdentity(target), copy.size == entry.identity.size {
            let found = fileDigest(target).map(hex)
            if let expected = entry.digest {
                copyMatches = found == expected
            } else if originalStays {
                copyMatches = found != nil && found == fileDigest(source).map(hex)
            }
        }
        if copyMatches { return originalStays ? MoveResult(.needsAttention, both) : MoveResult(.moved) }
        if originalStays {
            return MoveResult(.interrupted, "MacLounge stopped before the copy was finished. Nothing was moved.")
        }
        return MoveResult(.needsAttention, "Check \(StorageDestination.folderName) on \(entry.volumeName) and \(folderName).")
    }

    private static func mountedRoot(for entry: MoveJournal.Entry) -> URL? {
        let root = URL(fileURLWithPath: entry.volumePath, isDirectory: true)
        guard let uuid = entry.volumeUUID else { return FileManager.default.fileExists(atPath: root.path) ? root : nil }
        return volumeUUID(of: root) == uuid ? root : nil
    }

    // MARK: Volumes

    /// The disk's file system type, such as "apfs" or "exfat".
    static func formatName(_ info: statfs) -> String {
        var copy = info
        return withUnsafeBytes(of: &copy.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static func mountPath(_ info: statfs) -> String {
        var copy = info
        return withUnsafeBytes(of: &copy.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static func volumeID(_ info: statfs) -> String { "\(info.f_fsid.val.0)-\(info.f_fsid.val.1)" }

    public static func volumeUUID(of url: URL) -> String? {
        try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    /// The folder at `root` is on the disk that was listed: the same device and the same volume UUID.
    static func isSameVolume(_ info: stat, root: URL, as volume: StorageVolume) -> Bool {
        if let device = volume.device, info.st_dev != device { return false }
        if let expected = volume.uuid, volumeUUID(of: root) != expected { return false }
        return true
    }

    public static func displayFormat(_ format: String) -> String {
        switch format {
        case "apfs": "APFS"
        case "hfs": "Mac OS Extended"
        case "exfat": "ExFAT"
        case "msdos": "MS-DOS (FAT)"
        case "ntfs": "NTFS"
        default: format.uppercased()
        }
    }

    public static func unsupportedReason(disk: String, format: String) -> String {
        "\(disk) uses \(displayFormat(format)), which cannot keep a file's permissions and attributes. Use an APFS or Mac OS Extended disk."
    }

    // MARK: Bytes and metadata

    private static func copyBytes(from input: Int32, to output: Int32, size: UInt64) -> SHA256.Digest? {
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: chunk)
        var copied: UInt64 = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { pread(input, $0.baseAddress, chunk, off_t(copied)) }
            if count < 0 { return nil }
            if count == 0 { break }
            var written = 0
            while written < count {
                let step = buffer.withUnsafeBytes { write(output, $0.baseAddress! + written, count - written) }
                if step <= 0 { return nil }
                written += step
            }
            buffer.withUnsafeBytes { hash.update(data: UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
            copied += UInt64(count)
        }
        return copied == size ? hash.finalize() : nil
    }

    private static func digest(of descriptor: Int32) -> SHA256.Digest? {
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: chunk)
        var offset: off_t = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, chunk, offset) }
            if count < 0 { return nil }
            if count == 0 { return hash.finalize() }
            buffer.withUnsafeBytes { hash.update(data: UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
            offset += off_t(count)
        }
    }

    static func fileDigest(_ url: URL) -> SHA256.Digest? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        return digest(of: descriptor)
    }

    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    /// What the copy lost compared with the original, in plain words, or nil when it kept everything.
    static func missingMetadata(from input: Int32, in output: Int32) -> String? {
        var a = stat()
        var b = stat()
        guard fstat(input, &a) == 0, fstat(output, &b) == 0 else { return "details" }
        if a.st_mode & 0o7777 != b.st_mode & 0o7777 { return "permissions" }
        let visible = UInt32(UF_HIDDEN | UF_NODUMP | UF_OPAQUE)
        if a.st_flags & visible != b.st_flags & visible { return "Finder flags" }
        if a.st_mtimespec.tv_sec != b.st_mtimespec.tv_sec { return "modification date" }
        let source = attributes(input)
        let copy = attributes(output)
        guard let source, let copy else { return "extended attributes" }
        for (key, value) in source where !systemAttributes.contains(key) && copy[key] != value {
            return key == "com.apple.ResourceFork" ? "resource fork" : "extended attributes"
        }
        if accessControl(input) != accessControl(output) { return "access control" }
        return nil
    }

    private static func attributes(_ descriptor: Int32) -> [String: Data]? {
        let size = flistxattr(descriptor, nil, 0, 0)
        guard size >= 0 else { return nil }
        guard size > 0 else { return [:] }
        var names = [CChar](repeating: 0, count: size)
        guard flistxattr(descriptor, &names, size, 0) == size else { return nil }
        var result: [String: Data] = [:]
        for raw in names.split(separator: 0) {
            let key = String(decoding: raw.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let length = fgetxattr(descriptor, key, nil, 0, 0, 0)
            guard length >= 0 else { return nil }
            var value = [UInt8](repeating: 0, count: length)
            guard fgetxattr(descriptor, key, &value, length, 0, 0) == length else { return nil }
            result[key] = Data(value)
        }
        return result
    }

    private static func accessControl(_ descriptor: Int32) -> String? {
        guard let list = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return nil }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        var length = 0
        guard let text = acl_to_text(list, &length) else { return nil }
        defer { acl_free(UnsafeMutableRawPointer(text)) }
        return String(cString: text)
    }

    /// Removes a name in `folder` only while it still leads to the expected file.
    private static func removeEntry(_ name: String, in folder: Int32, ifInode inode: ino_t) {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_ino == inode else { return }
        _ = unlinkat(folder, name, 0)
    }
}
