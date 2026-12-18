import Foundation
import XCTest
@testable import MacFreeSpace

final class VMDiskTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("vm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    /// A sparse disk: `logical` bytes as the guest sees it, `written` of them on the host.
    @discardableResult private func disk(_ path: String, logical: Int64, written: Int = 1 << 20) throws -> URL {
        let u = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: u.path, contents: nil)
        let h = try FileHandle(forWritingTo: u)
        try h.write(contentsOf: Data(repeating: 7, count: written))
        try h.truncate(atOffset: UInt64(logical))
        try h.close()
        return u
    }

    func testEachToolsDiskIsFoundWhereItKeepsIt() throws {
        let gb: Int64 = 1_000_000_000
        try disk(".tart/vms/qa/disk.img", logical: 50 * gb)
        try disk(".lima/default/diffdisk", logical: 100 * gb)
        try disk(".colima/_lima/colima/diffdisk", logical: 60 * gb)
        try disk("Library/Containers/com.utmapp.UTM/Data/Documents/Linux.utm/Data/disk-0.qcow2", logical: 20 * gb)
        // Docker Desktop keeps its disk where its settings say, here on another folder.
        let data = home.appendingPathComponent("elsewhere/DockerDesktop")
        try disk("elsewhere/DockerDesktop/Docker.raw", logical: 64 * gb, written: 3 << 20)
        let settings = home.appendingPathComponent("Library/Group Containers/group.com.docker/settings-store.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["DataFolder": data.path]).write(to: settings)
        // A link where a disk should be is not read.
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".tart/vms/linked"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".tart/vms/linked/disk.img"),
                                                   withDestinationURL: home.appendingPathComponent(".lima/default/diffdisk"))

        let found = VMDisks.known(home: home)
        XCTAssertEqual(found.map { "\($0.tool.rawValue):\($0.name)" },
                       ["docker:Docker Desktop", "tart:qa", "lima:default", "lima:colima", "utm:Linux"])
        let docker = try XCTUnwrap(found.first)
        XCTAssertEqual(docker.logical, 64 * gb)
        XCTAssertLessThan(docker.allocated, 64 << 20, "a sparse disk takes only what was written")
        XCTAssertGreaterThanOrEqual(docker.allocated, 3 << 20)
        XCTAssertLessThan(try XCTUnwrap(docker.filled), 0.01)

        // In a chosen folder, large disk images count, small ones and other files do not.
        try disk("chosen/vm/big.vmdk", logical: 2 * gb)
        try disk("chosen/vm/small.img", logical: 10_000_000)
        try disk("chosen/vm/notes.txt", logical: 3 * gb)
        XCTAssertEqual(VMDisks.find(in: home.appendingPathComponent("chosen")).map(\.name), ["big.vmdk"])
    }

    /// A runner standing in for lsof and docker: which program holds the disk, where the Docker CLI points, and what
    /// Docker lists. Every command asked is recorded.
    private final class Fake {
        var holder = "com.docker.krun"
        var endpoint = "unix:///Users/someone/.docker/run/docker.sock"
        var images: String? = "sha256:b\nsha256:a\nsha256:a\n"
        var containers: String? = "c1\n"
        var asked: [[String]] = []
        lazy var run: GuestCheck.Runner = { [unowned self] tool, args in
            asked.append([tool] + args)
            if tool.hasSuffix("lsof") { return holder.isEmpty ? (1, "") : (0, "p4242\nc\(holder)\n") }
            switch args.dropFirst(args.count > 2 && args[1] == "-H" ? 3 : 1).first {
            case "context": return (0, endpoint + "\n")
            case "image": return images.map { (0, $0) } ?? (1, "Error response from daemon: input/output error")
            case "ps": return containers.map { (0, $0) } ?? (1, "error")
            case "system": return (0, "Images\t5.2GB\t3.1GB (59%)\nBuild Cache\t1.1GB\t1.1GB\n")
            default: return (1, "")
            }
        }
        var dockerAsked: Bool { asked.contains { $0.count > 2 && $0[1] == "docker" && $0[2] != "context" } }
    }

    func testSnapshotsOnlyReadAndCompareWhatTheGuestKept() throws {
        let raw = try disk("d/Docker.raw", logical: 8_000_000_000)
        let vm = VMDisk(tool: .docker, name: "Docker Desktop", path: raw.path, logical: 8_000_000_000,
                        allocated: 0, identity: try XCTUnwrap(VMDisks.read(raw, tool: .docker, name: "x")).identity)
        let fake = Fake()
        let socket = "/Users/someone/.docker/run/docker.sock"
        var desktop = GuestCheck.Desktop(socket: socket, disk: raw.path)
        var socketThere = true
        func snap(_ d: VMDisk) -> GuestSnapshot {
            GuestCheck.snapshot(d, runner: fake.run, desktop: desktop, socketCheck: { $0 == socket && socketThere })
        }
        let before = snap(vm)
        XCTAssertEqual(before.running, true)
        XCTAssertEqual(before.openBy, ["com.docker.krun"])
        XCTAssertEqual(before.images, ["sha256:a", "sha256:b"])
        XCTAssertEqual(before.containers, ["c1"])
        XCTAssertEqual(before.usage?.first, ["Images", "5.2GB", "3.1GB (59%)"])
        // Nothing asked can change the guest, and every Docker read is pinned to Docker Desktop's own socket.
        let allowed: Set<String> = ["image ls -a -q --no-trunc", "ps -a -q --no-trunc"]
        for a in fake.asked where !a[0].hasSuffix("lsof") {
            if a[2] == "context" { XCTAssertEqual(a.dropFirst(2).prefix(2), ["context", "inspect"]); continue }
            XCTAssertEqual(Array(a[2...3]), ["-H", "unix://" + socket], a.joined(separator: " "))
            let words = a.dropFirst(4).joined(separator: " ")
            XCTAssertTrue(allowed.contains(words) || words.hasPrefix("system df --format"), words)
        }

        // The person cleans the build cache in the guest: same images, containers and power; the disk shrank.
        let h = try FileHandle(forWritingTo: raw)
        try h.truncate(atOffset: 0)
        try h.truncate(atOffset: 8_000_000_000)
        try h.close()
        let kept = GuestCheck.compare(before, snap(vm))
        XCTAssertEqual(kept.verdict, .kept)
        XCTAssertLessThan(try XCTUnwrap(kept.allocatedChange), 0)
        XCTAssertNotNil(kept.freeChange, "same disk, same volume")

        // Docker on but unable to list: unknown, never kept.
        fake.images = nil
        let unread = snap(vm)
        XCTAssertTrue(unread.listsFailed)
        XCTAssertEqual(GuestCheck.compare(before, unread).verdict, .unknown)
        fake.images = "sha256:a\n"
        XCTAssertEqual(GuestCheck.compare(before, snap(vm)).verdict, .changed, "an image gone")
        fake.images = "sha256:a\nsha256:b\n"

        // A closed Docker is not asked and its cleanup is not called kept.
        fake.holder = ""
        fake.asked = []
        let closed = snap(vm)
        XCTAssertEqual(closed.running, false)
        XCTAssertFalse(fake.dockerAsked)
        XCTAssertEqual(GuestCheck.compare(closed, snap(vm)).verdict, .unknown)
        XCTAssertEqual(GuestCheck.compare(before, closed).verdict, .changed, "left off")

        // Held open by something that is not the machine (qemu-img only reads disk files), alone or beside it:
        // power not claimed, nothing asked.
        for holders in ["rsync", "qemu-img", "com.docker.krun\ncqemu-img"] {
            fake.holder = holders
            fake.asked = []
            let other = snap(vm)
            XCTAssertNil(other.running, holders)
            XCTAssertFalse(fake.dockerAsked, holders)
            XCTAssertEqual(GuestCheck.compare(other, snap(vm)).verdict, .unknown, holders)
        }
        fake.holder = "com.docker.krun"

        // The Docker CLI pointed anywhere but exactly this person's Desktop socket, the socket missing, or a disk that
        // is not Docker Desktop's own: nothing asked, never kept.
        for endpoint in ["unix:///var/run/docker.sock", "unix:///Users/other/.docker/run/docker.sock",
                         "unix://" + socket + ".old", "ssh://demo@example.invalid" + socket, "tcp://127.0.0.1:2375"] {
            fake.endpoint = endpoint
            fake.asked = []
            let s = snap(vm)
            XCTAssertNil(s.images, endpoint)
            XCTAssertFalse(fake.dockerAsked, endpoint)
            XCTAssertEqual(GuestCheck.compare(s, snap(vm)).verdict, .unknown, endpoint)
        }
        fake.endpoint = "unix://" + socket
        socketThere = false
        fake.asked = []
        XCTAssertNil(snap(vm).images)
        XCTAssertFalse(fake.dockerAsked, "no socket of this person's")
        socketThere = true
        desktop = GuestCheck.Desktop(socket: socket, disk: "/Users/someone/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
        fake.asked = []
        XCTAssertNil(snap(vm).images)
        XCTAssertFalse(fake.dockerAsked, "a copy of Docker.raw elsewhere is not the disk Docker Desktop runs")
        desktop = GuestCheck.Desktop(socket: socket, disk: raw.path)

        // An owner not known is measured only: never kept, never asked.
        let unknown = VMDisk(tool: .unknown, name: "Docker.raw", path: raw.path, logical: 0, allocated: 0, identity: vm.identity)
        fake.asked = []
        let u1 = snap(unknown), u2 = snap(unknown)
        XCTAssertNil(u1.running)
        XCTAssertFalse(fake.dockerAsked)
        XCTAssertEqual(GuestCheck.compare(u1, u2).verdict, .unknown)

        // Another file in the disk's place after it was chosen, even before the first record: not read, not asked,
        // never kept; the screen asks to find it again.
        try FileManager.default.removeItem(at: raw)
        try disk("d/Docker.raw", logical: 8_000_000_000)
        fake.asked = []
        let swapped = snap(vm)
        XCTAssertTrue(swapped.replaced)
        XCTAssertNil(swapped.disk)
        XCTAssertFalse(fake.dockerAsked)
        XCTAssertEqual(GuestCheck.compare(swapped, snap(vm)).verdict, .unknown)
        let replaced = GuestCheck.compare(before, snap(vm))
        XCTAssertEqual(replaced.verdict, .unknown)
        XCTAssertNil(replaced.allocatedChange)
        XCTAssertNil(replaced.freeChange)
        try FileManager.default.removeItem(at: raw)
        XCTAssertNil(snap(vm).disk, "no disk, no answer")
    }

    /// Newer Lima keeps a disk named just "disk" beside lima.yaml; without lima.yaml such a file is not a disk.
    func testLimaDiskBesideItsSettingsIsFoundAndElsewhereIgnored() throws {
        try disk(".lima/qa/disk", logical: 34_359_738_368)
        try Data("vmType: vz\n".utf8).write(to: home.appendingPathComponent(".lima/qa/lima.yaml"))
        try disk(".lima/stray/disk", logical: 34_359_738_368)
        let known = VMDisks.known(home: home)
        XCTAssertEqual(known.filter { $0.tool == .lima }.map(\.name), ["qa"])
        // Chosen by hand: measured, owner unknown, named after its machine folder.
        let found = VMDisks.find(in: home.appendingPathComponent(".lima"))
        XCTAssertEqual(found.map(\.name), ["qa"])
        XCTAssertEqual(found.map(\.tool), [.unknown])
        // A link named lima.yaml does not count.
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".lima/stray/lima.yaml"),
                                                   withDestinationURL: home.appendingPathComponent(".lima/qa/lima.yaml"))
        XCTAssertEqual(VMDisks.known(home: home).filter { $0.tool == .lima }.map(\.name), ["qa"])
    }

    func testOwnersComeOnlyFromTheirOwnPlaces() throws {
        try disk("outside/disk.img", logical: 2_000_000_000)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".tart/vms"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".tart/vms/synthetic"),
                                                   withDestinationURL: home.appendingPathComponent("outside"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".lima"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".lima/qa"), withDestinationURL: home.appendingPathComponent("outside"))
        XCTAssertEqual(VMDisks.known(home: home), [], "a link on the way leads somewhere else")
        try disk("backup/Docker.raw", logical: 2_000_000_000)
        let found = VMDisks.find(in: home.appendingPathComponent("backup"))
        XCTAssertEqual(found.map(\.tool), [.unknown], "a name does not make it Docker's")
    }

    /// The real lsof names who holds a disk: here a child this test starts, which ends by itself. Being held by a
    /// program that is not the owner's says nothing about power.
    func testRealLsofNamesWhoHoldsTheDisk() throws {
        let raw = try disk("real/disk.img", logical: 2_000_000_000)
        let vm = try XCTUnwrap(VMDisks.read(raw, tool: .tart, name: "real"))
        let idle = GuestCheck.snapshot(vm)
        XCTAssertEqual(idle.openBy, [])
        XCTAssertEqual(idle.running, false)
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/bin/sh")
        holder.arguments = ["-c", "exec 3<\"$0\"; sleep 20", raw.path]
        try holder.run()
        Thread.sleep(forTimeInterval: 0.5)
        let held = GuestCheck.snapshot(vm)
        XCTAssertFalse(held.openBy?.isEmpty ?? true)
        XCTAssertNil(held.running, "held, but not by Tart")
        XCTAssertNotNil(held.free)
        XCTAssertNil(held.images, "only Docker is asked about images")
        holder.waitUntilExit()
        XCTAssertEqual(GuestCheck.snapshot(vm).openBy, [])
    }
}
