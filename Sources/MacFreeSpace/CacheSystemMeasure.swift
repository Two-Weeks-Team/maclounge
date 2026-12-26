import Darwin
import Foundation

/// Read-only observations for one serial PhoneCacheDesk. Neither a receipt nor a
/// measurement authorizes an operation. Only the desk supplies the local paths.
public final class CacheSystemMeasure {
    public typealias Action = PhoneCacheSecondChoice.Action

    struct IO {
        var volume: (URL) -> UUID? = { url in
            guard let text = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
                  let id = UUID(uuidString: text), id.uuidString != "00000000-0000-0000-0000-000000000000"
            else { return nil }
            return id
        }
        var fingerprint: (URL) -> String = { ResultBundles.describe($0).fingerprint }
        var free: (URL) -> Int64? = SimulatorCleanup.freeBytes
        var absent: (Int32, String) -> Bool = { fd, name in
            var entry = stat()
            return fstatat(fd, name, &entry, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
        }
        // Same available blocks as SimulatorCleanup.freeBytes, on the pinned directory.
        var remaining: (Int32) -> Int64? = { fd in
            var fs = statfs()
            guard fstatfs(fd, &fs) == 0, fs.f_bsize > 0, let blocks = Int64(exactly: fs.f_bavail)
            else { return nil }
            let (bytes, overflow) = blocks.multipliedReportingOverflow(by: Int64(fs.f_bsize))
            return overflow ? nil : bytes
        }
    }

    private struct Folder {
        let handle: FileHandle
        let url: URL
        let device: dev_t
        let inode: ino_t
        let volume: UUID

        init?(_ path: String, _ io: IO) {
            guard path.hasPrefix("/"), !path.hasSuffix("/"), !path.contains("//"), !path.utf8.contains(0),
                  !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard fd >= 0 else { return nil }
            handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            url = URL(fileURLWithPath: path, isDirectory: true)
            var info = stat()
            guard fstat(fd, &info) == 0, let uuid = io.volume(url) else { return nil }
            device = info.st_dev
            inode = info.st_ino
            volume = uuid
        }

        func contains(_ child: Folder) -> Bool {
            var info = stat()
            return device == child.device && volume == child.volume
                && fstatat(handle.fileDescriptor, child.url.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0
                && info.st_dev == child.device && info.st_ino == child.inode
        }

        func current(_ io: IO) -> Bool {
            // Fresh URL avoids a cached resource value from the first lookup.
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_dev == device && info.st_ino == inode
                && io.volume(URL(fileURLWithPath: url.path, isDirectory: true)) == volume
        }
    }

    private let io: IO
    private let lock = NSLock()
    private var pending: (action: Action, parent: Folder)?

    public convenience init() { self.init(io: IO()) }
    init(io: IO) { self.io = io }

    private func observe(_ path: String) -> (CacheReceipt.Reading, Folder)? {
        guard let folder = Folder(path, io), folder.current(io) else { return nil }
        let fingerprint = io.fingerprint(folder.url)
        guard !fingerprint.isEmpty, let bytes = io.free(folder.url), bytes >= 0, folder.current(io)
        else { return nil }
        return (.init(path: path, fingerprint: fingerprint, volume: folder.volume, freeBytes: bytes), folder)
    }

    public func readVolume(_ path: String) -> CacheReceipt.Reading? {
        observe(path)?.0
    }

    /// Keep only the parent open across the operation, never the item being removed.
    /// A cancelled attempt is superseded by the next operation or desk teardown.
    public func measure(_ action: Action, _ phase: PhoneCacheSecondChoice.Phase) -> PhoneCacheSecondChoice.Sample? {
        lock.withLock {
            let path = action.item.trashed
            let bytes: Int64
            switch phase {
            case .before:
                guard pending?.action.operation != action.operation else { return nil }
                pending = nil
                guard action.index >= 0, let (reading, item) = observe(path),
                      reading.matches(path, action.item), reading.volume.uuidString == action.volume,
                      let parent = Folder(item.url.deletingLastPathComponent().path, io),
                      parent.contains(item),
                      parent.current(io), item.current(io) else { return nil }
                pending = (action, parent)
                bytes = reading.freeBytes
            case .after:
                guard let (saved, parent) = pending, saved.operation == action.operation,
                      saved.offer == action.offer, saved.index == action.index, saved.item == action.item,
                      saved.item.original.utf8.elementsEqual(action.item.original.utf8),
                      saved.item.trashed.utf8.elementsEqual(path.utf8), saved.volume == action.volume
                else { return nil }
                pending = nil
                defer { withExtendedLifetime(parent.handle) {} }
                let fd = parent.handle.fileDescriptor
                let name = URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
                guard parent.current(io), io.absent(fd, name),
                      let value = io.remaining(fd), value >= 0,
                      io.absent(fd, name), parent.current(io) else { return nil }
                bytes = value
            }
            return .init(operation: action.operation, offer: action.offer, index: action.index,
                         volume: action.volume, phase: phase, at: Date(), bytes: bytes)
        }
    }
}
