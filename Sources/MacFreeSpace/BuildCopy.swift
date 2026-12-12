import Foundation
import CryptoKit
import Darwin

struct BuildCopy: Identifiable {
    enum Failure: Error { case changed, busy, recovery(URL) }
    struct Entry: Equatable {
        let url: URL
        let volume: dev_t
        let inode: ino_t
        let directory: ino_t
        let size: Int64
        let modified: Int64
        let changed: Int64
        let hash: Data
    }
    let remove: Entry
    let keep: Entry
    var id: URL { remove.url }
    private static let markers = ["contract": "ContractTests", "guidance": "GuidanceTests",
                                  "dashboard": "DashboardTests"]
    private init(remove: Entry, keep: Entry) { self.remove = remove; self.keep = keep }

    static func discover() throws -> [BuildCopy] {
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &path, path.count)
        guard count > 1, count <= path.count else { throw Failure.changed }
        let base = try canonical(URL(fileURLWithPath: String(cString: path)))
        return try scan(in: base)
    }

    static func canonical(_ url: URL) throws -> URL {
        guard let buffer = realpath(url.path, nil) else { throw Failure.changed }
        defer { free(buffer) }
        return URL(fileURLWithPath: String(cString: buffer))
    }

    private static func directory(_ url: URL) throws -> stat {
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR,
              s.st_mode & 0o777 == 0o700, s.st_uid == getuid() else { throw Failure.changed }
        return s
    }

    private static func read(_ url: URL, marker: String) throws -> (Entry, Data) {
        let folder = try directory(url.deletingLastPathComponent())
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.changed }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode == S_IFREG | 0o755, s.st_flags == 0,
              s.st_uid == getuid(), s.st_dev == folder.st_dev, s.st_nlink == 1,
              (100_000...8_000_000).contains(s.st_size) else { throw Failure.changed }
        var attrs = [CChar](repeating: 0, count: 64)
        let n = flistxattr(fd, &attrs, attrs.count, 0)
        guard n == 0 || (n == "com.apple.provenance".utf8.count + 1 && String(cString: attrs) == "com.apple.provenance") else { throw Failure.changed }
        guard let bytes = try file.read(upToCount: Int(s.st_size) + 1), bytes.count == s.st_size,
              bytes.starts(with: [0xcf, 0xfa, 0xed, 0xfe]),
              bytes.range(of: Data(marker.utf8)) != nil else { throw Failure.changed }
        var after = stat()
        guard lstat(url.path, &after) == 0, s.st_ino == after.st_ino, s.st_dev == after.st_dev,
              s.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              s.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw Failure.changed }
        return (Entry(url: url, volume: s.st_dev, inode: s.st_ino, directory: folder.st_ino,
                      size: s.st_size, modified: Int64(s.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(s.st_mtimespec.tv_nsec),
                      changed: Int64(s.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(s.st_ctimespec.tv_nsec),
                      hash: Data(SHA256.hash(data: bytes))), bytes)
    }

    static func scan(in base: URL) throws -> [BuildCopy] {
        let root = try directory(base)
        var groups = [String: [Entry]]()
        let folders = try FileManager.default.contentsOfDirectory(atPath: base.path)
        for folder in folders where folder.range(of: #"^disk-space-checks\.[A-Za-z0-9]{6}$"#, options: .regularExpression) != nil {
            let dir = base.appendingPathComponent(folder)
            guard let info = try? directory(dir), info.st_dev == root.st_dev else { continue }
            for (name, test) in markers {
                guard let (entry, _) = try? read(dir.appendingPathComponent(name), marker: "\(name)/\(test).swift") else { continue }
                groups[name + entry.hash.base64EncodedString(), default: []].append(entry)
            }
        }
        var results = [BuildCopy]()
        for entries in groups.values {
            let ordered = entries.sorted { $0.modified > $1.modified }
            guard let keeper = ordered.first else { continue }
            for older in ordered.dropFirst() where older.modified < keeper.modified && older.inode != keeper.inode {
                results.append(BuildCopy(remove: older, keep: keeper))
            }
        }
        return results.sorted { $0.remove.modified < $1.remove.modified }
    }

    // lsof checks the entire mount table, including inaccessible Xcode runtime
    // images. Accept only complete warnings about a different APFS device.
    static func noOpenFiles(_ output: Data, volume: dev_t) -> Bool {
        if output.isEmpty { return true }
        guard let text = String(data: output, encoding: .utf8), text.hasSuffix("\n") else { return false }
        let lines = text.dropLast().split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count.isMultiple(of: 3) else { return false }
        let mount = "lsof: WARNING: can't stat() apfs file system /private/var/run/com.apple.security.cryptexd/mnt/"
        let prefix = "      assuming \"dev=", suffix = "\" from mount table"
        for i in stride(from: 0, to: lines.count, by: 3) {
            let device = lines[i + 2]
            guard lines[i].hasPrefix(mount), lines[i].count > mount.count,
                  lines[i + 1] == "      Output information may be incomplete.",
                  device.hasPrefix(prefix), device.hasSuffix(suffix),
                  let other = UInt32(device.dropFirst(prefix.count).dropLast(suffix.count), radix: 16),
                  other != UInt32(bitPattern: volume) else { return false }
        }
        return true
    }

    func execute() throws {
        let name = remove.url.lastPathComponent
        guard let test = Self.markers[name] else { throw Failure.changed }
        let marker = "\(name)/\(test).swift"
        let task = Process(), output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-nP", "-Fp", remove.url.path, keep.url.path]
        task.standardOutput = output
        task.standardError = output
        try task.run()
        let status = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationReason == .exit, task.terminationStatus == 1,
              remove.volume == keep.volume, Self.noOpenFiles(status, volume: remove.volume) else { throw Failure.busy }
        let (current, bytes) = try Self.read(remove.url, marker: marker)
        let (saved, retained) = try Self.read(keep.url, marker: marker)
        guard current == remove, saved == keep, bytes == retained else { throw Failure.changed }
        let parent = remove.url.deletingLastPathComponent()
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw Failure.changed }
        defer { close(fd) }
        var info = stat()
        let staged = ".verify-" + UUID().uuidString
        guard fstat(fd, &info) == 0, info.st_ino == remove.directory, info.st_dev == remove.volume,
              renameatx_np(fd, name, fd, staged, UInt32(RENAME_EXCL)) == 0 else { throw Failure.changed }
        let url = parent.appendingPathComponent(staged)
        do {
            // Confirm the object we actually moved before unlinking it. A rename changes ctime.
            let (check, data) = try Self.read(url, marker: marker)
            let (last, contents) = try Self.read(keep.url, marker: marker)
            guard check.inode == remove.inode, check.volume == remove.volume, check.directory == remove.directory,
                  check.modified == remove.modified, last == keep, contents == data,
                  unlinkat(fd, staged, 0) == 0 else { throw Failure.changed }
        } catch {
            guard renameatx_np(fd, staged, fd, name, UInt32(RENAME_EXCL)) == 0 else { throw Failure.recovery(url) }
            throw error
        }
    }
}
