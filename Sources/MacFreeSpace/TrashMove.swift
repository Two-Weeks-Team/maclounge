import Foundation
import Darwin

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
                        changed: timespec, mover: (URL) throws -> URL) throws -> URL {
        let fd = open(source.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.changed }
        defer { close(fd) }
        let parent = open(source.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw Failure.changed }
        defer { close(parent) }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_dev == volume, before.st_ino == inode,
              before.st_size == size, before.st_nlink == 1,
              before.st_ctimespec.tv_sec == changed.tv_sec,
              before.st_ctimespec.tv_nsec == changed.tv_nsec else { throw Failure.changed }
        let target = try mover(source)
        var moved = stat(), after = stat(), replacement = stat()
        guard target.path != source.path, lstat(target.path, &moved) == 0 else {
            throw Failure.inspectTrash(target)
        }
        guard moved.st_dev == volume, moved.st_ino == inode,
              fstat(fd, &after) == 0, after.st_nlink == 1, after.st_size == size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
            // Never overwrite a new file at the original location.
            guard renameatx_np(AT_FDCWD, target.path, parent, source.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
                throw Failure.inspectTrash(target)
            }
            throw Failure.changed
        }
        guard lstat(source.path, &replacement) != 0, errno == ENOENT else {
            throw Failure.inspectTrash(target)
        }
        return target
    }
}
