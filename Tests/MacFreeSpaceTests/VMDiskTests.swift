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

    func testSnapshotsOnlyReadAndCompareWhatTheGuestKept() throws {
        let raw = try disk("d/Docker.raw", logical: 8_000_000_000)
        let vm = try XCTUnwrap(VMDisks.read(raw, tool: .docker, name: "Docker Desktop"))
        var asked: [[String]] = []
        var images = "sha256:b\nsha256:a\nsha256:a\n", open = "4242\n"
        let runner: GuestCheck.Runner = { tool, args in
            asked.append([tool] + args)
            if tool.hasSuffix("lsof") { return (open.isEmpty ? 1 : 0, open) }
            switch args.dropFirst().first {
            case "image": return (0, images)
            case "ps": return (0, "c1\n")
            case "system": return (0, "Images\t5.2GB\t3.1GB (59%)\nBuild Cache\t1.1GB\t1.1GB\n")
            default: return (1, "")
            }
        }
        let before = GuestCheck.snapshot(vm, runner: runner)
        XCTAssertEqual(before.running, true)
        XCTAssertEqual(before.images, ["sha256:a", "sha256:b"])
        XCTAssertEqual(before.containers, ["c1"])
        XCTAssertEqual(before.usage?.first, ["Images", "5.2GB", "3.1GB (59%)"])
        // Nothing asked can change the guest: only lsof and docker's listing commands.
        let allowed: Set<String> = ["image ls -a -q --no-trunc", "ps -a -q --no-trunc"]
        for a in asked where !a[0].hasSuffix("lsof") {
            let words = a.dropFirst(2).joined(separator: " ")
            XCTAssertTrue(allowed.contains(words) || words.hasPrefix("system df --format"), words)
        }

        // The person cleans the build cache in the guest: same images, containers and power; the disk shrank.
        let h = try FileHandle(forWritingTo: raw)
        try h.truncate(atOffset: 0)
        try h.truncate(atOffset: 8_000_000_000)
        try h.close()
        let after = GuestCheck.snapshot(vm, runner: runner)
        let kept = GuestCheck.compare(before, after)
        XCTAssertEqual(kept.images, .same)
        XCTAssertEqual(kept.containers, .same)
        XCTAssertEqual(kept.power, .same)
        XCTAssertTrue(kept.sameDisk)
        XCTAssertTrue(kept.kept)
        XCTAssertLessThan(try XCTUnwrap(kept.allocatedChange), 0)

        // Docker running but unable to list its images (as when its store reports read errors): not a kept cleanup.
        images = "<fail>"
        let unread = GuestCheck.compare(before, GuestCheck.snapshot(vm, runner: { tool, args in
            images == "<fail>" && args.dropFirst().first == "image" ? (1, "Error response from daemon: input/output error") : runner(tool, args)
        }))
        XCTAssertEqual(unread.images, .unknown)
        XCTAssertFalse(unread.kept)
        images = "sha256:b\nsha256:a\n"
        // An image gone, the machine left off, or another file in the disk's place: not a kept cleanup.
        images = "sha256:a\n"
        XCTAssertEqual(GuestCheck.compare(before, GuestCheck.snapshot(vm, runner: runner)).images, .different)
        images = "sha256:a\nsha256:b\n"
        open = ""
        let off = GuestCheck.compare(before, GuestCheck.snapshot(vm, runner: runner))
        XCTAssertEqual(off.power, .different)
        XCTAssertEqual(off.images, .unknown, "a stopped Docker is not asked")
        XCTAssertFalse(off.kept)
        open = "4242\n"
        try FileManager.default.removeItem(at: raw)
        try disk("d/Docker.raw", logical: 8_000_000_000)
        let replaced = GuestCheck.compare(before, GuestCheck.snapshot(vm, runner: runner))
        XCTAssertFalse(replaced.sameDisk)
        XCTAssertNil(replaced.allocatedChange)
        XCTAssertFalse(replaced.kept)
        try FileManager.default.removeItem(at: raw)
        XCTAssertNil(GuestCheck.snapshot(vm, runner: runner).running, "no disk, no answer")
    }

    /// The real lsof tells an open disk: held open by a child this test starts, which ends by itself.
    func testRealLsofTellsWhetherTheDiskIsOpen() throws {
        let raw = try disk("real/disk.img", logical: 2_000_000_000)
        let vm = try XCTUnwrap(VMDisks.read(raw, tool: .unknown, name: "disk.img"))
        XCTAssertEqual(GuestCheck.snapshot(vm).running, false)
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/bin/sh")
        holder.arguments = ["-c", "exec 3<\"$0\"; sleep 20", raw.path]
        try holder.run()
        Thread.sleep(forTimeInterval: 0.5)
        let on = GuestCheck.snapshot(vm)
        XCTAssertEqual(on.running, true)
        XCTAssertNotNil(on.free)
        XCTAssertNil(on.images, "only Docker is asked about images")
        holder.waitUntilExit()
        XCTAssertEqual(GuestCheck.snapshot(vm).running, false)
    }
}
