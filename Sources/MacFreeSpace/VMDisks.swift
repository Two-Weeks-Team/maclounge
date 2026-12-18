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
        let realHome = BuildCaches.realRoot(home)?.path ?? home.path
        // Only real folders under the home folder: a link on the way would lead to some other disk.
        func children(_ url: URL) -> [URL] {
            let base = url.path.hasPrefix(realHome + "/") ? url : URL(fileURLWithPath: realHome + url.path.dropFirst(home.path.count))
            return ((try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? [])
                .filter { BuildCaches.inside($0.path, root: realHome, last: false) }
                .sorted { $0.path < $1.path }
        }
        func owned(_ disk: VMDisk?) -> VMDisk? {
            guard let disk, BuildCaches.inside(disk.path, root: realHome, last: false) else { return nil }
            return disk
        }
        // Docker Desktop
        var dockerFolders = [URL(fileURLWithPath: realHome).appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data")]
        let settings = home.appendingPathComponent("Library/Group Containers/group.com.docker/settings-store.json")
        if let data = try? Data(contentsOf: settings),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let folder = json["DataFolder"] as? String, !folder.isEmpty {
            dockerFolders.insert(URL(fileURLWithPath: folder), at: 0)
        }
        for (i, folder) in dockerFolders.enumerated() {
            let d = read(folder.appendingPathComponent("Docker.raw"), tool: .docker, name: "Docker Desktop")
            // The folder Docker's settings name is Docker's choice; the default one must be a real folder in the home.
            if let d = i == dockerFolders.count - 1 ? owned(d) : d { out.append(d); break }
        }
        // Tart: ~/.tart/vms/<name>/disk.img
        for vm in children(home.appendingPathComponent(".tart/vms")) {
            if let d = owned(read(vm.appendingPathComponent("disk.img"), tool: .tart, name: vm.lastPathComponent)) { out.append(d) }
        }
        // Lima (and Colima, which runs Lima): <name>/diffdisk, or <name>/disk beside the machine's own lima.yaml.
        for base in [home.appendingPathComponent(".lima"), home.appendingPathComponent(".colima/_lima")] {
            for vm in children(base) where !vm.lastPathComponent.hasPrefix("_") {
                for file in limaDisks(vm) {
                    if let d = owned(read(file, tool: .lima, name: vm.lastPathComponent)) { out.append(d) }
                }
            }
        }
        // UTM: <name>.utm/Data/*.qcow2|.img
        let utm = home.appendingPathComponent("Library/Containers/com.utmapp.UTM/Data/Documents")
        for bundle in children(utm) where bundle.pathExtension == "utm" {
            for f in children(bundle.appendingPathComponent("Data")) where imageExtensions.contains(f.pathExtension.lowercased()) {
                if let d = owned(read(f, tool: .utm, name: bundle.deletingPathExtension().lastPathComponent)) { out.append(d) }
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
                let limaDisk = item.lastPathComponent == "disk" && limaFolder(url)
                guard imageExtensions.contains(item.pathExtension.lowercased()) || item.lastPathComponent == "diffdisk" || limaDisk,
                      Int64(st.st_size) >= minimum else { continue }
                // A name or place alone does not prove who owns a disk found here: only measured, owner unknown.
                if let d = read(item, tool: .unknown, name: name(for: item)) { out.append(d) }
            }
        }
        walk(folder, 0)
        return out
    }

    /// A Lima machine folder's disks: diffdisk, and a file named disk only where the folder holds the machine's
    /// lima.yaml as a regular file. A file called disk anywhere else is just a file.
    static func limaDisks(_ folder: URL) -> [URL] {
        var out = [folder.appendingPathComponent("diffdisk")]
        if limaFolder(folder) { out.append(folder.appendingPathComponent("disk")) }
        return out
    }

    static func limaFolder(_ folder: URL) -> Bool {
        var st = stat()
        return lstat(folder.appendingPathComponent("lima.yaml").path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    static func name(for url: URL) -> String {
        let parent = url.deletingLastPathComponent()
        if parent.lastPathComponent == "Data", parent.deletingLastPathComponent().pathExtension == "utm" {
            return parent.deletingLastPathComponent().deletingPathExtension().lastPathComponent
        }
        if ["disk.img", "diffdisk"].contains(url.lastPathComponent)
            || (url.lastPathComponent == "disk" && limaFolder(parent)) { return parent.lastPathComponent }
        return url.lastPathComponent
    }
}

/// What a guest looked like at one moment, for comparing before and after the person cleans inside it.
public struct GuestSnapshot: Codable, Equatable, Sendable {
    public let taken: Date
    public let disk: VMDisk?
    /// The machine is on: its disk is held open by the owning tool's own process. Nil when that could not be shown;
    /// a disk opened by something else says nothing about power.
    public let running: Bool?
    /// The programs holding the disk open, as lsof names them.
    public let openBy: [String]?
    /// Docker only, asked only when this disk is shown to be the one the local Docker CLI talks to.
    public let images: [String]?
    public let containers: [String]?
    /// Docker's own summary lines (type, size, reclaimable) as it prints them.
    public let usage: [[String]]?
    /// Docker was asked and did not answer.
    public let listsFailed: Bool
    /// Free bytes on the volume holding the disk, and which volume it is.
    public let free: Int64?
    public let volume: String?
    /// The file at the chosen place is no longer the disk that was chosen: find it again before comparing.
    public let replaced: Bool

    public init(taken: Date, disk: VMDisk?, running: Bool?, openBy: [String]? = nil, images: [String]?, containers: [String]?,
                usage: [[String]]?, listsFailed: Bool = false, free: Int64?, volume: String? = nil, replaced: Bool = false) {
        self.taken = taken; self.disk = disk; self.running = running; self.openBy = openBy; self.images = images
        self.containers = containers; self.usage = usage; self.listsFailed = listsFailed; self.free = free; self.volume = volume
        self.replaced = replaced
    }
}

public struct GuestComparison: Equatable, Sendable {
    public enum Same: Equatable, Sendable { case same, different, unknown }
    public enum Verdict: Equatable, Sendable { case kept, changed, unknown }

    public let images: Same
    public let containers: Same
    public let power: Same
    /// The same disk file was read both times.
    public let sameDisk: Bool
    /// Host bytes the disk takes, after minus before, on the same disk.
    public let allocatedChange: Int64?
    /// Free space on the disk's volume, after minus before, on the same volume. Other work there moves this too.
    public let freeChange: Int64?
    /// Both readings found the chosen disk where it was chosen.
    public let bothRead: Bool

    /// Kept only when shown: the same Docker disk, on both times, with the same images and containers read both
    /// times. Anything seen to differ is changed; everything else (a closed Docker, an owner not known, a guest the
    /// app cannot list) is unknown.
    public var verdict: Verdict {
        // A disk not read, or not the one chosen, says nothing either way.
        if !bothRead { return .unknown }
        if images == .different || containers == .different || power == .different || !sameDisk { return .changed }
        if images == .same && containers == .same && power == .same { return .kept }
        return .unknown
    }

    public var kept: Bool { verdict == .kept }
}

public enum GuestCheck {
    public typealias Runner = (_ tool: String, _ args: [String]) -> (Int32, String)

    public static let system: Runner = { tool, args in CacheActivity.run(tool, args, timeout: 30) }

    /// Programs that hold a tool's disk while its machine runs. Machines on Apple's Virtualization framework are
    /// held by its service (lsof cuts the name to com.apple.Virtualization.Virtua); the disk's place, read from the
    /// tool's own settings or folder, says whose machine it is.
    /// A name ending in * matches by its start; others match whole. qemu-img and other tools that only open a disk
    /// file are not machines.
    static let virtualization = "com.apple.Virtualization*"
    static let ownHolders: [VMDisk.Tool: [String]] = [
        .docker: [virtualization, "com.docker.*", "krun", "qemu-system-*"], .tart: [virtualization, "tart"],
        .lima: [virtualization, "limactl", "qemu-system-*"], .utm: [virtualization, "QEMULauncher", "qemu-system-*"],
    ]
    static func matches(_ name: String, _ pattern: String) -> Bool {
        pattern.hasSuffix("*") ? name.hasPrefix(pattern.dropLast()) : name == pattern
    }

    /// Docker Desktop's socket for the person using the Mac, and the disk Docker Desktop keeps for them.
    public struct Desktop: Equatable, Sendable {
        public let socket: String
        public let disk: String?
        public init(socket: String, disk: String?) { self.socket = socket; self.disk = disk }

        public static var current: Desktop {
            let home = BuildCaches.realRoot(FileManager.default.homeDirectoryForCurrentUser)?.path
                ?? FileManager.default.homeDirectoryForCurrentUser.path
            return Desktop(socket: home + "/.docker/run/docker.sock",
                           disk: VMDisks.known(home: URL(fileURLWithPath: home)).first { $0.tool == .docker }?.path)
        }
        /// "-H unix://…": every Docker command is pinned to this socket, whatever context is chosen meanwhile.
        public var host: [String] { ["-H", "unix://" + socket] }
    }

    /// A Unix socket owned by the person using the Mac.
    public static func ownSocket(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK && st.st_uid == getuid()
    }

    /// Reads the guest without changing it. Nothing here starts, stops or prunes anything; Docker is asked only for
    /// its Docker Desktop disk, held open by Docker's own process, while the Docker CLI points at Docker Desktop.
    public static func snapshot(_ disk: VMDisk?, now: Date = Date(), runner: Runner = system, desktop: Desktop = .current,
                                socketCheck: (String) -> Bool = ownSocket) -> GuestSnapshot {
        guard let disk, let current = VMDisks.read(URL(fileURLWithPath: disk.path), tool: disk.tool, name: disk.name) else {
            return GuestSnapshot(taken: now, disk: nil, running: nil, images: nil, containers: nil, usage: nil, free: nil)
        }
        // Another file now stands where the chosen disk was: nothing about it is compared.
        guard current.identity.split(separator: ":").prefix(2) == disk.identity.split(separator: ":").prefix(2) else {
            return GuestSnapshot(taken: now, disk: nil, running: nil, images: nil, containers: nil, usage: nil, free: nil,
                                 replaced: true)
        }
        let (code, out) = runner("/usr/sbin/lsof", ["-F", "c", disk.path])
        var openBy: [String]?
        if code == 0 || code == 1 {
            openBy = out.split(separator: "\n").filter { $0.hasPrefix("c") }.map { String($0.dropFirst()) }
        }
        var running: Bool?
        if let openBy, let own = ownHolders[disk.tool] {
            // On only when every holder is the tool's own machine; anything else holding it leaves power unknown.
            if openBy.isEmpty { running = false }
            else if openBy.allSatisfy({ name in own.contains { matches(name, $0) } }) { running = true }
        }
        var images: [String]?, containers: [String]?, usage: [[String]]?, failed = false
        // Docker is asked only about Docker Desktop's own disk for this person, on, through its own socket, which the
        // Docker CLI's current context also names (so steps typed by hand reach the same Docker).
        if disk.tool == .docker, running == true, disk.path == desktop.disk, socketCheck(desktop.socket),
           talksTo(desktop, runner) {
            func ids(_ args: [String]) -> [String]? {
                let (c, o) = runner("/usr/bin/env", ["docker"] + desktop.host + args)
                guard c == 0 else { return nil }
                return Array(Set(o.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
            }
            images = ids(["image", "ls", "-a", "-q", "--no-trunc"])
            containers = ids(["ps", "-a", "-q", "--no-trunc"])
            let (c, o) = runner("/usr/bin/env", ["docker"] + desktop.host + ["system", "df", "--format", "{{.Type}}\t{{.Size}}\t{{.Reclaimable}}"])
            if c == 0 { usage = o.split(separator: "\n").map { $0.split(separator: "\t").map(String.init) } }
            failed = images == nil || containers == nil
        }
        var fs = statfs()
        let ok = statfs(disk.path, &fs) == 0
        let volume = ok ? withUnsafeBytes(of: fs.f_fsid) { Data($0).map { String(format: "%02x", $0) }.joined() } : nil
        return GuestSnapshot(taken: now, disk: current, running: running, openBy: openBy, images: images, containers: containers,
                             usage: usage, listsFailed: failed, free: ok ? Int64(fs.f_bavail) * Int64(fs.f_bsize) : nil,
                             volume: volume)
    }

    /// The Docker CLI's current endpoint is exactly this person's Docker Desktop socket.
    static func talksTo(_ desktop: Desktop, _ runner: Runner) -> Bool {
        let (c, o) = runner("/usr/bin/env", ["docker", "context", "inspect", "--format", "{{.Endpoints.docker.Host}}"])
        return c == 0 && o.trimmingCharacters(in: .whitespacesAndNewlines) == "unix://" + desktop.socket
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
        let sameVolume = sameDisk && before.volume != nil && before.volume == after.volume
        return GuestComparison(
            images: same(before.images, after.images), containers: same(before.containers, after.containers),
            power: same(before.running, after.running), sameDisk: sameDisk,
            allocatedChange: sameDisk ? after.disk!.allocated - before.disk!.allocated : nil,
            freeChange: sameVolume ? before.free.flatMap { b in after.free.map { $0 - b } } : nil,
            bothRead: before.disk != nil && after.disk != nil)
    }
}
