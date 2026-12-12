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
                        mover: (URL) throws -> URL) throws -> URL {
        let fd = open(source.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.changed }
        defer { close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_dev == volume, before.st_ino == inode,
              before.st_size == size, before.st_nlink == 1,
              before.st_ctimespec.tv_sec == changed.tv_sec,
              before.st_ctimespec.tv_nsec == changed.tv_nsec else { throw Failure.changed }
        let target = try mover(source)
        var moved = stat(), after = stat(), replacement = stat()
        // A returned path may already name another file. Never move it back
        // automatically or overwrite a file created at the source path.
        guard target.path != source.path, lstat(target.path, &moved) == 0,
              moved.st_dev == volume, moved.st_ino == inode else {
            throw Failure.inspectTrash(target)
        }
        var hash = SHA256()
        var remaining = size
        var buffer = [UInt8](repeating: 0, count: 1_048_576)
        while remaining > 0 {
            let count = min(buffer.count, Int(remaining))
            guard Darwin.read(fd, &buffer, count) == count else { throw Failure.inspectTrash(target) }
            hash.update(data: Data(buffer.prefix(count)))
            remaining -= Int64(count)
        }
        if let attributes, (try? DuplicatePair.xattrs(fd)) != attributes {
            throw Failure.inspectTrash(target)
        }
        guard Data(hash.finalize()) == digest,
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
}
