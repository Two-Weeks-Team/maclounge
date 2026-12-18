import Darwin
import Foundation
import XCTest
@testable import MacFreeSpace

final class DedupTests: XCTestCase {
    private var root: URL!
    private var files: URL!
    private var shelf: URL!
    private let old = Date().addingTimeInterval(-86_400)
    private lazy var data = Data((0..<(3 << 20)).map { _ in UInt8.random(in: 0...255) })

    override func setUpWithError() throws {
        let temp = try XCTUnwrap(BuildCaches.realRoot(FileManager.default.temporaryDirectory))
        root = temp.appendingPathComponent("dedup-\(UUID().uuidString)")
        files = root.appendingPathComponent("models")
        shelf = root.appendingPathComponent("shelf")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// Written byte by byte (never cloned), with explicit permissions and an old time.
    @discardableResult private func file(_ name: String, _ bytes: Data? = nil, mode: Int = 0o644, date: Date? = nil) throws -> String {
        let u = files.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (bytes ?? data).write(to: u)
        try FileManager.default.setAttributes([.posixPermissions: mode, .modificationDate: date ?? old], ofItemAtPath: u.path)
        return u.path
    }
    private func spent() -> SpentApprovals { SpentApprovals(url: root.appendingPathComponent("spent-\(UUID().uuidString).json")) }
    private func mover() -> Compression.Mover {
        { [shelf] u in
            let to = shelf!.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: u, to: to)
            return to
        }
    }
    private func scan() -> DedupScan { Dedup.scan(files, minimum: 1 << 20, open: { _ in false }) }
    private func hidden() -> [String] {
        (FileManager.default.enumerator(atPath: files.path)?.allObjects as? [String] ?? []).filter {
            ($0 as NSString).lastPathComponent.hasPrefix(".maclounge-clone-")
        }
    }

    func testEachCopyIsKeptForItsReasonOrReady() throws {
        let a = try file("a/model.bin")
        let b = try file("b/model.bin")
        let linked = try file("c/model.bin")
        try FileManager.default.linkItem(atPath: linked, toPath: files.appendingPathComponent("c/model-2.bin").path)
        let cloned = files.appendingPathComponent("d/model.bin").path
        try FileManager.default.createDirectory(atPath: (cloned as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        XCTAssertEqual(clonefile(a, cloned, 0), 0)
        let blob = try file("hub/blobs/abc")
        try FileManager.default.createDirectory(at: files.appendingPathComponent("hub/snapshots"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: files.appendingPathComponent("hub/snapshots/model.bin").path, withDestinationPath: blob)
        let loose = try file("e/model.bin", mode: 0o600)
        let fresh = try file("f/model.bin", date: Date())
        let backup = try file("g/model.bin.bak")
        let open = try file("h/model.bin")
        try file("other/unique.bin", Data((0..<(3 << 20)).map { _ in UInt8.random(in: 0...255) }))

        let s = Dedup.scan(files, minimum: 1 << 20, open: { $0 == open })
        XCTAssertEqual(s.groups.count, 1, "a file of its own is not a group")
        let g = try XCTUnwrap(s.groups.first)
        let status = Dictionary(uniqueKeysWithValues: g.files.map { ($0.path, $0.status) })
        XCTAssertEqual(status[a], .keeper)
        XCTAssertEqual(status[b], .ready)
        XCTAssertEqual(status[linked], .keep([.hardLinked]))
        XCTAssertEqual(status[cloned], .keep([.sharedBlocks]))
        XCTAssertEqual(status[blob], .keep([.referenced]))
        XCTAssertEqual(status[loose], .keep([.metadataDiffers]))
        XCTAssertEqual(status[fresh], .keep([.recentlyChanged]))
        XCTAssertEqual(status[backup], .keep([.recoveryCopy]))
        XCTAssertEqual(status[open], .keep([.openFile]))
        // What could come back is what the ready file holds alone, not what the folder lists.
        XCTAssertEqual(g.expected, try XCTUnwrap(Compression.privateSize(b)))
        XCTAssertGreaterThan(s.listed, g.expected)
    }

    func testAReadyCopyBecomesACloneWithEverythingKept() throws {
        let a = try file("a/model.bin")
        let b = try file("b/model.bin")
        XCTAssertEqual(setxattr(b, "org.maclounge.tag", "kept", 4, 0, XATTR_NOFOLLOW), 0)
        XCTAssertEqual(setxattr(a, "org.maclounge.tag", "kept", 4, 0, XATTR_NOFOLLOW), 0)
        let before = try XCTUnwrap(Compression.facts(b))
        let alone = try XCTUnwrap(Compression.privateSize(b))
        let approval = DedupApproval(scan())
        XCTAssertEqual(approval.items.map(\.path), [b])
        let s = spent()
        guard case let .success(r) = Dedup.apply(approval, now: Date(), spent: s, open: { _ in false }, mover: mover())
        else { return XCTFail() }
        XCTAssertEqual(r.left, [])
        XCTAssertEqual(r.done.map(\.path), [b])
        XCTAssertEqual(Compression.facts(b), before, "content, permissions, owner, time and attributes unchanged")
        XCTAssertLessThan(try XCTUnwrap(Compression.privateSize(b)), alone, "now shares the keeper's blocks")
        XCTAssertEqual(r.expected, alone - (r.done[0].aloneAfter ?? alone))
        XCTAssertEqual(Compression.sha256(r.done[0].original), before.sha256, "the replaced file is whole in the Trash")
        XCTAssertEqual(Compression.facts(a)?.sha256, before.sha256)
        XCTAssertEqual(hidden(), [])
        XCTAssertEqual(Dedup.apply(approval, now: Date(), spent: s, open: { _ in false }, mover: mover()), .failure(.alreadyUsed))
        XCTAssertEqual(Dedup.apply(approval, now: Date().addingTimeInterval(700), spent: spent(), open: { _ in false }, mover: mover()),
                       .failure(.expired))
        // A second scan sees the clone: nothing more to do.
        XCTAssertEqual(scan().groups.first?.ready, [])
    }

    func testChangesAndOtherAppsSavesKeepEveryVersion() throws {
        let a = try file("a/model.bin")
        let b = try file("b/model.bin")
        let edit = Data(repeating: 67, count: data.count)

        // Changed after the scan, or its keeper changed: left alone.
        var approval = DedupApproval(scan())
        try file("b/model.bin", edit)
        guard case let .success(r1) = Dedup.apply(approval, now: Date(), spent: spent(), open: { _ in false }, mover: mover())
        else { return XCTFail() }
        XCTAssertEqual(r1.left.map(\.why), ["changed"])
        try file("b/model.bin")
        approval = DedupApproval(scan())
        try FileManager.default.setAttributes([.modificationDate: old.addingTimeInterval(5)], ofItemAtPath: a)
        guard case let .success(r2) = Dedup.apply(approval, now: Date(), spent: spent(), open: { _ in false }, mover: mover())
        else { return XCTFail() }
        XCTAssertEqual(r2.left.map(\.why), ["the file it matches changed"])

        // Another app saves the file right after the swap: the new save stays, the earlier file is kept and named.
        approval = DedupApproval(scan())
        var swaps = 0
        guard case let .success(r3) = Dedup.apply(approval, now: Date(), spent: spent(), open: { _ in false }, mover: mover(), swap: { x, y in
            swaps += 1
            let ok = renamex_np(x, y, UInt32(RENAME_SWAP)) == 0
            if swaps == 1 { try? edit.write(to: URL(fileURLWithPath: y), options: .atomic) }
            return ok
        }) else { return XCTFail() }
        XCTAssertEqual(r3.done, [])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: b)), edit)
        let earlier = try XCTUnwrap(r3.left.first?.originalAt)
        XCTAssertEqual(r3.left.first?.newerInPlace, true)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: earlier)), data)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: shelf.path), [], "nothing reached the Trash")
    }

    private func ready(_ s: DedupScan) -> [String] { s.groups.flatMap(\.ready).map(\.path) }
    private func why(_ s: DedupScan, _ path: String) -> [DedupFile.Reason] {
        for f in s.groups.flatMap(\.files) where f.path == path { if case let .keep(w) = f.status { return w } }
        return []
    }

    /// Copies twelve levels down are found; folders past the limit are counted and said, not passed over in silence.
    func testNestedCopiesAreFoundAndTheLimitIsSaid() throws {
        let deep = (1...12).map { "d\($0)" }.joined(separator: "/")
        _ = try file("a/model.bin")
        let nested = try file(deep + "/model.bin")
        let s = scan()
        XCTAssertEqual(s.looked, 2)
        XCTAssertEqual(ready(s), [nested])
        XCTAssertTrue(s.complete)
        let shallow = Dedup.scan(files, minimum: 1 << 20, depth: 4, open: { _ in false })
        XCTAssertEqual(shallow.looked, 1)
        XCTAssertEqual(shallow.tooDeep, 1)
        XCTAssertFalse(shallow.complete)
    }

    /// A link to a folder keeps every copy under it; so do a recovery folder and a Python or Conda environment.
    func testLinkedFoldersRecoveryFoldersAndEnvironmentsAreKept() throws {
        _ = try file("a/model.bin")  // first in order: the one the others lean on
        let underLink = try file("shared/sub/model.bin")
        try FileManager.default.createSymbolicLink(atPath: files.appendingPathComponent("ref").path,
                                                   withDestinationPath: files.appendingPathComponent("shared").path)
        let inBackup = try file("x/.maclounge-backup/model.bin")
        let inVenv = try file("venv/lib/python3.12/model.bin")
        try Data("home = /usr".utf8).write(to: files.appendingPathComponent("venv/pyvenv.cfg"))
        let inConda = try file("conda/lib/model.bin")
        try FileManager.default.createDirectory(at: files.appendingPathComponent("conda/conda-meta"), withIntermediateDirectories: true)
        let s = scan()
        XCTAssertEqual(ready(s), [])
        XCTAssertEqual(why(s, underLink), [.referenced])
        XCTAssertEqual(why(s, inBackup), [.recoveryCopy])
        XCTAssertEqual(why(s, inVenv), [.environment])
        XCTAssertEqual(why(s, inConda), [.environment])
    }

    /// A link added after the scan, or a flag set on the copy, leaves it as it was, flags included.
    func testALinkOrAFlagAddedAfterTheScanLeavesTheCopy() throws {
        _ = try file("a/model.bin")
        let late = try file("b/model.bin")
        let flagged = try file("c/model.bin")
        let s = scan()
        XCTAssertEqual(Set(ready(s)), [late, flagged])
        try FileManager.default.createSymbolicLink(atPath: files.appendingPathComponent("ref").path, withDestinationPath: late)
        XCTAssertEqual(chflags(flagged, UInt32(UF_HIDDEN)), 0)
        guard case let .success(r) = Dedup.apply(DedupApproval(s), now: Date(), spent: spent(), open: { _ in false }, mover: mover()) else {
            return XCTFail("refused")
        }
        XCTAssertEqual(r.done.count, 0)
        XCTAssertEqual(Set(r.left.map(\.path)), [late, flagged])
        XCTAssertEqual(Compression.lstatOf(flagged)?.st_flags, UInt32(UF_HIDDEN))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: shelf.path), [])
        XCTAssertEqual(hidden(), [])
    }

    /// A copy whose own flag matches the one it leans on keeps that flag after it becomes a clone.
    func testACopysOwnFlagsSurviveTheClone() throws {
        let a = try file("a/model.bin")
        let b = try file("b/model.bin")
        XCTAssertEqual(chflags(a, UInt32(UF_HIDDEN)), 0)
        XCTAssertEqual(chflags(b, UInt32(UF_HIDDEN)), 0)
        let s = scan()
        XCTAssertEqual(ready(s), [b])
        guard case let .success(r) = Dedup.apply(DedupApproval(s), now: Date(), spent: spent(), open: { _ in false }, mover: mover()) else {
            return XCTFail("refused")
        }
        XCTAssertEqual(r.done.count, 1)
        XCTAssertEqual(Compression.lstatOf(b)?.st_flags, UInt32(UF_HIDDEN))
    }

    /// A link made during the run, after the first copy moved, keeps the next copy it points at.
    func testALinkMadeDuringTheRunKeepsTheNextCopy() throws {
        _ = try file("a")
        let b = try file("b")
        let c = try file("c")
        let s = scan()
        XCTAssertEqual(Set(ready(s)), [b, c])
        var moves = 0
        let base = mover()
        guard case let .success(r) = Dedup.apply(DedupApproval(s), now: Date(), spent: spent(), open: { _ in false }, mover: { [files] u in
            moves += 1
            let to = try base(u)
            if moves == 1 { try FileManager.default.createSymbolicLink(atPath: files!.appendingPathComponent("ref").path, withDestinationPath: c) }
            return to
        }) else { return XCTFail("refused") }
        XCTAssertEqual(r.done.map(\.path), [b])
        XCTAssertEqual(r.left.map(\.path), [c])
        XCTAssertEqual(moves, 1)
    }

    /// A folder chosen inside an environment: the environment above it still counts.
    func testAnEnvironmentAboveTheChosenFolderCounts() throws {
        try Data("home = /usr".utf8).write(to: root.appendingPathComponent("pyvenv.cfg"))
        _ = try file("a")
        let b = try file("b")
        let s = scan()
        XCTAssertEqual(ready(s), [])
        XCTAssertEqual(why(s, b), [.environment])
    }

    /// A folder too deep to read may hold a link to a copy: nothing is ready, and the run changes nothing.
    func testAnUnreadFolderLeavesEveryCopyForReview() throws {
        _ = try file("a")
        let b = try file("b")
        let deep = files.appendingPathComponent(String(repeating: "z/", count: 6))
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: deep.appendingPathComponent("ref").path, withDestinationPath: b)
        let s = Dedup.scan(files, minimum: 1 << 20, depth: 4, open: { _ in false })
        XCTAssertEqual(s.tooDeep, 1)
        XCTAssertEqual(ready(s), [])
        XCTAssertEqual(why(s, b), [.linksUnknown])
        XCTAssertEqual(s.groups.first?.expected ?? 0, 0)
    }

    /// The supervisor's case: the same weights under a/ and b/, b beside config.json and tokenizer_config.json. b is
    /// for review only; plain copies are still made clones.
    func testWeightsBesideTheirSettingsAreForReviewOnly() throws {
        _ = try file("a/models/embed/model.safetensors")
        let b = try file("b/models/embed/model.safetensors")
        for name in ["config.json", "tokenizer_config.json"] {
            try Data("{}".utf8).write(to: files.appendingPathComponent("b/models/embed/" + name))
        }
        let plain = try file("c/model.safetensors")
        let s = scan()
        XCTAssertEqual(why(s, b), [.modelFolder])
        XCTAssertEqual(ready(s), [plain])
        XCTAssertEqual(s.groups.first?.expected, Int64(data.count))
    }

    /// Settings added after the approval leave the copy as it is.
    func testSettingsAddedAfterTheApprovalLeaveTheWeights() throws {
        _ = try file("a/model.safetensors")
        let b = try file("b/model.safetensors")
        let parts = Data(repeating: 7, count: 2 << 20)
        _ = try file("c/model.bin.part", parts)
        let other = try file("d/model.bin.part", parts)
        let s = scan()
        XCTAssertEqual(Set(ready(s)), [b, other])
        try Data("{}".utf8).write(to: files.appendingPathComponent("b/config.json"))
        // A file that is not weights is not held back by settings beside it.
        try Data("{}".utf8).write(to: files.appendingPathComponent("d/config.json"))
        guard case let .success(r) = Dedup.apply(DedupApproval(s), now: Date(), spent: spent(), open: { _ in false }, mover: mover()) else {
            return XCTFail("refused")
        }
        XCTAssertEqual(r.done.map(\.path), [other])
        XCTAssertEqual(r.left.map(\.path), [b])
    }

    /// Settings or an environment marker made while the run checks whether the copy is open (at its first or its last
    /// check) keep it: the original stays, nothing is counted for it, and the other copy is still made a clone.
    func testSettingsMadeDuringTheOpenCheckKeepTheCopy() throws {
        for marker in ["config.json", "pyvenv.cfg"] {
            for when in [1, 2] {
                let name = marker + "-\(when)"
                let dir = files.appendingPathComponent(name)
                _ = try file(name + "/a/model.safetensors")
                let b = try file(name + "/b/model.safetensors")
                let c = try file(name + "/c/model.safetensors")
                let node = Compression.lstatOf(c)?.st_ino
                let s = Dedup.scan(dir, minimum: 1 << 20, open: { _ in false })
                XCTAssertEqual(Set(ready(s)), [b, c])
                var checks = 0
                guard case let .success(r) = Dedup.apply(DedupApproval(s), now: Date(), spent: spent(), open: { p in
                    if p == c {
                        checks += 1
                        if checks == when { try? Data("{}".utf8).write(to: dir.appendingPathComponent("c/" + marker)) }
                    }
                    return false
                }, mover: mover()) else { return XCTFail("refused") }
                XCTAssertEqual(r.done.map(\.path), [b], name)
                XCTAssertEqual(r.left.map(\.path), [c], name)
                XCTAssertEqual(Compression.lstatOf(c)?.st_ino, node, name)
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: c)), data, name)
                XCTAssertEqual(r.expected, Int64(data.count), name)
            }
        }
        XCTAssertEqual(hidden(), [])
    }
}
