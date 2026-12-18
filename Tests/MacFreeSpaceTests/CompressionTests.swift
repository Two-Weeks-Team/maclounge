import Darwin
import Foundation
import XCTest
@testable import MacFreeSpace

final class CompressionTests: XCTestCase {
    private var root: URL!
    private var files: URL!
    private var shelf: URL!
    private let old = Date().addingTimeInterval(-86_400)

    override func setUpWithError() throws {
        // The scan names files by their real path (/private/var, not /var), so the test does too.
        let temp = try XCTUnwrap(BuildCaches.realRoot(FileManager.default.temporaryDirectory))
        root = temp.appendingPathComponent("compress-\(UUID().uuidString)")
        files = root.appendingPathComponent("files")
        shelf = root.appendingPathComponent("shelf")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// Written with explicit permissions, so a test does not depend on the umask it runs under.
    @discardableResult private func file(_ name: String, _ data: Data, mode: Int = 0o644) throws -> String {
        let u = files.appendingPathComponent(name)
        try data.write(to: u)
        try FileManager.default.setAttributes([.posixPermissions: mode, .modificationDate: old], ofItemAtPath: u.path)
        return u.path
    }

    private var text: Data { Data(String(repeating: "2026-12-17 build step ok: compiled module 42\n", count: 100_000).utf8) }
    private var noise: Data { Data((0..<(4 << 20)).map { _ in UInt8.random(in: 0...255) }) }
    private func mover(failing: Bool = false) -> Compression.Mover {
        { [shelf] u in
            if failing { throw CocoaError(.fileWriteUnknown) }
            let to = shelf!.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: u, to: to)
            return to
        }
    }
    private func spent() -> SpentApprovals { SpentApprovals(url: root.appendingPathComponent("spent-\(UUID().uuidString).json")) }
    private func hidden() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: files.path)) ?? []).filter { $0.hasPrefix(".maclounge-compress-") }
    }
    private func shelved() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: shelf.path)) ?? [] }
    /// What the screen does: list, sample the ready files, approve what was shown.
    private func shown(open: @escaping (String) -> Bool? = { _ in false }) -> CompressionApproval {
        let rows = Compression.scan(files, open: open)
        let ready = rows.filter { $0.status == .ready }.map(\.path)
        return CompressionApproval(rows, sample: Compression.trial(ready))
    }
    private func apply(_ a: CompressionApproval, mover m: Compression.Mover? = nil,
                       swap: @escaping (String, String) -> Bool = { renamex_np($0, $1, UInt32(RENAME_SWAP)) == 0 })
        -> Result<CompressionReceipt, Compression.Held> {
        Compression.apply(a, now: Date(), spent: spent(), open: { _ in false }, mover: m ?? mover(), swap: swap)
    }

    func testScanKeepsCompressedLinkedRecentOpenClonedAndForkedFiles() throws {
        let log = try file("build.log", text)
        try file("noise.bin", noise)
        let linked = try file("linked.log", text)
        try FileManager.default.linkItem(atPath: linked, toPath: files.appendingPathComponent("linked-2.log").path)
        let packed = files.appendingPathComponent("packed.log").path
        XCTAssertEqual(CacheActivity.run("/usr/bin/ditto", ["--hfsCompression", "--noclone", log, packed], timeout: 60).0, 0)
        let fresh = files.appendingPathComponent("fresh.log")
        try text.write(to: fresh)
        // A clone shares its blocks with the file it was cloned from: both keep.
        let other = try file("other.log", text + Data("x".utf8))
        XCTAssertEqual(clonefile(other, files.appendingPathComponent("clone.log").path, 0), 0)
        XCTAssertEqual(Compression.privateSize(log).map { $0 > 0 }, true)
        let rows = Compression.scan(files, open: { $0.hasSuffix("noise.bin") })
        let status = Dictionary(uniqueKeysWithValues: rows.map { (($0.path as NSString).lastPathComponent, $0.status) })
        XCTAssertEqual(status["build.log"], .ready)
        XCTAssertEqual(status["noise.bin"], .keep([.openFile]))
        XCTAssertEqual(status["linked.log"], .keep([.hardLinked]))
        XCTAssertEqual(status["packed.log"], .keep([.alreadyCompressed]))
        XCTAssertEqual(status["fresh.log"], .keep([.recentlyChanged]))
        XCTAssertEqual(status["other.log"], .keep([.sharedBlocks]))
        XCTAssertEqual(status["clone.log"], .keep([.sharedBlocks]))
    }

    func testASampleSaysWhetherToGoOnAndLeavesTheFilesAsTheyWere() throws {
        let log = try file("build.log", text)
        let bin = try file("noise.bin", noise)
        let before = try XCTUnwrap(Compression.facts(log))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(Compression.saving(Compression.trial([log]))), Compression.minimumSaving)
        XCTAssertLessThan(Compression.saving(Compression.trial([bin])) ?? 0, Compression.minimumSaving)
        XCTAssertEqual(Compression.facts(log), before, "the sample works on copies")
        XCTAssertFalse(Compression.compressedPath(log))
        XCTAssertEqual(hidden(), [])
        // Under 10% nothing is compressed, whatever is approved.
        try FileManager.default.removeItem(atPath: log)
        XCTAssertEqual(apply(shown()), .failure(.sampleTooSmall))
        XCTAssertFalse(Compression.compressedPath(bin))
    }

    func testApprovedFilesAreCompressedInPlaceWithEverythingKept() throws {
        let log = try file("build.log", text)
        XCTAssertEqual(setxattr(log, "org.maclounge.tag", "kept", 4, 0, XATTR_NOFOLLOW), 0)
        // Signed code, written out byte by byte: a cloned copy would keep the system file's compression.
        // Use a compressible signed executable above the 1 MiB scan threshold. On APFS
        // the compressed copy of /bin/zsh can occupy more blocks than its original.
        let tool = try file("tool", try Data(contentsOf: URL(fileURLWithPath: "/bin/bash")), mode: 0o755)
        let facts = try [log, tool].map { try XCTUnwrap(Compression.facts($0)) }
        XCTAssertEqual(facts[1].signatureValid, true)
        let before = [log, tool].map { Compression.allocated($0)! }
        let approval = shown()
        XCTAssertEqual(Set(approval.files.keys), [log, tool])
        let s = spent()
        guard case let .success(receipt) = Compression.apply(approval, now: Date(), spent: s, open: { _ in false }, mover: mover())
        else { return XCTFail("not applied") }
        XCTAssertEqual(receipt.left, [])
        for (i, path) in [log, tool].enumerated() {
            XCTAssertEqual(Compression.facts(path), facts[i], path)
            XCTAssertTrue(Compression.compressedPath(path))
            XCTAssertLessThan(Compression.allocated(path)!, before[i])
        }
        XCTAssertGreaterThan(receipt.saved, 0)
        for d in receipt.done { XCTAssertEqual(Compression.facts(d.original)?.sha256, Compression.facts(d.path)?.sha256) }
        XCTAssertEqual(hidden(), [])
        XCTAssertEqual(Compression.apply(approval, now: Date(), spent: s, open: { _ in false }, mover: mover()), .failure(.alreadyUsed))
        XCTAssertEqual(Compression.apply(approval, now: Date().addingTimeInterval(700), spent: spent(), open: { _ in false },
                                         mover: mover()), .failure(.expired))
    }

    /// One failure, two failures in a row, a Trash that refuses, a file replaced after the sample: the original is
    /// never lost, and where it is is always said.
    func testAnythingThatGoesWrongKeepsTheOriginalAndSaysWhereItIs() throws {
        let log = try file("build.log", text)
        let original = try XCTUnwrap(Compression.facts(log))
        func intact() -> [String] {
            ([log] + shelved().map { shelf.appendingPathComponent($0).path } + hidden().map { files.appendingPathComponent($0).path })
                .filter { Compression.facts($0)?.sha256 == original.sha256 }
        }
        func tamperingSwap(failBack: Bool) -> (String, String) -> Bool {
            var swaps = 0
            return { a, b in
                swaps += 1
                if swaps == 2 && failBack { return false }
                guard renamex_np(a, b, UInt32(RENAME_SWAP)) == 0 else { return false }
                // After the first swap the file in place is spoiled: content and permissions both differ.
                if swaps == 1 { try? Data("spoiled".utf8).write(to: URL(fileURLWithPath: b)); chmod(b, 0o604) }
                return true
            }
        }

        // The swap fails outright.
        guard case let .success(r1) = apply(shown(), swap: { _, _ in false }) else { return XCTFail() }
        XCTAssertEqual(r1.left.map(\.why), ["swap failed"])
        XCTAssertEqual(Compression.facts(log), original)
        XCTAssertEqual(hidden(), [])

        // Spoiled after the swap, and put back: the original is in place, and the spoiled version (a fault or another
        // app's write, which cannot be told apart) is kept and named rather than removed.
        guard case let .success(r2) = apply(shown(), swap: tamperingSwap(failBack: false)) else { return XCTFail() }
        XCTAssertEqual(r2.left.map(\.why), ["check after swap"])
        XCTAssertNil(r2.left.first?.originalAt)
        XCTAssertEqual(Compression.facts(log), original)
        let spoiled = try XCTUnwrap(r2.left.first?.changedAt)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: spoiled)), Data("spoiled".utf8))
        XCTAssertEqual(hidden(), [(spoiled as NSString).lastPathComponent])
        try FileManager.default.removeItem(atPath: spoiled)

        // Spoiled after the swap, and the swap back fails too: the original stays in the hidden copy, which is named.
        guard case let .success(r3) = apply(shown(), swap: tamperingSwap(failBack: true)) else { return XCTFail() }
        let kept = try XCTUnwrap(r3.left.first?.originalAt)
        XCTAssertEqual(Compression.facts(kept), original, "the original is whole where the receipt says")
        XCTAssertEqual(r3.left.first?.changedAt, log, "the file in place is named as changed, not as a newer save")
        XCTAssertEqual(r3.left.first?.newerInPlace, false)
        XCTAssertEqual(intact(), [kept])
        XCTAssertEqual(r3.done, [])
        // Put it back by hand as the screen says, and the next checks start clean.
        try FileManager.default.removeItem(atPath: log)
        try FileManager.default.moveItem(atPath: kept, toPath: log)
        XCTAssertEqual(Compression.facts(log), original)

        // The Trash refuses the uncompressed file: it goes back in place, nothing hidden, nothing called done.
        guard case let .success(r4) = apply(shown(), mover: mover(failing: true)) else { return XCTFail() }
        XCTAssertEqual(r4.done, [])
        XCTAssertEqual(r4.left.map(\.why), ["could not move to the Trash; left as it was"])
        XCTAssertEqual(Compression.facts(log), original)
        XCTAssertFalse(Compression.compressedPath(log))
        XCTAssertEqual(hidden(), [])

        // Replaced after the list and sample: the new file is not compressed.
        let approval = shown()
        try Data(repeating: 66, count: 2 << 20).write(to: URL(fileURLWithPath: log), options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: log)
        guard case let .success(r5) = apply(approval) else { return XCTFail() }
        XCTAssertEqual(r5.left.map(\.why), ["changed"])
        XCTAssertFalse(Compression.compressedPath(log))
        // A sample from a file the list did not show is refused.
        let rows = Compression.scan(files, open: { _ in false })
        let foreign = CompressionTrial(path: log, before: 100, after: 1, problem: nil, identity: "0:0:0:0")
        XCTAssertEqual(apply(CompressionApproval(rows, sample: [foreign])), .failure(.sampleNotShown))
        XCTAssertEqual(shelved(), [], "nothing reached the Trash")
    }

    /// Another app writing into the file itself (same inode, no atomic save) while it is compressed: the newest
    /// content is never sent to the Trash or removed, and every version kept is named.
    func testAnotherAppWritingIntoTheFileIsKept() throws {
        let log = try file("build.log", text)
        // As long as the file, so writing it over in place leaves exactly the new content.
        let edit = Data(repeating: 67, count: text.count)
        func writeIn(_ p: String) {
            guard let h = FileHandle(forWritingAtPath: p) else { return XCTFail("open") }
            try? h.seek(toOffset: 0); try? h.write(contentsOf: edit); try? h.synchronize(); try? h.close()
        }
        func contents(_ p: String) -> Data? { try? Data(contentsOf: URL(fileURLWithPath: p)) }

        // Written into the original just before the swap: the written file goes back in place; the earlier content
        // is kept beside it.
        var swaps = 0
        guard case let .success(r1) = apply(shown(), swap: { a, b in
            swaps += 1
            if swaps == 1 { writeIn(log) }
            return renamex_np(a, b, UInt32(RENAME_SWAP)) == 0
        }) else { return XCTFail() }
        XCTAssertEqual(r1.done, [])
        XCTAssertEqual(contents(log), edit)
        XCTAssertEqual(r1.left.first?.newerInPlace, true)
        XCTAssertEqual(contents(try XCTUnwrap(r1.left.first?.originalAt)), text)
        XCTAssertEqual(shelved(), [])
        for h in hidden() { try FileManager.default.removeItem(at: files.appendingPathComponent(h)) }

        // Written into the compressed file in place right after the swap: the original goes back, and the written
        // version is kept and named (it cannot be told from a fault).
        try file("build.log", text)
        swaps = 0
        guard case let .success(r2) = apply(shown(), swap: { a, b in
            swaps += 1
            let ok = renamex_np(a, b, UInt32(RENAME_SWAP)) == 0
            if swaps == 1 { writeIn(b) }
            return ok
        }) else { return XCTFail() }
        XCTAssertEqual(r2.done, [])
        XCTAssertEqual(contents(log), text)
        XCTAssertEqual(contents(try XCTUnwrap(r2.left.first?.changedAt)), edit)
        for h in hidden() { try FileManager.default.removeItem(at: files.appendingPathComponent(h)) }

        // Written while the Trash refuses the uncompressed file: same, the written version survives.
        try file("build.log", text)
        guard case let .success(r3) = apply(shown(), mover: { _ in writeIn(log); throw CocoaError(.fileWriteUnknown) })
        else { return XCTFail() }
        XCTAssertEqual(r3.done, [])
        XCTAssertEqual(contents(log), text)
        XCTAssertEqual(contents(try XCTUnwrap(r3.left.first?.changedAt)), edit)
        XCTAssertEqual(shelved(), [])
    }

    /// Another app saving the same file while it is compressed, as opposed to a spoiled copy: its new save is never
    /// moved away or removed, and the earlier version is kept wherever it ends up.
    func testAnotherAppsSaveDuringCompressionIsKept() throws {
        let log = try file("build.log", text)
        let edit = Data(repeating: 67, count: 2 << 20)
        func save() { try? edit.write(to: URL(fileURLWithPath: log), options: .atomic) }
        func contents(_ p: String) -> Data? { try? Data(contentsOf: URL(fileURLWithPath: p)) }

        // Saved between the last check and the swap: the new save goes back in place, nothing reaches the Trash.
        var swaps = 0
        guard case let .success(r1) = apply(shown(), swap: { a, b in
            swaps += 1
            if swaps == 1 { save() }
            return renamex_np(a, b, UInt32(RENAME_SWAP)) == 0
        }) else { return XCTFail() }
        XCTAssertEqual(r1.done, [])
        XCTAssertEqual(r1.left.map(\.why), ["saved by another app during compression; the new save is in place"])
        XCTAssertEqual(contents(log), edit)
        XCTAssertFalse(Compression.compressedPath(log))
        // The compressed copy of the earlier content is kept as the earlier version, beside the new save.
        let earlier1 = try XCTUnwrap(r1.left.first?.originalAt)
        XCTAssertEqual(r1.left.first?.newerInPlace, true)
        XCTAssertEqual(contents(earlier1), text)
        XCTAssertEqual(shelved(), [])
        try FileManager.default.removeItem(atPath: earlier1)

        // Saved right after the swap: the new save stays, and the earlier version is kept and named, not removed.
        try file("build.log", text)
        let original = try XCTUnwrap(Compression.facts(log))
        swaps = 0
        guard case let .success(r2) = apply(shown(), swap: { a, b in
            swaps += 1
            let ok = renamex_np(a, b, UInt32(RENAME_SWAP)) == 0
            if swaps == 1 { save() }
            return ok
        }) else { return XCTFail() }
        XCTAssertEqual(r2.done, [])
        XCTAssertEqual(swaps, 1, "the new save is not swapped away")
        _ = original
        XCTAssertEqual(contents(log), edit)
        let earlier = try XCTUnwrap(r2.left.first?.originalAt)
        XCTAssertTrue(try XCTUnwrap(r2.left.first?.newerInPlace))
        XCTAssertEqual(Compression.facts(earlier), original)
        XCTAssertEqual(shelved(), [])
        try FileManager.default.removeItem(atPath: earlier)

        // A second name or an open file appearing while it is checked: caught right before the swap.
        try file("build.log", text)
        var checks = 0
        let second = files.appendingPathComponent("second").path
        let a1 = shown()
        let r3 = Compression.apply(a1, now: Date(), spent: spent(), open: { p in
            checks += 1
            if checks == 1 { try? FileManager.default.linkItem(atPath: p, toPath: second) }
            return false
        }, mover: mover())
        XCTAssertEqual(try r3.get().left.map(\.why), ["changed before the swap; left as it was"])
        XCTAssertFalse(Compression.compressedPath(log))
        try FileManager.default.removeItem(atPath: second)
        checks = 0
        let r4 = Compression.apply(shown(), now: Date(), spent: spent(), open: { _ in checks += 1; return checks > 1 }, mover: mover())
        XCTAssertEqual(try r4.get().left.map(\.why), ["changed before the swap; left as it was"])
        XCTAssertEqual(hidden(), [])
        XCTAssertEqual(shelved(), [])
    }
}

extension Result: Equatable where Success: Equatable, Failure: Equatable {}
