import Darwin
import Foundation

/// A virtual machine's disk on the host: which tool owns it, how large it says it is and how much of the host it
/// takes. The app never changes these files; cleaning inside a guest and handing space back are steps the person
/// takes with the owning tool, and the app only records the state before and after and measures the host.
public struct VMDisk: Codable, Equatable, Sendable {
    public enum Tool: String, Codable, Sendable { case docker, tart, lima, utm, unknown }

    public let tool: Tool
    /// The machine's name where the layout gives one; otherwise the file name.
    public let name: String
    public let path: String
    public let logical: Int64
    public let allocated: Int64
    /// The file's identity when read (device:inode:size:mtime), to tell a later reading of the same file.
    public let identity: String

    public init(tool: Tool, name: String, path: String, logical: Int64, allocated: Int64, identity: String) {
        self.tool = tool; self.name = name; self.path = path; self.logical = logical; self.allocated = allocated
        self.identity = identity
    }

    /// The share of the size the guest sees that the host holds; low for a sparse disk.
    public var filled: Double? { logical > 0 ? Double(allocated) / Double(logical) : nil }
}

public enum VMDisks {
    static let imageExtensions: Set<String> = ["raw", "img", "qcow2", "vdi", "vmdk", "asif", "hdd"]

    /// Reads one disk file without following links. Nil when it is not a regular file.
    public static func read(_ url: URL, tool: VMDisk.Tool, name: String) -> VMDisk? {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let identity = "\(st.st_dev):\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
        return VMDisk(tool: tool, name: name, path: url.path, logical: Int64(st.st_size),
                      allocated: Int64(st.st_blocks) * 512, identity: identity)
    }

    /// Disks in the places each tool keeps them under a home folder. Docker Desktop's data folder can be moved;
    /// it is read from Docker's own settings.
    public static func known(home: URL) -> [VMDisk] {
        let fm = FileManager.default
        var out: [VMDisk] = []
        func children(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
        }
        // Docker Desktop
        var dockerFolders = [home.appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data")]
        let settings = home.appendingPathComponent("Library/Group Containers/group.com.docker/settings-store.json")
        if let data = try? Data(contentsOf: settings),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let folder = json["DataFolder"] as? String, !folder.isEmpty {
            dockerFolders.insert(URL(fileURLWithPath: folder), at: 0)
        }
        for folder in dockerFolders {
            if let d = read(folder.appendingPathComponent("Docker.raw"), tool: .docker, name: "Docker Desktop") { out.append(d); break }
        }
        // Tart: ~/.tart/vms/<name>/disk.img
        for vm in children(home.appendingPathComponent(".tart/vms")) {
            if let d = read(vm.appendingPathComponent("disk.img"), tool: .tart, name: vm.lastPathComponent) { out.append(d) }
        }
        // Lima (and Colima, which runs Lima): <name>/diffdisk
        for base in [home.appendingPathComponent(".lima"), home.appendingPathComponent(".colima/_lima")] {
            for vm in children(base) where !vm.lastPathComponent.hasPrefix("_") {
                if let d = read(vm.appendingPathComponent("diffdisk"), tool: .lima, name: vm.lastPathComponent) { out.append(d) }
            }
        }
        // UTM: <name>.utm/Data/*.qcow2|.img
        let utm = home.appendingPathComponent("Library/Containers/com.utmapp.UTM/Data/Documents")
        for bundle in children(utm) where bundle.pathExtension == "utm" {
            for f in children(bundle.appendingPathComponent("Data")) where imageExtensions.contains(f.pathExtension.lowercased()) {
                if let d = read(f, tool: .utm, name: bundle.deletingPathExtension().lastPathComponent) { out.append(d) }
            }
        }
        return out
    }

    /// Disk images under a folder the person picks, four levels down, without following links. A file counts when
    /// it has a disk image extension and is at least `minimum` bytes as the guest sees it.
    public static func find(in folder: URL, minimum: Int64 = 1_000_000_000) -> [VMDisk] {
        var out: [VMDisk] = []
        func walk(_ url: URL, _ depth: Int) {
            guard depth <= 4, let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            else { return }
            for item in items.sorted(by: { $0.path < $1.path }) {
                var st = stat()
                guard lstat(item.path, &st) == 0 else { continue }
                if (st.st_mode & S_IFMT) == S_IFDIR { walk(item, depth + 1); continue }
                guard imageExtensions.contains(item.pathExtension.lowercased()) || item.lastPathComponent == "diffdisk",
                      Int64(st.st_size) >= minimum else { continue }
                if let d = read(item, tool: tool(for: item.path), name: name(for: item)) { out.append(d) }
            }
        }
        walk(folder, 0)
        return out
    }

    static func tool(for path: String) -> VMDisk.Tool {
        if path.hasSuffix("/Docker.raw") { return .docker }
        if path.contains("/.tart/vms/") { return .tart }
        if path.contains("/.lima/") || path.contains("/.colima/") { return .lima }
        if path.contains(".utm/Data/") { return .utm }
        return .unknown
    }

    static func name(for url: URL) -> String {
        let parent = url.deletingLastPathComponent()
        if parent.lastPathComponent == "Data", parent.deletingLastPathComponent().pathExtension == "utm" {
            return parent.deletingLastPathComponent().deletingPathExtension().lastPathComponent
        }
        if ["disk.img", "diffdisk"].contains(url.lastPathComponent) { return parent.lastPathComponent }
        return url.lastPathComponent
    }
}

/// What a guest looked like at one moment, for comparing before and after the person cleans inside it.
public struct GuestSnapshot: Codable, Equatable, Sendable {
    public let taken: Date
    public let disk: VMDisk?
    /// A process has the disk open: the machine is on. Nil when that could not be told.
    public let running: Bool?
    /// Docker only, read while the machine is on; nil when not read.
    public let images: [String]?
    public let containers: [String]?
    /// Docker's own summary lines (type, size, reclaimable) as it prints them.
    public let usage: [[String]]?
    /// Free bytes on the volume holding the disk.
    public let free: Int64?

    public init(taken: Date, disk: VMDisk?, running: Bool?, images: [String]?, containers: [String]?, usage: [[String]]?,
                free: Int64?) {
        self.taken = taken; self.disk = disk; self.running = running; self.images = images; self.containers = containers
        self.usage = usage; self.free = free
    }
}

public struct GuestComparison: Equatable, Sendable {
    public enum Same: Equatable, Sendable { case same, different, unknown }

    public let images: Same
    public let containers: Same
    public let power: Same
    /// The same disk file was read both times.
    public let sameDisk: Bool
    /// Host bytes the disk takes, after minus before.
    public let allocatedChange: Int64?
    /// Free space on its volume, after minus before. Other work on the volume moves this too.
    public let freeChange: Int64?

    /// Docker was on before, so its images and containers had to be read both times.
    public let listsNeeded: Bool

    /// Fit to call a cleanup good: same power state, measured on the same disk, and for a running Docker the same
    /// images and containers, read both times. A list Docker could not give is not taken as unchanged.
    public var kept: Bool {
        let lists = listsNeeded ? images == .same && containers == .same : images != .different && containers != .different
        return lists && power == .same && sameDisk
    }
}

public enum GuestCheck {
    public typealias Runner = (_ tool: String, _ args: [String]) -> (Int32, String)

    public static let system: Runner = { tool, args in CacheActivity.run(tool, args, timeout: 30) }

    /// Reads the guest without changing it: whether its disk is open, and for Docker while it runs, its image and
    /// container IDs and its own usage summary. Nothing here starts, stops or prunes anything.
    public static func snapshot(_ disk: VMDisk?, now: Date = Date(), runner: Runner = system) -> GuestSnapshot {
        guard let disk else { return GuestSnapshot(taken: now, disk: nil, running: nil, images: nil, containers: nil, usage: nil, free: nil) }
        let current = VMDisks.read(URL(fileURLWithPath: disk.path), tool: disk.tool, name: disk.name)
        let (code, out) = runner("/usr/sbin/lsof", ["-t", disk.path])
        let open: Bool? = !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? true : (code == 0 || code == 1) ? false : nil
        var images: [String]?, containers: [String]?, usage: [[String]]?
        if disk.tool == .docker, open == true {
            func ids(_ args: [String]) -> [String]? {
                let (c, o) = runner("/usr/bin/env", ["docker"] + args)
                guard c == 0 else { return nil }
                return o.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.sorted()
            }
            images = ids(["image", "ls", "-a", "-q", "--no-trunc"]).map { Array(Set($0)).sorted() }
            containers = ids(["ps", "-a", "-q", "--no-trunc"])
            let (c, o) = runner("/usr/bin/env", ["docker", "system", "df", "--format", "{{.Type}}\t{{.Size}}\t{{.Reclaimable}}"])
            if c == 0 { usage = o.split(separator: "\n").map { $0.split(separator: "\t").map(String.init) } }
        }
        var fs = statfs()
        let free: Int64? = statfs(disk.path, &fs) == 0 ? Int64(fs.f_bavail) * Int64(fs.f_bsize) : nil
        return GuestSnapshot(taken: now, disk: current, running: current == nil ? nil : open, images: images,
                             containers: containers, usage: usage, free: free)
    }

    public static func compare(_ before: GuestSnapshot, _ after: GuestSnapshot) -> GuestComparison {
        func same<T: Equatable>(_ a: T?, _ b: T?) -> GuestComparison.Same {
            guard let a, let b else { return .unknown }
            return a == b ? .same : .different
        }
        let sameDisk: Bool = {
            guard let a = before.disk, let b = after.disk, a.path == b.path else { return false }
            // The same file: same device and inode. Size and time may change as the guest works.
            return a.identity.split(separator: ":").prefix(2) == b.identity.split(separator: ":").prefix(2)
        }()
        return GuestComparison(
            images: same(before.images, after.images), containers: same(before.containers, after.containers),
            power: same(before.running, after.running), sameDisk: sameDisk,
            allocatedChange: sameDisk ? after.disk!.allocated - before.disk!.allocated : nil,
            freeChange: before.free.flatMap { b in after.free.map { $0 - b } },
            listsNeeded: before.disk?.tool == .docker && before.running == true)
    }
}
