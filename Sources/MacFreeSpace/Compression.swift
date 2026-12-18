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
        /// Shares blocks with a clone, or whether it does could not be read.
        case sharedBlocks
        /// Code whose signature could not be checked.
        case signatureUnknown
    }
    public enum Status: Equatable, Sendable { case keep([Reason]), ready }
    public let path: String
    public let size: Int64
    public let allocated: Int64
    public let status: Status
    /// The file as it was seen (dev:ino:size:mtime) and when.
    public let identity: String
    public let seen: Date

    public init(path: String, size: Int64, allocated: Int64, status: Status, identity: String = "", seen: Date = Date()) {
        self.path = path; self.size = size; self.allocated = allocated; self.status = status; self.identity = identity
        self.seen = seen
    }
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
    /// The file the sample was taken from.
    public let identity: String

    public init(path: String, before: Int64, after: Int64?, problem: String?, identity: String = "") {
        self.path = path; self.before = before; self.after = after; self.problem = problem; self.identity = identity
    }
}

public struct CompressionApproval: Equatable, Sendable {
    public let id: UUID
    /// path → identity (dev:ino:size:mtime) as the list showed it, not as it is when approved.
    public let files: [String: String]
    /// The sample shown, with the files it was taken from.
    public let sample: [CompressionTrial]
    /// Ten minutes from the earliest look at a file.
    public let expires: Date

    /// Approves the ready files as the list and the sample showed them.
    public init(_ shown: [CompressionCandidate], sample: [CompressionTrial]) {
        id = UUID()
        let ready = shown.filter { $0.status == .ready }
        files = Dictionary(uniqueKeysWithValues: ready.map { ($0.path, $0.identity) })
        self.sample = sample
        expires = (ready.map(\.seen).min() ?? .distantPast).addingTimeInterval(600)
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
        /// Where an untouched copy of the original now is, when it is not at `path`.
        public let originalAt: String?
        /// Another app saved a newer file at `path`: that file stays, and `originalAt` holds the earlier version,
        /// not something to rename back over it.
        public let newerInPlace: Bool
        /// A version that changed while this run held it, and it cannot be told whether by a fault or by another app's
        /// write: kept where it is (possibly `path` itself) rather than removed.
        public let changedAt: String?

        public init(path: String, why: String, originalAt: String? = nil, newerInPlace: Bool = false, changedAt: String? = nil) {
            self.path = path; self.why = why; self.originalAt = originalAt; self.newerInPlace = newerInPlace
            self.changedAt = changedAt
        }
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

    /// Bytes only this file holds (APFS keeps this per file); less than what it is allocated when it shares blocks
    /// with a clone. Nil when the volume does not say.
    public static func privateSize(_ path: String) -> Int64? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = [UInt8](repeating: 0, count: 64)
        let options = UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)
        guard getattrlist(path, &list, &buffer, buffer.count, options) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw -> Int64? in
            // length, then the attributes returned, then the private size.
            let returned = raw.load(fromByteOffset: 4, as: attribute_set_t.self)
            guard returned.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 else { return nil }
            return raw.loadUnaligned(fromByteOffset: 4 + MemoryLayout<attribute_set_t>.size, as: Int64.self)
        }
    }

    /// The reasons a file stays, as it is right now.
    static func keep(_ path: String, _ s: stat, now: Date, quiet: TimeInterval, open: (String) -> Bool?) -> [CompressionCandidate.Reason] {
        var why: [CompressionCandidate.Reason] = []
        if compressed(s) { why.append(.alreadyCompressed) }
        if s.st_nlink > 1 { why.append(.hardLinked) }
        if now.timeIntervalSince1970 - Double(s.st_mtimespec.tv_sec) < quiet { why.append(.recentlyChanged) }
        if getxattr(path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW) >= 0 && !compressed(s) { why.append(.resourceFork) }
        if access(path, R_OK) != 0 { why.append(.unreadable) }
        if !compressed(s) {
            if let p = privateSize(path) { if p < Int64(s.st_blocks) * 512 { why.append(.sharedBlocks) } } else { why.append(.sharedBlocks) }
        }
        if why.isEmpty && machO(path) {
            if CacheActivity.run("/usr/bin/codesign", ["-v", "--strict", path], timeout: 60).0 > 1 { why.append(.signatureUnknown) }
        }
        if why.isEmpty { switch open(path) { case true?: why.append(.openFile); case nil: why.append(.unreadable); default: break } }
        return why
    }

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

    /// The SHA-256 of a regular file's content, read without following links.
    public static func sha256(_ path: String) -> String? {
        guard let s = lstatOf(path), (s.st_mode & S_IFMT) == S_IFREG, let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var hash = SHA256()
        do {
            while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        } catch { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func facts(_ path: String) -> FileFacts? {
        guard let s = lstatOf(path), let digest = sha256(path) else { return nil }
        guard let x = xattrs(path) else { return nil }
        var signature: Bool?
        if machO(path) {
            // 0: verifies; 1: does not (unsigned or broken); anything else: not known.
            switch CacheActivity.run("/usr/bin/codesign", ["-v", "--strict", path], timeout: 60).0 {
            case 0: signature = true
            case 1: signature = false
            default: return nil
            }
        }
        return FileFacts(sha256: digest, mode: s.st_mode, uid: s.st_uid,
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
                if Int64(s.st_size) < minimum { continue }
                let why = keep(path, s, now: now, quiet: quiet, open: open)
                out.append(CompressionCandidate(path: path, size: Int64(s.st_size), allocated: Int64(s.st_blocks) * 512,
                                                status: why.isEmpty ? .ready : .keep(why), identity: identity(path) ?? "", seen: now))
            }
        }
        // realpath, not resolvingSymlinksInPath, which turns /private/tmp back into /tmp.
        walk(BuildCaches.realRoot(folder)?.path ?? folder.path, 0)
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
            let id = identity(path) ?? ""
            guard let f = facts(path) else { return CompressionTrial(path: path, before: before, after: nil, problem: "unreadable", identity: id) }
            switch compressedCopy(of: path, facts: f) {
            case let .success(copy):
                let after = allocated(copy)
                _ = unlink(copy)
                return CompressionTrial(path: path, before: before, after: after, problem: nil, identity: id)
            case let .failure(r): return CompressionTrial(path: path, before: before, after: nil, problem: r.why, identity: id)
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

    public enum Held: Error, Equatable { case expired, alreadyUsed, sampleTooSmall, sampleNotShown }

    /// Compresses each approved file in place. The approval must carry a sample that saved 10% or more, taken from
    /// files the list showed. Each file must still be the one shown and still pass every reason to keep it; it is
    /// copied compressed and checked, swapped in atomically, checked again where it is, and the uncompressed file
    /// moved with `mover`. A file that fails anywhere is put back as it was and listed with the reason. A copy is
    /// removed only when it is the compressed duplicate and the original is checked whole at its own path; otherwise
    /// it stays, and the receipt says where the original is. `swap` is the atomic exchange (injectable).
    public static func apply(_ approval: CompressionApproval, now: Date, spent: SpentApprovals = spentStandard,
                             quiet: TimeInterval = 600, open: (String) -> Bool? = openFile, mover: Mover = trash,
                             swap: (String, String) -> Bool = { renamex_np($0, $1, UInt32(RENAME_SWAP)) == 0 })
        -> Result<CompressionReceipt, Held> {
        guard approval.valid(at: now) else { return .failure(.expired) }
        guard !approval.sample.isEmpty, approval.sample.allSatisfy({ approval.files[$0.path] == $0.identity }) else {
            return .failure(.sampleNotShown)
        }
        guard (saving(approval.sample) ?? 0) >= minimumSaving else { return .failure(.sampleTooSmall) }
        guard spent.spend(approval.id) else { return .failure(.alreadyUsed) }
        var done: [CompressionReceipt.Done] = [], left: [CompressionReceipt.Left] = []
        for (path, expected) in approval.files.sorted(by: { $0.key < $1.key }) {
            func skip(_ why: String, _ at: String? = nil, newer: Bool = false) {
                left.append(.init(path: path, why: why, originalAt: at, newerInPlace: newer))
            }
            guard identity(path) == expected, let s = lstatOf(path) else { skip("changed"); continue }
            let why = keep(path, s, now: now, quiet: quiet, open: open)
            guard why.isEmpty else { skip(why.map(\.rawValue).joined(separator: ", ")); continue }
            let before = Int64(s.st_blocks) * 512
            let originalNode = s.st_ino
            guard let f = facts(path) else { skip("unreadable"); continue }
            let copy: String
            switch compressedCopy(of: path, facts: f) {
            case let .success(c): copy = c
            case let .failure(r): skip(r.why); continue
            }
            guard let packedNode = lstatOf(copy)?.st_ino else { skip("copy"); continue }
            func node(_ p: String) -> ino_t? { lstatOf(p)?.st_ino }
            func content(_ p: String) -> String? { lstatOf(p) == nil ? nil : sha256(p) }
            /// Removes this run's compressed copy only when it is that file (inode), still holds exactly the original
            /// content, and the original content is whole at its own path. Anything else is a version someone may need.
            func discard() -> Bool {
                guard node(copy) == packedNode, content(copy) == f.sha256, content(path) == f.sha256 else { return false }
                return unlink(copy) == 0
            }
            /// Says what is where once this run stops touching the file: every version not removed is named.
            func settle(_ why: String, newer: Bool = false) {
                if discard() || lstatOf(copy) == nil { skip(why); return }
                let here = content(path), there = content(copy)
                if here == f.sha256 {
                    // The original is in place; the other file changed during the run (a fault or another app's write).
                    left.append(.init(path: path, why: why, changedAt: copy))
                } else if there == f.sha256 {
                    // The original content is beside; what is in place is a newer save, or a change of unknown origin.
                    left.append(.init(path: path, why: why, originalAt: copy, newerInPlace: newer, changedAt: newer ? nil : path))
                } else {
                    left.append(.init(path: path, why: why, changedAt: copy))
                }
            }
            guard let packed = allocated(copy), packed < before else { settle("no saving"); continue }
            // Every reason to keep it, once more right before the swap: the same file, still one name, not open.
            guard identity(path) == expected, let s2 = lstatOf(path), s2.st_nlink == 1, open(path) == false else {
                settle("changed before the swap; left as it was"); continue
            }
            guard swap(copy, path) else { settle("swap failed"); continue }
            /// Swaps the two back when each is the file this run put there.
            func swapBack() -> Bool { node(path) == packedNode && node(copy) == originalNode && swap(copy, path) }
            // `path` should now hold the compressed copy and `copy` the original. Another inode in either place means
            // another app saved the file at that moment: its save goes, or stays, in place.
            if node(copy) != originalNode {
                if node(path) == packedNode, swap(copy, path) {}
                settle("saved by another app during compression; the new save is in place", newer: true)
                continue
            }
            if node(path) != packedNode {
                settle("saved by another app during compression; the new save is in place", newer: true)
                continue
            }
            // Nothing but this run renames the original, and nothing writes it: different content there is a save made
            // by another app to the file itself. It goes back in place.
            if content(copy) != f.sha256 {
                _ = swapBack()
                settle("written by another app during compression; the new content is in place", newer: true)
                continue
            }
            // The original must still have no other name, and the copy in place must match it.
            guard lstatOf(copy)?.st_nlink == 1, let placed = facts(path), mismatch(f, placed) == nil, compressedPath(path) else {
                if swapBack() { settle("check after swap") }
                else { settle("check after swap; could not put the original back") }
                continue
            }
            // Last look before the uncompressed file goes: still our two files, each holding what it should.
            guard node(path) == packedNode, node(copy) == originalNode, content(copy) == f.sha256 else {
                if node(copy) == originalNode, node(path) == packedNode { _ = swapBack() }
                settle("written by another app during compression; the new content is in place", newer: true)
                continue
            }
            do {
                let away = try mover(URL(fileURLWithPath: copy))
                done.append(.init(path: path, before: before, after: allocated(path) ?? before, original: away.path))
            } catch {
                // Not in the Trash: the original goes back where it was rather than stay hidden.
                if swapBack() { settle("could not move to the Trash; left as it was") }
                else { settle("could not move to the Trash; the original is kept") }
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
