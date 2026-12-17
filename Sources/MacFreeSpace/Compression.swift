import CryptoKit
import Darwin
import Foundation

/// Lossless APFS compression of files a person picks: a compressed copy is made next to each file and checked
/// (content, permissions, owner, times, extended attributes, signature) before it takes the file's place in one
/// atomic swap; the file is checked again in place and the uncompressed one goes to the Trash. Anything that does not
/// match puts the original back. A sample is compressed first; the rest follows only when it saved 10% or more.
public struct CompressionCandidate: Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        case alreadyCompressed, hardLinked, openFile, recentlyChanged, resourceFork, unreadable, tooSmall
    }
    public enum Status: Equatable, Sendable { case keep([Reason]), ready }
    public let path: String
    public let size: Int64
    public let allocated: Int64
    public let status: Status
}

/// Everything about a file the compressed copy must keep.
public struct FileFacts: Equatable, Sendable {
    public let sha256: String
    public let mode: UInt16
    public let uid: UInt32
    public let gid: UInt32
    public let modified: Int
    public let modifiedNanos: Int
    public let xattrs: [String: Data]
    /// Signed code: whether it verifies. Nil for a file that is not Mach-O.
    public let signatureValid: Bool?
}

public struct CompressionTrial: Equatable, Sendable {
    public let path: String
    public let before: Int64
    public let after: Int64?
    public let problem: String?
}

public struct CompressionApproval: Codable, Equatable, Sendable {
    public let id: UUID
    /// path → identity (dev:ino:size:mtime) as shown.
    public let files: [String: String]
    public let expires: Date

    public init(_ paths: [String], now: Date) {
        id = UUID()
        files = Dictionary(uniqueKeysWithValues: paths.map { ($0, Compression.identity($0) ?? "") })
        expires = now.addingTimeInterval(600)
    }

    public func valid(at now: Date) -> Bool { now < expires }
}

public struct CompressionReceipt: Equatable, Sendable {
    public struct Done: Equatable, Sendable {
        public let path: String
        public let before: Int64
        public let after: Int64
        /// Where the uncompressed file went (the Trash).
        public let original: String
    }
    public struct Left: Equatable, Sendable {
        public let path: String
        public let why: String
    }
    public let done: [Done]
    public let left: [Left]
    public var saved: Int64 { done.map { $0.before - $0.after }.reduce(0, +) }
}

public enum Compression {
    public static let minimumSaving = 0.10

    static func lstatOf(_ path: String) -> stat? {
        var s = stat()
        return lstat(path, &s) == 0 ? s : nil
    }

    public static func identity(_ path: String) -> String? {
        guard let s = lstatOf(path) else { return nil }
        return "\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)"
    }

    public static func allocated(_ path: String) -> Int64? { lstatOf(path).map { Int64($0.st_blocks) * 512 } }

    static func compressed(_ s: stat) -> Bool { (s.st_flags & UInt32(UF_COMPRESSED)) != 0 }

    /// Extended attributes by name and value; the ones APFS uses for compression itself are left out.
    static func xattrs(_ path: String) -> [String: Data]? {
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { return nil }
        if size == 0 { return [:] }
        var names = [CChar](repeating: 0, count: size)
        guard listxattr(path, &names, size, XATTR_NOFOLLOW) == size else { return nil }
        var out: [String: Data] = [:]
        for raw in names.split(separator: 0) {
            let name = String(decoding: raw.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if name == "com.apple.decmpfs" || name == "com.apple.ResourceFork" && compressedPath(path) { continue }
            let n = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard n >= 0 else { return nil }
            var value = Data(count: n)
            if n > 0 {
                let got = value.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, n, 0, XATTR_NOFOLLOW) }
                guard got == n else { return nil }
            }
            out[name] = value
        }
        return out
    }

    static func compressedPath(_ path: String) -> Bool { lstatOf(path).map(compressed) ?? false }

    static func machO(_ path: String) -> Bool {
        guard let h = FileHandle(forReadingAtPath: path), let d = try? h.read(upToCount: 4), d.count == 4 else { return false }
        try? h.close()
        let magic = d.withUnsafeBytes { $0.load(as: UInt32.self) }
        return [0xfeedface, 0xfeedfacf, 0xcefaedfe, 0xcffaedfe, 0xcafebabe, 0xbebafeca].contains(magic)
    }

    public static func facts(_ path: String) -> FileFacts? {
        guard let s = lstatOf(path), (s.st_mode & S_IFMT) == S_IFREG, let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var hash = SHA256()
        do {
            while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        } catch { return nil }
        guard let x = xattrs(path) else { return nil }
        var signature: Bool?
        if machO(path) { signature = CacheActivity.run("/usr/bin/codesign", ["-v", "--strict", path], timeout: 60).0 == 0 }
        return FileFacts(sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), mode: s.st_mode, uid: s.st_uid,
                         gid: s.st_gid, modified: s.st_mtimespec.tv_sec, modifiedNanos: s.st_mtimespec.tv_nsec, xattrs: x,
                         signatureValid: signature)
    }

    /// Regular files of at least `minimum` bytes under a folder, without following links, with the reasons each stays.
    public static func scan(_ folder: URL, now: Date = Date(), minimum: Int64 = 1 << 20, quiet: TimeInterval = 600,
                            open: (String) -> Bool? = openFile) -> [CompressionCandidate] {
        var out: [CompressionCandidate] = []
        func walk(_ dir: String, _ depth: Int) {
            guard depth <= 8, let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
            for name in names.sorted() {
                let path = dir + "/" + name
                guard let s = lstatOf(path) else { continue }
                if (s.st_mode & S_IFMT) == S_IFDIR { walk(path, depth + 1); continue }
                guard (s.st_mode & S_IFMT) == S_IFREG else { continue }
                var why: [CompressionCandidate.Reason] = []
                if Int64(s.st_size) < minimum { continue }
                if compressed(s) { why.append(.alreadyCompressed) }
                if s.st_nlink > 1 { why.append(.hardLinked) }
                if now.timeIntervalSince1970 - Double(s.st_mtimespec.tv_sec) < quiet { why.append(.recentlyChanged) }
                if getxattr(path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW) >= 0 && !compressed(s) { why.append(.resourceFork) }
                if access(path, R_OK) != 0 { why.append(.unreadable) }
                if why.isEmpty { switch open(path) { case true?: why.append(.openFile); case nil: why.append(.unreadable); default: break } }
                out.append(CompressionCandidate(path: path, size: Int64(s.st_size), allocated: Int64(s.st_blocks) * 512,
                                                status: why.isEmpty ? .ready : .keep(why)))
            }
        }
        walk(folder.resolvingSymlinksInPath().path, 0)
        return out
    }

    public static let openFile: (String) -> Bool? = { path in
        let (code, out) = CacheActivity.run("/usr/sbin/lsof", ["-t", path], timeout: 30)
        if !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return code == 0 || code == 1 ? false : nil
    }

    /// A compressed copy next to the file, checked against it. The caller owns the copy.
    struct Refused: Error, Equatable { let why: String }

    static func compressedCopy(of path: String, facts original: FileFacts) -> Result<String, Refused> {
        let dir = (path as NSString).deletingLastPathComponent
        let copy = dir + "/.maclounge-compress-" + UUID().uuidString
        // On APFS ditto clones instead of copying unless told not to, and a clone is never compressed.
        let (code, _) = CacheActivity.run("/usr/bin/ditto", ["--hfsCompression", "--noclone", path, copy], timeout: 600)
        guard code == 0 else { _ = unlink(copy); return .failure(Refused(why: "copy")) }
        guard let s = lstatOf(copy), compressed(s) else { _ = unlink(copy); return .failure(Refused(why: "not compressed")) }
        guard let copied = facts(copy) else { _ = unlink(copy); return .failure(Refused(why: "copy unreadable")) }
        if let why = mismatch(original, copied) { _ = unlink(copy); return .failure(Refused(why: why)) }
        return .success(copy)
    }

    static func mismatch(_ a: FileFacts, _ b: FileFacts) -> String? {
        if a.sha256 != b.sha256 { return "content" }
        if a.mode != b.mode { return "permissions" }
        if a.uid != b.uid || a.gid != b.gid { return "owner" }
        if a.modified != b.modified || a.modifiedNanos != b.modifiedNanos { return "time" }
        if a.xattrs != b.xattrs { return "extended attributes" }
        if a.signatureValid != b.signatureValid { return "signature" }
        return nil
    }

    /// Compresses copies of a sample and measures them; the files themselves are not touched.
    public static func trial(_ paths: [String]) -> [CompressionTrial] {
        paths.map { path in
            let before = allocated(path) ?? 0
            guard let f = facts(path) else { return CompressionTrial(path: path, before: before, after: nil, problem: "unreadable") }
            switch compressedCopy(of: path, facts: f) {
            case let .success(copy):
                let after = allocated(copy)
                _ = unlink(copy)
                return CompressionTrial(path: path, before: before, after: after, problem: nil)
            case let .failure(r): return CompressionTrial(path: path, before: before, after: nil, problem: r.why)
            }
        }
    }

    public static func saving(_ trials: [CompressionTrial]) -> Double? {
        let ok = trials.filter { $0.after != nil }
        let before = ok.map(\.before).reduce(0, +)
        guard before > 0, ok.count == trials.count else { return nil }
        return Double(before - ok.map { $0.after! }.reduce(0, +)) / Double(before)
    }

    public typealias Mover = (URL) throws -> URL
    public static let trash: Mover = { url in
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        guard let to = out as URL? else { throw CocoaError(.fileWriteUnknown) }
        return to
    }

    public enum Held: Error, Equatable { case expired, alreadyUsed }

    /// Compresses each approved file in place. Each is checked against the approval, copied compressed and checked,
    /// swapped in atomically, checked again where it is, and the uncompressed file moved with `mover`. A file that
    /// fails anywhere stays as it was and is listed with the reason. `swap` is the atomic exchange (injectable).
    public static func apply(_ approval: CompressionApproval, now: Date, spent: SpentApprovals = spentStandard,
                             open: (String) -> Bool? = openFile, mover: Mover = trash,
                             swap: (String, String) -> Bool = { renamex_np($0, $1, UInt32(RENAME_SWAP)) == 0 })
        -> Result<CompressionReceipt, Held> {
        guard approval.valid(at: now) else { return .failure(.expired) }
        guard spent.spend(approval.id) else { return .failure(.alreadyUsed) }
        var done: [CompressionReceipt.Done] = [], left: [CompressionReceipt.Left] = []
        for (path, expected) in approval.files.sorted(by: { $0.key < $1.key }) {
            func skip(_ why: String) { left.append(.init(path: path, why: why)) }
            guard identity(path) == expected, let s = lstatOf(path) else { skip("changed"); continue }
            guard !compressed(s) else { skip("already compressed"); continue }
            guard s.st_nlink == 1 else { skip("hard linked"); continue }
            guard open(path) == false else { skip("open"); continue }
            let before = Int64(s.st_blocks) * 512
            guard let f = facts(path) else { skip("unreadable"); continue }
            let copy: String
            switch compressedCopy(of: path, facts: f) {
            case let .success(c): copy = c
            case let .failure(r): skip(r.why); continue
            }
            // Checked once more right before the swap: the file must still be the one approved.
            guard identity(path) == expected, swap(copy, path) else { _ = unlink(copy); skip("changed"); continue }
            // `path` now holds the compressed file and `copy` the original.
            guard let placed = facts(path), mismatch(f, placed) == nil, compressedPath(path) else {
                _ = swap(copy, path)
                _ = unlink(copy)
                skip("check after swap")
                continue
            }
            do {
                let away = try mover(URL(fileURLWithPath: copy))
                done.append(.init(path: path, before: before, after: allocated(path) ?? before, original: away.path))
            } catch {
                // The uncompressed copy stays next to the file, hidden; the file itself is already checked.
                done.append(.init(path: path, before: before, after: allocated(path) ?? before, original: copy))
            }
        }
        return .success(CompressionReceipt(done: done, left: left))
    }

    public static var spentStandard: SpentApprovals {
        if let path = ProcessInfo.processInfo.environment["MACLOUNGE_COMPRESS_APPROVALS"], !path.isEmpty {
            return SpentApprovals(url: URL(fileURLWithPath: path))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SpentApprovals(url: support.appendingPathComponent("org.maclounge.mac/SpentCompressionApprovals.json"))
    }
}
