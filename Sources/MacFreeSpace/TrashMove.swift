import Foundation
import Darwin
import CryptoKit

enum TrashMove {
    enum Failure: Error {
        case changed
        case inspectTrash(URL)
    }

    static func recycle(_ url: URL) throws -> URL {
        var target: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &target)
        guard let target else { throw Failure.inspectTrash(url) }
        return target as URL
    }

    // Keep the inspected object open across the path-based Trash API. A rename
    // changes ctime, so compare identity, size and mtime again after moving.
    static func perform(_ source: URL, volume: dev_t, inode: ino_t, size: Int64,
                        changed: timespec, digest: Data, attributes: [String: Data]? = nil,
                        keeperIntact: () -> Bool, didMove: (URL) -> Void = { _ in },
                        mover: (URL) throws -> URL) throws -> URL {
        let folder = source.deletingLastPathComponent()
        let parent = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw Failure.changed }
        defer { close(parent) }
        let name = source.lastPathComponent
        let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.changed }
        defer { close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_dev == volume, before.st_ino == inode,
              before.st_size == size, before.st_nlink == 1,
              before.st_ctimespec.tv_sec == changed.tv_sec,
              before.st_ctimespec.tv_nsec == changed.tv_nsec else { throw Failure.changed }
        // Claim this name once. A later save to the original path must never
        // be picked up by the URL-based Trash API.
        let slot = "MacLounge Recovery " + UUID().uuidString
        guard mkdirat(parent, slot, 0o700) == 0 else { throw Failure.changed }
        let stage = openat(parent, slot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard stage >= 0 else { throw Failure.changed }
        defer {
            close(stage)
            _ = unlinkat(parent, slot, AT_REMOVEDIR) // Empty directory only.
        }
        let staged = folder.appendingPathComponent(slot, isDirectory: true).appendingPathComponent(name, isDirectory: false)
        guard renameatx_np(parent, name, stage, name, UInt32(RENAME_EXCL)) == 0 else { throw Failure.changed }
        var claimed = stat()
        func matchesClaim() -> Bool {
            var item = stat()
            return fstatat(stage, name, &item, AT_SYMLINK_NOFOLLOW) == 0
                && item.st_ino == claimed.st_ino && item.st_dev == claimed.st_dev
                && item.st_ctimespec.tv_sec == claimed.st_ctimespec.tv_sec
                && item.st_ctimespec.tv_nsec == claimed.st_ctimespec.tv_nsec
        }
        let target: URL
        do {
            var named = stat()
            guard fstatat(stage, name, &claimed, AT_SYMLINK_NOFOLLOW) == 0,
                  claimed.st_dev == volume, claimed.st_ino == inode,
                  claimed.st_mode == before.st_mode, claimed.st_flags == before.st_flags,
                  claimed.st_gid == before.st_gid, claimed.st_uid == before.st_uid,
                  claimed.st_size == size, claimed.st_nlink == 1,
                  claimed.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
                  claimed.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
                  try Self.digest(fd, size: size) == digest,
                  attributes == nil || (try? DuplicatePair.xattrs(fd)) == attributes,
                  keeperIntact(), matchesClaim(), lstat(staged.path, &named) == 0,
                  named.st_dev == volume, named.st_ino == inode else { throw Failure.changed }
            target = try mover(staged)
        } catch {
            // Only undo our own staging rename, never a returned Trash path.
            guard matchesClaim(), renameatx_np(stage, name, parent, name, UInt32(RENAME_EXCL)) == 0 else {
                throw Failure.inspectTrash(staged)
            }
            throw error
        }
        var moved = stat(), after = stat(), replacement = stat()
        // A returned path may already name another file. Never move it back
        // automatically or overwrite a file created at the source path.
        guard target.path != source.path, lstat(target.path, &moved) == 0,
              moved.st_dev == volume, moved.st_ino == inode else {
            throw Failure.inspectTrash(target)
        }
        // Notifying file presenters can itself update access attributes. Do
        // it after verification, including on a conflicting save, but never
        // announce an unrelated object that replaced the Trash item.
        defer {
            var current = stat()
            if lstat(target.path, &current) == 0, current.st_dev == volume, current.st_ino == inode {
                didMove(target)
            }
        }
        if let attributes, (try? DuplicatePair.xattrs(fd)) != attributes {
            throw Failure.inspectTrash(target)
        }
        guard (try? Self.digest(fd, size: size)) == digest,
              fstat(fd, &after) == 0, after.st_nlink == 1, after.st_size == size,
              after.st_mode == before.st_mode, after.st_flags == before.st_flags,
              after.st_uid == before.st_uid, after.st_gid == before.st_gid,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              lstat(target.path, &moved) == 0, moved.st_dev == volume, moved.st_ino == inode,
              lstat(source.path, &replacement) != 0, errno == ENOENT else {
            throw Failure.inspectTrash(target)
        }
        return target
    }

    private static func digest(_ fd: Int32, size: Int64) throws -> Data {
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw Failure.changed }
        var hash = SHA256()
        var remaining = size
        var buffer = [UInt8](repeating: 0, count: 1_048_576)
        while remaining > 0 {
            let count = min(buffer.count, Int(remaining))
            guard Darwin.read(fd, &buffer, count) == count else { throw Failure.changed }
            hash.update(data: Data(buffer.prefix(count)))
            remaining -= Int64(count)
        }
        return Data(hash.finalize())
    }
}
