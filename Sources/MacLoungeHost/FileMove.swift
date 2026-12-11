import CryptoKit
import Darwin
import Foundation
import MacLoungeKit

/// How far a move got. A move saves each phase before the step that follows it.
public enum MovePhase: String, Codable, Sendable {
    /// About to copy. Nothing on the destination has the file's name yet.
    case started
    /// The hidden copy exists. The record keeps its identity, so a later check removes only that file.
    /// It is never saved as a phase of its own: the move stays `started`.
    case drafted
    /// The checked copy has the file's name on the destination. The original is still in place.
    case named
    /// The move ended and its reply is saved.
    case finished
}

/// The outcome of one move, with a reason the person can act on when the outcome alone does not say it.
public struct MoveResult: Equatable, Sendable {
    public let outcome: StorageReply.Outcome
    public let detail: String?
    /// False when a later check could still find a different answer, for example once a disk is connected
    /// again. Such a result is not saved as the move's final reply.
    public let settled: Bool

    public init(_ outcome: StorageReply.Outcome, _ detail: String? = nil, settled: Bool = true) {
        self.outcome = outcome
        self.detail = detail
        self.settled = settled
    }
}

/// The device and inode of a folder, so a later check can tell the same folder from another at the same path.
public struct FolderIdentity: Codable, Equatable, Sendable {
    public let device: Int32
    public let inode: UInt64

    public init(device: Int32, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    init(_ info: stat) {
        self.init(device: info.st_dev, inode: info.st_ino)
    }
}

/// One file, told apart from any other file later put under the same name: its device, inode and
/// creation time.
public struct FileMark: Codable, Equatable, Sendable {
    public let device: Int32
    public let inode: UInt64
    public let bornSeconds: Int
    public let bornNanoseconds: Int

    public init(device: Int32, inode: UInt64, bornSeconds: Int, bornNanoseconds: Int) {
        self.device = device
        self.inode = inode
        self.bornSeconds = bornSeconds
        self.bornNanoseconds = bornNanoseconds
    }

    init(_ info: stat) {
        self.init(device: info.st_dev, inode: info.st_ino, bornSeconds: info.st_birthtimespec.tv_sec,
                  bornNanoseconds: info.st_birthtimespec.tv_nsec)
    }
}

/// What a move hands to its record at each phase.
public struct MoveProgress: Equatable, Sendable {
    /// The copy's SHA-256, once the copy has the file's name.
    public let digest: String?
    /// The "MacLounge Moved" folder the move writes into.
    public let folder: FolderIdentity?
    /// The hidden copy this move created, once it exists.
    public var draft: FileMark? = nil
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
                            record: (MovePhase, MoveProgress) -> Bool) -> MoveResult {
        move(source, identity: identity, into: root, volume: volume, draft: draft, tag: tag,
             freeOnDestination: freeOnDestination, afterSettingAside: nil, record: record)
    }

    /// `afterSettingAside` runs between setting the original aside and checking it, `afterCheckingOriginal`
    /// after the set-aside original's attributes were read, and `afterRemovingOriginal` right after its name
    /// was removed, for tests that change files at those moments.
    static func move(_ source: URL, identity: FileIdentity, into root: URL, volume: StorageVolume?,
                     draft: String, tag: String, freeOnDestination: UInt64? = nil,
                     afterSettingAside: (() -> Void)?,
                     afterCheckingOriginal: (() -> Void)? = nil,
                     afterRemovingOriginal: (() -> Void)? = nil,
                     record: (MovePhase, MoveProgress) -> Bool) -> MoveResult {
        let name = source.lastPathComponent
        let diskName = volume?.name ?? root.lastPathComponent
        let folderName = source.deletingLastPathComponent().lastPathComponent
        let moved = StorageDestination.folderName
        let both = "The copy is in \(moved) on \(diskName), and the original is still in \(folderName)."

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
        let refused = "\(moved) on \(diskName) is not a plain folder on that disk. Nothing was moved."
        if mkdirat(disk, moved, 0o755) == 0 {
            // A new folder counts only once the disk has saved it.
            guard fcntl(disk, F_FULLFSYNC) == 0 else {
                return MoveResult(.failed, "\(diskName) could not confirm the \(moved) folder is saved. Nothing was moved.")
            }
        } else if errno != EEXIST {
            return MoveResult(.failed, refused)
        }
        let folder = openat(disk, StorageDestination.folderName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return MoveResult(.failed, refused) }
        defer { close(folder) }
        var folderInfo = stat()
        guard fstat(folder, &folderInfo) == 0, folderInfo.st_dev == diskRoot.st_dev else {
            return MoveResult(.failed, refused)
        }
        var existing = stat()
        if fstatat(folder, name, &existing, AT_SYMLINK_NOFOLLOW) == 0 { return MoveResult(.conflict) }
        guard record(.started, MoveProgress(digest: nil, folder: FolderIdentity(folderInfo))) else {
            return MoveResult(.failed, "MacLounge could not record the move on your Mac. Nothing was moved.")
        }

        // The copy, under a hidden name only this move uses.
        let output = openat(folder, draft, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { return MoveResult(.failed, "MacLounge could not write to \(diskName). Nothing was moved.") }
        defer { close(output) }
        var draftInfo = stat()
        _ = fstat(output, &draftInfo)
        func discard() { removeEntry(draft, in: folder, ifInode: draftInfo.st_ino) }
        // The record learns which file the hidden copy is, so a later check never removes another file
        // that happens to have its name.
        guard fstat(output, &draftInfo) == 0,
              record(.drafted, MoveProgress(digest: nil, folder: FolderIdentity(folderInfo), draft: FileMark(draftInfo))) else {
            discard()
            return MoveResult(.failed, "MacLounge could not record the move on your Mac. Nothing was moved.")
        }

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

        // The original must still be the chosen file, unchanged, under its name. Any change to its bytes or
        // its metadata, such as an extended attribute, moves its change time.
        var now = stat()
        guard fstat(input, &now) == 0, FileIdentity(now) == identity, sameTime(now.st_ctimespec, original.st_ctimespec),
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
        var published = stat()
        guard fcntl(folder, F_FULLFSYNC) == 0, fstatat(folder, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_ino == draftInfo.st_ino, fstat(output, &published) == 0 else {
            return MoveResult(.needsAttention, both)
        }
        guard record(.named, MoveProgress(digest: hex(digest), folder: FolderIdentity(folderInfo))) else {
            return MoveResult(.needsAttention, both)
        }

        // Saving the record takes a moment, and Finder or a sync app may act meanwhile. Right before the
        // original goes, the disk, the folder, the named copy and the original are each checked again.
        let destinationChanged = "\(moved) on \(diskName) is no longer the folder MacLounge checked, so the original stays in \(folderName)."
        let again = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard again >= 0 else { return MoveResult(.needsAttention, destinationChanged) }
        defer { close(again) }
        var rootNow = stat()
        var folderNow = stat()
        guard fstat(again, &rootNow) == 0, rootNow.st_dev == diskRoot.st_dev, rootNow.st_ino == diskRoot.st_ino,
              volume.map({ isSameVolume(rootNow, root: root, as: $0) }) ?? true,
              fstatat(again, moved, &folderNow, AT_SYMLINK_NOFOLLOW) == 0,
              FolderIdentity(folderNow) == FolderIdentity(folderInfo) else {
            return MoveResult(.needsAttention, destinationChanged)
        }
        // The checked copy is still under its name in the checked folder, unchanged. Only metadata is read,
        // so this check can run again right before the original goes.
        let copyStays = { () -> Bool in
            var folderAgain = stat()
            var namedAgain = stat()
            var copyNow = stat()
            return fstatat(again, moved, &folderAgain, AT_SYMLINK_NOFOLLOW) == 0
                && FolderIdentity(folderAgain) == FolderIdentity(folderInfo)
                && fstatat(folder, name, &namedAgain, AT_SYMLINK_NOFOLLOW) == 0
                && namedAgain.st_ino == draftInfo.st_ino && namedAgain.st_dev == draftInfo.st_dev
                && fstat(output, &copyNow) == 0 && copyNow.st_nlink == 1
                && sameTime(copyNow.st_ctimespec, published.st_ctimespec)
        }
        let copyChanged = "The copy in \(moved) on \(diskName) changed before the original was removed, so the original stays in \(folderName). Check both."
        guard copyStays() else { return MoveResult(.needsAttention, copyChanged) }
        let originalChanged = "\(name) changed while it was being moved, so it stays in \(folderName). The copy in \(moved) on \(diskName) is from before the change."
        guard fstat(input, &now) == 0, FileIdentity(now) == identity, sameTime(now.st_ctimespec, original.st_ctimespec),
              fstatat(sourceFolder, name, &now, AT_SYMLINK_NOFOLLOW) == 0,
              now.st_ino == original.st_ino, now.st_dev == original.st_dev else {
            return MoveResult(.needsAttention, originalChanged)
        }
        // Where a save that lands as the original is removed can go when the original's disk cannot keep it:
        // beside the copy, while that folder is still the checked one on the approved disk.
        let beside = LateSavePlace(folder: folder, label: "\(moved) on \(diskName)") {
            var folderAgain = stat()
            var openFolder = stat()
            return fstatat(again, moved, &folderAgain, AT_SYMLINK_NOFOLLOW) == 0
                && FolderIdentity(folderAgain) == FolderIdentity(folderInfo)
                && fstat(folder, &openFolder) == 0 && openFolder.st_dev == diskRoot.st_dev
                && FolderIdentity(openFolder) == FolderIdentity(folderInfo)
        }
        return removeOriginal(name, in: sourceFolder, folderName: folderName, original: original, identity: identity,
                              copy: output, tag: tag, both: both, changed: originalChanged, beside: beside,
                              copyStays: copyStays, copyChanged: copyChanged,
                              removedUnconfirmed: "The copy is in \(moved) on \(diskName). MacLounge removed the original from \(folderName) but could not confirm that change was saved.",
                              copyLostAfterRemoval: "MacLounge removed \(name) from \(folderName) after checking the copy, but the copy in \(moved) on \(diskName) changed at the same moment. Check \(moved) on \(diskName).",
                              afterSettingAside: afterSettingAside, afterCheckingOriginal: afterCheckingOriginal,
                              afterRemovingOriginal: afterRemovingOriginal)
    }

    static func sameTime(_ a: timespec, _ b: timespec) -> Bool { a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec }

    /// Removes the original only if the name still leads to the same, unchanged file, and only while the
    /// checked copy is still in place. The name is first moved aside in one step under a name only this move
    /// uses, so a file put in its place meanwhile is never the one removed. The file under that name is then
    /// checked against the original and the copy, which reads its attributes, and stays open. An app that has
    /// the original open can still save into it during those reads, so right before the removal, after the
    /// copy's own metadata check, the open file and the name are compared again with what was checked: same
    /// file, same size, same modification and change times. Nothing slow runs between that and the removal. A
    /// save that still lands in that last instant is found on the open file afterwards and written back.
    private static func removeOriginal(_ name: String, in folder: Int32, folderName: String, original: stat,
                                       identity: FileIdentity, copy: Int32, tag: String, both: String,
                                       changed: String, beside: LateSavePlace, copyStays: () -> Bool, copyChanged: String,
                                       removedUnconfirmed: String, copyLostAfterRemoval: String,
                                       afterSettingAside: (() -> Void)?, afterCheckingOriginal: (() -> Void)?,
                                       afterRemovingOriginal: (() -> Void)?) -> MoveResult {
        let aside = removingName(name, tag: tag)
        guard renameatx_np(folder, name, folder, aside, UInt32(RENAME_EXCL)) == 0 else {
            return MoveResult(.needsAttention, both)
        }
        afterSettingAside?()
        var held = stat()
        let descriptor = openat(folder, aside, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        defer { if descriptor >= 0 { close(descriptor) } }
        var same = false
        if descriptor >= 0 {
            // Setting the file aside moves its change time, so its contents are compared with the original by
            // size and modification time, and its metadata with the checked copy.
            same = fstat(descriptor, &held) == 0 && held.st_ino == original.st_ino && held.st_dev == original.st_dev
                && FileIdentity(held) == identity && held.st_size == original.st_size
                && sameTime(held.st_mtimespec, original.st_mtimespec)
                && missingMetadata(from: descriptor, in: copy) == nil
            afterCheckingOriginal?()
        }
        let copyStill = same && copyStays()
        // Metadata reads only: the open original and the name it is under are still exactly what was checked.
        var now = stat()
        var named = stat()
        let unchanged = copyStill && fstat(descriptor, &now) == 0 && now.st_ino == held.st_ino && now.st_dev == held.st_dev
            && now.st_size == held.st_size && sameTime(now.st_mtimespec, held.st_mtimespec)
            && sameTime(now.st_ctimespec, held.st_ctimespec)
            && fstatat(folder, aside, &named, AT_SYMLINK_NOFOLLOW) == 0
            && named.st_ino == held.st_ino && named.st_dev == held.st_dev
        if unchanged, unlinkat(folder, aside, 0) == 0 {
            afterRemovingOriginal?()
            // Removing the name moves the change time, so a save in that instant shows in size or modification time.
            var after = stat()
            if fstat(descriptor, &after) != 0 || after.st_size != held.st_size
                || !sameTime(after.st_mtimespec, held.st_mtimespec) {
                return keepLateSave(descriptor, name: name, tag: tag, in: folder, folderName: folderName, beside: beside)
            }
            guard fcntl(folder, F_FULLFSYNC) == 0 else { return MoveResult(.needsAttention, removedUnconfirmed) }
            // Reported as moved only if the copy is still the checked one after the removal.
            guard copyStays() else { return MoveResult(.needsAttention, copyLostAfterRemoval) }
            return MoveResult(.moved)
        }
        // The copy changed, the original was saved again, something else is under the aside name, or removing
        // failed: the original goes back under its name.
        if renameatx_np(folder, aside, folder, name, UInt32(RENAME_EXCL)) == 0 {
            _ = fcntl(folder, F_FULLFSYNC)
            if !same || copyStill && !unchanged { return MoveResult(.needsAttention, changed) }
            return MoveResult(.needsAttention, copyStill ? both : copyChanged)
        }
        // Another file took the name meanwhile. Both stay, and the person learns where the original is.
        return MoveResult(.needsAttention, keptAside(name, aside: aside, folder: folderName), settled: false)
    }

    /// The approved disk's "MacLounge Moved" folder, open, with a check that it is still the folder the move
    /// checked on that disk.
    struct LateSavePlace {
        let folder: Int32
        let label: String
        let stays: () -> Bool
    }

    /// What became of writing the open original to a new file.
    private enum Written { case kept(durable: Bool), partial, taken, none }

    /// The original was saved again in the instant its name was removed, and its open file holds that save.
    /// On the original's disk it is cloned, which shares the file's blocks and so needs no new space, or copied
    /// on disks without clones, under a name only this move uses; then it takes back the original's name if
    /// that is free. If the original's disk cannot keep it, it is copied beside the copy on the approved disk
    /// under a name of its own. Files are only ever created, never over another file, and nothing is removed:
    /// a file that took either name stays, and so does a partial copy.
    private static func keepLateSave(_ descriptor: Int32, name: String, tag: String, in folder: Int32,
                                     folderName: String, beside: LateSavePlace) -> MoveResult {
        let lead = "\(name) was saved again at the moment MacLounge removed it."
        let before = "The copy in \(beside.label) is from before that save."
        let unconfirmed = " MacLounge could not confirm the disk saved it."
        let saved = savedName(name, tag: tag)
        var written = Written.none
        if fclonefileat(descriptor, folder, saved, 0) == 0 {
            let clone = openat(folder, saved, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            var cloned = stat()
            var held = stat()
            let whole = clone >= 0 && fstat(clone, &cloned) == 0 && fstat(descriptor, &held) == 0
                && cloned.st_size == held.st_size
            written = whole ? .kept(durable: fcntl(clone, F_FULLFSYNC) == 0) : .partial
            if clone >= 0 { close(clone) }
        } else if errno != EEXIST {
            // Disks without clones: a full copy, which needs the space.
            written = copyOpenFile(descriptor, to: saved, in: folder)
        }
        if case let .kept(durable) = written {
            let note = durable ? "" : unconfirmed
            if renameatx_np(folder, saved, folder, name, UInt32(RENAME_EXCL)) == 0 {
                _ = fcntl(folder, F_FULLFSYNC)
                return MoveResult(.needsAttention, "\(lead) The saved version is back in \(folderName).\(note) \(before)")
            }
            _ = fcntl(folder, F_FULLFSYNC)
            return MoveResult(.needsAttention, "\(lead) Another file now has the name \(name), so the saved version is kept as \(saved) in \(folderName). It is a hidden file: press Command-Shift-Period in Finder to see it.\(note) \(before)")
        }
        let partialHere = if case .partial = written {
            " A partial copy of it is kept as \(saved) in \(folderName)."
        } else { "" }
        var other = laterName(name)
        if beside.stays() {
            // Another file already has the name: it stays, and the save takes the next free name in that folder.
            var placed = copyOpenFile(descriptor, to: other, in: beside.folder)
            var attempt = 2
            while case .taken = placed, attempt <= 99, beside.stays() {
                other = laterName(name, attempt)
                placed = copyOpenFile(descriptor, to: other, in: beside.folder)
                attempt += 1
            }
            switch placed {
            case let .kept(durable):
                _ = fcntl(beside.folder, F_FULLFSYNC)
                return MoveResult(.needsAttention, "\(lead) \(folderName) could not keep that version, so it is saved as \(other) in \(beside.label).\(durable ? "" : unconfirmed) The copy named \(name) there is from before that save.\(partialHere)")
            case .partial:
                return MoveResult(.needsAttention, "\(lead) Neither disk could keep that version whole, so the changes from that save are lost. A partial copy is kept as \(other) in \(beside.label).\(partialHere) \(before)")
            case .taken, .none:
                break
            }
        }
        return MoveResult(.needsAttention, "\(lead) Neither disk could keep that version, so the changes from that save are lost.\(partialHere) \(before)")
    }

    /// Writes the open original to a new file in `folder`, created only if nothing has that name. A failed copy
    /// stays where it is: it is partial, and it is this move's own file.
    private static func copyOpenFile(_ descriptor: Int32, to target: String, in folder: Int32) -> Written {
        let output = openat(folder, target, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { return errno == EEXIST ? .taken : .none }
        defer { close(output) }
        guard lseek(descriptor, 0, SEEK_SET) == 0,
              fcopyfile(descriptor, output, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else { return .partial }
        return .kept(durable: fcntl(output, F_FULLFSYNC) == 0)
    }

    static func savedName(_ name: String, tag: String) -> String { ".\(name).\(tag).maclounge-saved" }

    /// The name a late save gets beside the copy, such as "Report (saved during move).pages", or
    /// "Report (saved during move 2).pages" when that name is taken.
    static func laterName(_ name: String, _ attempt: Int = 1) -> String {
        let file = name as NSString
        let ext = file.pathExtension
        let stem = file.deletingPathExtension
        let label = attempt > 1 ? "saved during move \(attempt)" : "saved during move"
        return ext.isEmpty ? "\(stem) (\(label))" : "\(stem) (\(label)).\(ext)"
    }

    static func keptAside(_ name: String, aside: String, folder: String) -> String {
        "Another file now has the name \(name), so the original is kept as \(aside) in \(folder). It is a hidden file: press Command-Shift-Period in Finder to see it. Nothing was removed."
    }

    static func removingName(_ name: String, tag: String) -> String { ".\(name).\(tag).maclounge-removing" }

    // MARK: Restart

    /// Works out what happened to a move an earlier run of the app did not finish, from the files themselves.
    /// It never copies the chosen file. The only changes it makes are putting a set-aside original back
    /// under its free name and removing this move's own hidden partial copy: only the file the record names
    /// by its identity, only from the folder the move recorded, on the disk it recorded, and only while the
    /// original is still in place. Anything it cannot check stays as it is, and the result is not settled.
    public static func reconcile(_ entry: MoveJournal.Entry) -> MoveResult {
        let source = URL(fileURLWithPath: entry.source)
        let name = source.lastPathComponent
        let sourceFolderURL = source.deletingLastPathComponent()
        let folderName = sourceFolderURL.lastPathComponent
        let disk = entry.volumeName
        let moved = StorageDestination.folderName
        let both = "The copy is in \(moved) on \(disk), and the original is still in \(folderName)."

        // The original is the chosen file itself, by device and inode, even if it was edited since.
        func isOriginal(_ info: stat) -> Bool {
            (info.st_mode & S_IFMT) == S_IFREG && info.st_ino == entry.identity.inode && info.st_dev == entry.identity.device
        }
        var originalStays = false
        var edited = false
        let sourceFolder = open(sourceFolderURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if sourceFolder >= 0 {
            defer { close(sourceFolder) }
            var current = stat()
            if fstatat(sourceFolder, name, &current, AT_SYMLINK_NOFOLLOW) == 0, isOriginal(current) {
                originalStays = true
                edited = FileIdentity(current) != entry.identity
            } else {
                // An original set aside just before removal goes back under its name, with any edits made
                // since, if nothing else has the name. Otherwise both stay and the person learns where it is.
                let aside = removingName(name, tag: entry.tag)
                var held = stat()
                if fstatat(sourceFolder, aside, &held, AT_SYMLINK_NOFOLLOW) == 0, isOriginal(held) {
                    var taken = stat()
                    guard fstatat(sourceFolder, name, &taken, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT,
                          renameatx_np(sourceFolder, aside, sourceFolder, name, UInt32(RENAME_EXCL)) == 0 else {
                        return MoveResult(.needsAttention, keptAside(name, aside: aside, folder: folderName), settled: false)
                    }
                    _ = fcntl(sourceFolder, F_FULLFSYNC)
                    originalStays = true
                    edited = FileIdentity(held) != entry.identity
                }
            }
        }
        let stays = originalStays ? " \(name) is still in \(folderName)." : ""

        guard let rootURL = mountedRoot(for: entry) else {
            if originalStays {
                return MoveResult(.unknown, "\(name) is still in \(folderName). Connect \(disk) so MacLounge can check its \(moved) folder.", settled: false)
            }
            return MoveResult(.unknown, "Connect \(disk) so MacLounge can check where \(name) is.", settled: false)
        }
        // The folder must be the one the move recorded, reached without following a link.
        let unchecked = MoveResult(.unknown, "MacLounge could not confirm that \(moved) on \(disk) is the folder it used, so it changed nothing there.\(stays)", settled: false)
        guard let expected = entry.movedFolder else { return unchecked }
        let root = open(rootURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { return unchecked }
        defer { close(root) }
        var rootInfo = stat()
        guard fstat(root, &rootInfo) == 0 else { return unchecked }
        let folder = openat(root, moved, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else {
            var missing = stat()
            if originalStays, fstatat(root, moved, &missing, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT {
                return MoveResult(.interrupted, "MacLounge stopped before the copy was finished. Nothing was moved.")
            }
            return unchecked
        }
        defer { close(folder) }
        var folderInfo = stat()
        guard fstat(folder, &folderInfo) == 0, folderInfo.st_dev == rootInfo.st_dev,
              FolderIdentity(folderInfo) == expected else { return unchecked }

        // The hidden copy's name is found first; then the file under it must be the one this move created,
        // by the identity the record saved. A record without it, or another file under the name, is left.
        // It goes only while the original is in place: it is then never the only copy.
        var partialLeft = false
        var partial = stat()
        if fstatat(folder, entry.draft, &partial, AT_SYMLINK_NOFOLLOW) == 0 {
            let owned = entry.draftFile.map { $0 == FileMark(partial) } ?? false
            if originalStays, owned, (partial.st_mode & S_IFMT) == S_IFREG, partial.st_nlink == 1,
               UInt64(partial.st_size) <= entry.identity.size, unlinkat(folder, entry.draft, 0) == 0 {
                _ = fcntl(folder, F_FULLFSYNC)
            } else {
                partialLeft = true
            }
        }
        // The copy counts only if its bytes are the original's: by the digest saved once it was named,
        // or, before that, by the unedited original itself.
        var copyMatches = false
        var copyFound = false
        let copy = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if copy >= 0 {
            var info = stat()
            if fstat(copy, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, UInt64(info.st_size) == entry.identity.size {
                copyFound = true
                let found = digest(of: copy).map(hex)
                if let expected = entry.digest {
                    copyMatches = found == expected
                } else if originalStays, !edited {
                    copyMatches = found != nil && found == fileDigest(source).map(hex)
                }
            }
            close(copy)
        }
        if copyMatches {
            guard originalStays else { return MoveResult(.moved) }
            if edited {
                return MoveResult(.needsAttention, "The copy in \(moved) on \(disk) is from before \(name) changed, and the changed original is still in \(folderName). Check both.")
            }
            return MoveResult(.needsAttention, both)
        }
        if originalStays {
            if copyFound, edited {
                return MoveResult(.needsAttention, "\(name) in \(moved) on \(disk) may be an earlier copy, and the changed original is still in \(folderName). Check both.")
            }
            if partialLeft {
                return MoveResult(.interrupted, "MacLounge stopped before the copy was finished. Nothing was moved. A hidden partial copy may remain in \(moved) on \(disk).")
            }
            return MoveResult(.interrupted, "MacLounge stopped before the copy was finished. Nothing was moved.")
        }
        return MoveResult(.needsAttention, "Check \(moved) on \(disk) and \(folderName).", settled: false)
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
