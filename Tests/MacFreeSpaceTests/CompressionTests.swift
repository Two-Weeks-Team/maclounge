import Darwin
import Foundation
import XCTest
@testable import MacFreeSpace

final class CompressionTests: XCTestCase {
    private var root: URL!
    private var shelf: URL!
    private let old = Date().addingTimeInterval(-86_400)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("compress-\(UUID().uuidString)")
        shelf = root.appendingPathComponent("shelf")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("files"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    @discardableResult private func file(_ name: String, _ data: Data) throws -> String {
        let u = root.appendingPathComponent("files/" + name)
        try data.write(to: u)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: u.path)
        return u.path
    }

    private var text: Data { Data(String(repeating: "2026-12-17 build step ok: compiled module 42\n", count: 100_000).utf8) }
    private var noise: Data { Data((0..<(4 << 20)).map { _ in UInt8.random(in: 0...255) }) }
    private var mover: Compression.Mover {
        { [shelf] u in
            let to = shelf!.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: u, to: to)
            return to
        }
    }
    private func spent() -> SpentApprovals { SpentApprovals(url: root.appendingPathComponent("spent-\(UUID().uuidString).json")) }
    private func leftovers() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("files").path)) ?? [])
            .filter { $0.hasPrefix(".maclounge-compress-") }
    }

    func testScanKeepsCompressedLinkedRecentOpenAndForkedFiles() throws {
        let log = try file("build.log", text)
        try file("noise.bin", noise)
        let linked = try file("linked.log", text)
        try FileManager.default.linkItem(atPath: linked, toPath: root.appendingPathComponent("files/linked-2.log").path)
        let packed = root.appendingPathComponent("files/packed.log").path
        XCTAssertEqual(CacheActivity.run("/usr/bin/ditto", ["--hfsCompression", "--noclone", log, packed], timeout: 60).0, 0)
        let fresh = root.appendingPathComponent("files/fresh.log")
        try text.write(to: fresh)
        let rows = Compression.scan(root.appendingPathComponent("files"), open: { $0.hasSuffix("noise.bin") })
        let status = Dictionary(uniqueKeysWithValues: rows.map { (($0.path as NSString).lastPathComponent, $0.status) })
        XCTAssertEqual(status["build.log"], .ready)
        XCTAssertEqual(status["noise.bin"], .keep([.openFile]))
        XCTAssertEqual(status["linked.log"], .keep([.hardLinked]))
        XCTAssertEqual(status["packed.log"], .keep([.alreadyCompressed]))
        XCTAssertEqual(status["fresh.log"], .keep([.recentlyChanged]))
    }

    func testASampleSaysWhetherToGoOnAndLeavesTheFilesAsTheyWere() throws {
        let log = try file("build.log", text)
        let bin = try file("noise.bin", noise)
        let before = try XCTUnwrap(Compression.facts(log))
        let good = Compression.trial([log])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(Compression.saving(good)), Compression.minimumSaving)
        let poor = Compression.trial([bin])
        XCTAssertLessThan(Compression.saving(poor) ?? 0, Compression.minimumSaving)
        XCTAssertEqual(Compression.facts(log), before, "the sample works on copies")
        XCTAssertFalse(Compression.compressedPath(log))
        XCTAssertEqual(leftovers(), [])
    }

    func testApprovedFilesAreCompressedInPlaceWithEverythingKept() throws {
        let log = try file("build.log", text)
        XCTAssertEqual(setxattr(log, "org.maclounge.tag", "kept", 4, 0, XATTR_NOFOLLOW), 0)
        // Signed code: a copy of a system tool that is large enough, made old.
        let tool = root.appendingPathComponent("files/tool").path
        // Written out byte by byte: a cloned copy would keep the system file's compression.
        try Data(contentsOf: URL(fileURLWithPath: "/bin/zsh")).write(to: URL(fileURLWithPath: tool))
        try FileManager.default.setAttributes([.posixPermissions: 0o755, .modificationDate: old], ofItemAtPath: tool)
        let facts = try [log, tool].map { try XCTUnwrap(Compression.facts($0)) }
        XCTAssertEqual(facts[1].signatureValid, true)
        let before = [log, tool].map { Compression.allocated($0)! }
        let approval = CompressionApproval([log, tool], now: Date())
        let s = spent()
        guard case let .success(receipt) = Compression.apply(approval, now: Date(), spent: s, open: { _ in false }, mover: mover)
        else { return XCTFail("not applied") }
        XCTAssertEqual(receipt.left, [])
        XCTAssertEqual(Set(receipt.done.map(\.path)), [log, tool])
        for (i, path) in [log, tool].enumerated() {
            XCTAssertEqual(Compression.facts(path), facts[i], path)
            XCTAssertTrue(Compression.compressedPath(path))
            XCTAssertLessThan(Compression.allocated(path)!, before[i])
        }
        XCTAssertGreaterThan(receipt.saved, 0)
        // The uncompressed files went to the shelf, whole.
        for d in receipt.done { XCTAssertEqual(Compression.facts(d.original)?.sha256, Compression.facts(d.path)?.sha256) }
        XCTAssertEqual(leftovers(), [])
        XCTAssertEqual(Compression.apply(approval, now: Date(), spent: s, open: { _ in false }, mover: mover), .failure(.alreadyUsed))
        XCTAssertEqual(Compression.apply(CompressionApproval([log], now: Date()), now: Date().addingTimeInterval(700), spent: spent(),
                                         open: { _ in false }, mover: mover), .failure(.expired))
    }

    func testAnythingThatGoesWrongLeavesTheOriginal() throws {
        let log = try file("build.log", text)
        let facts = try XCTUnwrap(Compression.facts(log))
        func attempt(_ approval: CompressionApproval, open: @escaping (String) -> Bool? = { _ in false },
                     swap: @escaping (String, String) -> Bool = { renamex_np($0, $1, UInt32(RENAME_SWAP)) == 0 })
            -> CompressionReceipt? {
            if case let .success(r) = Compression.apply(approval, now: Date(), spent: spent(), open: open, mover: mover, swap: swap) {
                return r
            }
            return nil
        }
        // The swap fails.
        XCTAssertEqual(attempt(CompressionApproval([log], now: Date()), swap: { _, _ in false })?.left.map(\.why), ["changed"])
        // The file in place does not match after the swap: it is swapped back.
        let tampered = attempt(CompressionApproval([log], now: Date()), swap: { a, b in
            guard renamex_np(a, b, UInt32(RENAME_SWAP)) == 0 else { return false }
            chmod(b, 0o600)
            return true
        })
        XCTAssertEqual(tampered?.left.map(\.why), ["check after swap"])
        // Opened, or changed after it was approved.
        XCTAssertEqual(attempt(CompressionApproval([log], now: Date()), open: { _ in true })?.left.map(\.why), ["open"])
        let approval = CompressionApproval([log], now: Date())
        try text.dropLast(1).write(to: URL(fileURLWithPath: log))
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: log)
        XCTAssertEqual(attempt(approval)?.left.map(\.why), ["changed"])
        try text.write(to: URL(fileURLWithPath: log))
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: log)
        XCTAssertEqual(Compression.facts(log)?.sha256, facts.sha256)
        XCTAssertFalse(Compression.compressedPath(log))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: shelf.path), [], "nothing moved")
        XCTAssertEqual(leftovers(), [])
    }
}

extension Result: Equatable where Success: Equatable, Failure: Equatable {}
