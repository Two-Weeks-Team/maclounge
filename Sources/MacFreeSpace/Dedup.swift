import Darwin
import Foundation

/// A large file (a model, a package, an archive) and why it may or may not be replaced by an APFS clone of an
/// identical file. A clone shares the other file's blocks, so the bytes this file holds alone come back once its old
/// copy leaves the Trash; nothing else about it changes.
public struct DedupFile: Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// Has another name: replacing one name would split them.
        case hardLinked
        /// Already shares blocks (a clone), or how much it holds alone cannot be read: no gain can be promised.
        case sharedBlocks
        /// A link in the folder points at it (a package cache's blob, a model's snapshot).
        case referenced
        case openFile, recentlyChanged, unreadable
        /// A copy kept on purpose: in the Trash, or one this app or a tool keeps for recovery.
        case recoveryCopy
        /// Changed while it was being read.
        case changedDuringScan
        /// On another volume than the file it matches: a clone cannot cross volumes.
        case otherVolume
        /// Permissions, owner, flags or extended attributes differ from the file it matches.
        case metadataDiffers
        /// Inside a Python or Conda environment (or site-packages): something may load it, so it is for review only and
        /// not counted.
        case environment
        /// Some folders were not read (too deep, unreadable, or the scan stopped), so a link there may point at it.
        case linksUnknown
        /// Model weights beside the model's own settings (config.json and the like): a set an app may load as it is,
        /// so it is for review only and not counted.
        case modelFolder
    }
    public enum Status: Equatable, Sendable { case keeper, ready, keep([Reason]) }

    public let path: String
    public let size: Int64
    public let allocated: Int64
    /// Bytes only this file holds; nil when the volume does not say.
    public let alone: Int64?
    public let status: Status
    public let identity: String
    /// Flags and the inode change time as read: a link, a flag or an attribute added later changes these.
    public let stamp: String

    public init(path: String, size: Int64, allocated: Int64, alone: Int64?, status: Status, identity: String, stamp: String = "") {
        self.path = path; self.size = size; self.allocated = allocated; self.alone = alone; self.status = status
        self.identity = identity; self.stamp = stamp
    }
}

/// Files of one size and one SHA-256.
public struct DedupGroup: Equatable, Sendable {
    public let sha256: String
    public let size: Int64
    public let files: [DedupFile]

    public var keeper: DedupFile? { files.first { $0.status == .keeper } }
    public var ready: [DedupFile] { files.filter { $0.status == .ready } }
    /// What replacing the ready files could hand back once their old copies leave the Trash: the bytes each holds alone.
    public var expected: Int64 { ready.compactMap(\.alone).reduce(0, +) }
}

public struct DedupScan: Equatable, Sendable {
    public let groups: [DedupGroup]
    /// Every large file looked at, by its size as listed (not what the disk holds).
    public let listed: Int64
    public let looked: Int
    public let seen: Date
    /// The folder read, as a real path.
    public let root: String
    /// Folders not entered: deeper than the limit, or unreadable. Files there were not looked at.
    public let tooDeep: Int
    public let unreadable: Int
    /// Stopped after this many entries; the rest was not read.
    public let cut: Bool
    /// Large files left out because they changed while read.
    public let changed: Int

    public init(groups: [DedupGroup], listed: Int64, looked: Int, seen: Date, root: String = "", tooDeep: Int = 0,
                unreadable: Int = 0, cut: Bool = false, changed: Int = 0) {
        self.groups = groups; self.listed = listed; self.looked = looked; self.seen = seen; self.root = root
        self.tooDeep = tooDeep; self.unreadable = unreadable; self.cut = cut; self.changed = changed
    }

    /// Everything under the folder was read.
    public var complete: Bool { tooDeep == 0 && unreadable == 0 && !cut }
}

public struct DedupApproval: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let path: String
        public let identity: String
        public let stamp: String
        public let keeper: String
        public let keeperIdentity: String
        public let keeperStamp: String
        public let sha256: String
    }
    public let id: UUID
    public let root: String
    public let items: [Item]
    public let expires: Date

    /// Approves the ready files exactly as the scan showed them, each against its group's keeper, for ten minutes.
    public init(_ scan: DedupScan) {
        id = UUID()
        root = scan.root
        items = scan.groups.flatMap { g -> [Item] in
            guard let k = g.keeper else { return [] }
            return g.ready.map { Item(path: $0.path, identity: $0.identity, stamp: $0.stamp, keeper: k.path, keeperIdentity: k.identity,
                                      keeperStamp: k.stamp, sha256: g.sha256) }
        }
        expires = scan.seen.addingTimeInterval(600)
    }

    public func valid(at now: Date) -> Bool { now < expires }
}

public struct DedupReceipt: Equatable, Sendable {
    public struct Done: Equatable, Sendable {
        public let path: String
        public let keeper: String
        /// Bytes the file held alone before, and after it became a clone.
        public let aloneBefore: Int64
        public let aloneAfter: Int64?
        /// Where the file it replaced went (the Trash).
        public let original: String
    }
    public let done: [Done]
    public let left: [CompressionReceipt.Left]

    /// Expected to come back once the Trash is emptied; not measured until then.
    public var expected: Int64 { done.map { $0.aloneBefore - ($0.aloneAfter ?? $0.aloneBefore) }.reduce(0, +) }
}

public enum Dedup {
    public static let minimum: Int64 = 50 << 20

    /// Large regular files under `folder` (four levels, links not followed), grouped by size and SHA-256. Each group
    /// keeps one file as it is (the first that can be read and did not change); the others are ready only when
    /// nothing gives a reason to keep them.
    /// Folders deeper than this are not entered (and counted); entries past `maximumEntries` are not read.
    public static let maximumDepth = 32
    public static let maximumEntries = 500_000

    static func stamp(_ s: stat) -> String { "\(s.st_flags):\(s.st_ctimespec.tv_sec).\(s.st_ctimespec.tv_nsec)" }

    /// Where every link under `root` leads, as real paths, without following any link while walking. A link to a
    /// folder makes every file under that folder referenced.
    /// Only names are read (no contents), so it is cheap to do again right before each swap. `complete` is false
    /// when a folder was too deep or unreadable or the walk stopped: a link there could not be seen.
    static func links(under root: String, depth limit: Int = maximumDepth) -> (targets: Set<String>, complete: Bool) {
        var out = Set<String>()
        var entries = 0
        var complete = true
        func walk(_ dir: String, _ depth: Int) {
            guard depth <= limit else { complete = false; return }
            guard entries < maximumEntries else { complete = false; return }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { complete = false; return }
            for name in names {
                entries += 1
                let path = dir + "/" + name
                guard let s = Compression.lstatOf(path) else { continue }
                if (s.st_mode & S_IFMT) == S_IFDIR { walk(path, depth + 1) }
                else if (s.st_mode & S_IFMT) == S_IFLNK, let target = realpath(path, nil) { out.insert(String(cString: target)); free(target) }
            }
        }
        walk(root, 0)
        return (out, complete)
    }

    static func referenced(_ path: String, by links: Set<String>) -> Bool {
        links.contains(path) || links.contains { path.hasPrefix($0 + "/") }
    }

    static let weightKinds: Set<String> = ["safetensors", "bin", "gguf", "ggml", "pt", "pth", "ckpt", "onnx", "h5", "tflite", "mlmodel", "npz", "msgpack"]
    static let modelSettings = ["config.json", "tokenizer_config.json", "tokenizer.json", "generation_config.json", "model_index.json",
                                "adapter_config.json", "preprocessor_config.json", "params.json", "modelfile", "Modelfile"]

    /// Weights sitting with the settings of the model they belong to. Checked again right before a swap, so settings
    /// added after the approval count.
    static func modelFolder(_ path: String) -> Bool {
        guard weightKinds.contains((path as NSString).pathExtension.lowercased()) else { return false }
        let dir = (path as NSString).deletingLastPathComponent
        return modelSettings.contains { Compression.lstatOf(dir + "/" + $0) != nil }
    }

    /// Inside a Python virtual environment, a Conda environment or site-packages: something may load it. Folders above
    /// the one chosen count too, so choosing a folder inside an environment does not hide it.
    static func environment(_ path: String, root: String = "") -> Bool {
        if path.contains("/site-packages/") || path.contains("/dist-packages/") { return true }
        var dir = (path as NSString).deletingLastPathComponent
        while !dir.isEmpty, dir != "/" {
            for marker in ["pyvenv.cfg", "conda-meta"] where Compression.lstatOf(dir + "/" + marker) != nil { return true }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return false
    }

    /// Large regular files under `folder` (up to `maximumDepth` levels, links not followed), grouped by size and
    /// SHA-256. Each group keeps one file as it is (the first that can be read and did not change); the others are ready
    /// only when nothing gives a reason to keep them. What could not be read is counted, not hidden.
    public static func scan(_ folder: URL, minimum: Int64 = minimum, now: Date = Date(), quiet: TimeInterval = 600,
                            depth limit: Int = maximumDepth, open: (String) -> Bool? = Compression.openFile) -> DedupScan {
        let root = BuildCaches.realRoot(folder)?.path ?? folder.path
        var bySize: [Int64: [String]] = [:]
        var linkedTo = Set<String>()
        var listed: Int64 = 0, looked = 0, tooDeep = 0, unreadable = 0, entries = 0
        var cut = false
        func walk(_ dir: String, _ depth: Int) {
            guard depth <= limit else { tooDeep += 1; return }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { unreadable += 1; return }
            for name in names.sorted() {
                entries += 1
                if entries > maximumEntries { cut = true; return }
                let path = dir + "/" + name
                guard let s = Compression.lstatOf(path) else { continue }
                switch s.st_mode & S_IFMT {
                case S_IFDIR: walk(path, depth + 1)
                case S_IFLNK:
                    // Where the link leads, as a real path, so a file it names, or any file in a folder it names, is kept.
                    if let target = realpath(path, nil) { linkedTo.insert(String(cString: target)); free(target) }
                case S_IFREG where Int64(s.st_size) >= minimum:
                    listed += Int64(s.st_size); looked += 1
                    bySize[Int64(s.st_size), default: []].append(path)
                default: break
                }
                if cut { return }
            }
        }
        walk(root, 0)
        // A folder not read may hold a link to any copy: none is then ready, each is for review only.
        let linksKnown = tooDeep == 0 && unreadable == 0 && !cut
        var groups: [DedupGroup] = []
        var changedCount = 0
        for (size, paths) in bySize.sorted(by: { $0.key > $1.key }) where paths.count > 1 {
            var byHash: [String: [(String, String)]] = [:]
            for p in paths {
                guard let before = Compression.identity(p), let digest = Compression.sha256(p) else { continue }
                // Read twice the same: a file that changed while it was hashed is left out.
                if Compression.identity(p) == before { byHash[digest, default: []].append((p, before)) } else { changedCount += 1 }
            }
            for (digest, members) in byHash.sorted(by: { $0.key < $1.key }) where members.count > 1 {
                var files: [DedupFile] = []
                var keeper: (path: String, stat: stat, xattrs: [String: Data]?)?
                for (p, id) in members {
                    guard let s = Compression.lstatOf(p) else { continue }
                    let alone = Compression.privateSize(p)
                    var why: [DedupFile.Reason] = []
                    if access(p, R_OK) != 0 { why.append(.unreadable) }
                    if s.st_nlink > 1 { why.append(.hardLinked) }
                    if let a = alone { if a < Int64(s.st_blocks) * 512 { why.append(.sharedBlocks) } } else { why.append(.sharedBlocks) }
                    if referenced(p, by: linkedTo) { why.append(.referenced) }
                    if now.timeIntervalSince1970 - Double(s.st_mtimespec.tv_sec) < quiet { why.append(.recentlyChanged) }
                    if recoveryCopy(p) { why.append(.recoveryCopy) }
                    if environment(p, root: root) { why.append(.environment) }
                    if modelFolder(p) { why.append(.modelFolder) }
                    if !linksKnown { why.append(.linksUnknown) }
                    let file = { (status: DedupFile.Status) in
                        DedupFile(path: p, size: size, allocated: Int64(s.st_blocks) * 512, alone: alone, status: status, identity: id,
                                  stamp: stamp(s))
                    }
                    // The first file every other one can lean on stays as it is.
                    guard let k = keeper else {
                        if !why.contains(.unreadable) {
                            keeper = (p, s, Compression.xattrs(p))
                            files.append(file(.keeper))
                        } else { files.append(file(.keep(why))) }
                        continue
                    }
                    if s.st_dev != k.stat.st_dev { why.append(.otherVolume) }
                    if s.st_mode != k.stat.st_mode || s.st_uid != k.stat.st_uid || s.st_gid != k.stat.st_gid
                        || s.st_flags != k.stat.st_flags || Compression.xattrs(p) != k.xattrs { why.append(.metadataDiffers) }
                    if why.isEmpty {
                        switch open(p) { case true?: why.append(.openFile); case nil: why.append(.unreadable); default: break }
                    }
                    files.append(file(why.isEmpty ? .ready : .keep(why)))
                }
                if files.count > 1 { groups.append(DedupGroup(sha256: digest, size: size, files: files)) }
            }
        }
        return DedupScan(groups: groups, listed: listed, looked: looked, seen: now, root: root, tooDeep: tooDeep,
                         unreadable: unreadable, cut: cut, changed: changedCount)
    }

    /// In the Trash, or a copy this app or a tool keeps on purpose.
    static func recoveryCopy(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        // In the Trash, or anywhere inside a folder this app or a tool keeps for recovery.
        if parts.contains(where: { $0 == ".Trash" || $0 == ".Trashes" || $0.hasPrefix(".maclounge-") || $0.hasSuffix(".backup") }) { return true }
        let name = (path as NSString).lastPathComponent
        return [".bak", ".orig", ".backup"].contains { name.hasSuffix($0) }
    }

    public enum Held: Error, Equatable { case expired, alreadyUsed }

    /// Replaces each approved file with an APFS clone of its keeper. The keeper and the file must still be the ones
    /// shown, the file must still pass every reason to keep it, and the clone must match the file's content,
    /// permissions, owner, time and extended attributes before it takes the file's place in one swap. The replaced
    /// file goes to the Trash; until it is emptied nothing is freed. Any doubt leaves every version where it is named.
    public static func apply(_ approval: DedupApproval, now: Date, spent: SpentApprovals = spentStandard, quiet: TimeInterval = 600,
                             open: (String) -> Bool? = Compression.openFile, mover: Compression.Mover = Compression.trash,
                             swap: (String, String) -> Bool = { renamex_np($0, $1, UInt32(RENAME_SWAP)) == 0 })
        -> Result<DedupReceipt, Held> {
        guard approval.valid(at: now) else { return .failure(.expired) }
        guard spent.spend(approval.id) else { return .failure(.alreadyUsed) }
        var done: [DedupReceipt.Done] = [], left: [CompressionReceipt.Left] = []
        func node(_ p: String) -> ino_t? { Compression.lstatOf(p)?.st_ino }
        func content(_ p: String) -> String? { Compression.lstatOf(p) == nil ? nil : Compression.sha256(p) }
        for item in approval.items {
            let path = item.path
            func skip(_ why: String) { left.append(.init(path: path, why: why)) }
            guard Compression.identity(item.keeper) == item.keeperIdentity,
                  Compression.lstatOf(item.keeper).map(stamp) == item.keeperStamp else { skip("the file it matches changed"); continue }
            // Links as they are now, read again for each copy (names only): one added since the scan, even by this run's
            // own earlier moves, keeps what it points at. Folders that cannot be read leave every copy as it is.
            if !approval.root.isEmpty {
                let now = links(under: approval.root)
                guard now.complete else { skip("some folders could not be read for links"); continue }
                guard !referenced(path, by: now.targets) else { skip("a link now points at it"); continue }
            }
            guard Compression.identity(path) == item.identity, let s = Compression.lstatOf(path), let k = Compression.lstatOf(item.keeper),
                  stamp(s) == item.stamp, !recoveryCopy(path), !environment(path), !modelFolder(path),
                  s.st_nlink == 1, s.st_dev == k.st_dev,
                  now.timeIntervalSince1970 - Double(s.st_mtimespec.tv_sec) >= quiet,
                  let alone = Compression.privateSize(path), alone >= Int64(s.st_blocks) * 512,
                  open(path) == false else { skip("changed"); continue }
            guard let f = Compression.facts(path), f.sha256 == item.sha256 else { skip("changed"); continue }
            let originalNode = s.st_ino
            let clone = (path as NSString).deletingLastPathComponent + "/.maclounge-clone-" + UUID().uuidString
            guard clonefile(item.keeper, clone, UInt32(CLONE_NOFOLLOW)) == 0 else { skip("clone failed"); continue }
            guard let cloneNode = node(clone) else { skip("clone failed"); continue }
            // The clone carries the keeper's metadata; give it the file's own time, then check everything.
            var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), s.st_mtimespec]
            _ = utimensat(AT_FDCWD, clone, &times, AT_SYMLINK_NOFOLLOW)
            _ = chmod(clone, s.st_mode & 0o7777)
            // The file's own flags (hidden and the like), not the keeper's.
            _ = lchflags(clone, s.st_flags)
            /// Removes this run's clone only when it is that file and the file is whole in place.
            func discard() -> Bool {
                guard node(clone) == cloneNode, content(clone) == f.sha256, content(path) == f.sha256 else { return false }
                return unlink(clone) == 0
            }
            func settle(_ why: String, newer: Bool = false) {
                if discard() || Compression.lstatOf(clone) == nil { skip(why); return }
                let here = content(path), there = content(clone)
                if here == f.sha256 { left.append(.init(path: path, why: why, changedAt: clone)) }
                else if there == f.sha256 {
                    left.append(.init(path: path, why: why, originalAt: clone, newerInPlace: newer, changedAt: newer ? nil : path))
                } else { left.append(.init(path: path, why: why, changedAt: clone)) }
            }
            guard let made = Compression.facts(clone), Compression.mismatch(f, made) == nil,
                  Compression.lstatOf(clone)?.st_flags == s.st_flags else { settle("clone differs"); continue }
            guard Compression.identity(path) == item.identity, let s2 = Compression.lstatOf(path), stamp(s2) == item.stamp,
                  s2.st_nlink == 1, open(path) == false,
                  // Last, after the last open check: settings or an environment marker that appeared meanwhile, even
                  // while the checks above ran, keep it. Only this file's folder and the folders above it are looked at.
                  !modelFolder(path), !environment(path), !recoveryCopy(path) else {
                settle("changed before the swap; left as it was"); continue
            }
            guard swap(clone, path) else { settle("swap failed"); continue }
            // `path` should now hold the clone and `clone` the file it replaced.
            if node(clone) != originalNode || node(path) != cloneNode {
                if node(path) == cloneNode, swap(clone, path) {}
                settle("saved by another app meanwhile; the new save is in place", newer: true)
                continue
            }
            if content(clone) != f.sha256 {
                if node(path) == cloneNode, node(clone) == originalNode, swap(clone, path) {}
                settle("written by another app meanwhile; the new content is in place", newer: true)
                continue
            }
            guard let placed = Compression.facts(path), Compression.mismatch(f, placed) == nil, Compression.lstatOf(path)?.st_flags == s.st_flags,
                  Compression.lstatOf(clone)?.st_nlink == 1 else {
                if node(path) == cloneNode, node(clone) == originalNode, swap(clone, path) { settle("check after swap") }
                else { settle("check after swap; could not put the original back") }
                continue
            }
            do {
                let away = try mover(URL(fileURLWithPath: clone))
                done.append(.init(path: path, keeper: item.keeper, aloneBefore: alone, aloneAfter: Compression.privateSize(path),
                                  original: away.path))
            } catch {
                if node(path) == cloneNode, node(clone) == originalNode, swap(clone, path) { settle("could not move to the Trash; left as it was") }
                else { settle("could not move to the Trash; the original is kept") }
            }
        }
        return .success(DedupReceipt(done: done, left: left))
    }

    public static var spentStandard: SpentApprovals {
        if let path = ProcessInfo.processInfo.environment["MACLOUNGE_DEDUP_APPROVALS"], !path.isEmpty {
            return SpentApprovals(url: URL(fileURLWithPath: path))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SpentApprovals(url: support.appendingPathComponent("MacLounge/dedup-approvals.json"))
    }
}
