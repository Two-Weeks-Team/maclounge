#if os(macOS)
import Darwin
import Foundation

/// One Mac dashboard per user, including builds with a separate QA bundle ID or HOME.
public final class MacAppLock {
    private let descriptor: Int32

    private init(_ descriptor: Int32) { self.descriptor = descriptor }

    deinit { close(descriptor) }

    public static func acquire() throws -> MacAppLock? {
        var directory = [CChar](repeating: 0, count: Int(PATH_MAX))
        let size = confstr(_CS_DARWIN_USER_DIR, &directory, directory.count)
        guard size > 0, size <= directory.count else { throw POSIXError(.EINVAL) }
        let url = URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        return try acquire(at: url.appendingPathComponent("org.maclounge.mac.lock"))
    }

    static func acquire(at url: URL) throws -> MacAppLock? {
        let flags = O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW
        let fd = open(url.path, flags, 0o600)
        if fd < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // Never unlink the file. All contenders must lock the same inode, even after a crash.
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(fd)
            if error == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        return MacAppLock(fd)
    }
}
#endif
