import Darwin
import Foundation
import XCTest
@testable import MacFreeSpace

final class PhoneCacheApprovalTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_894_665_600)
    private var root: URL!
    private var target: URL { root.appendingPathComponent("A/target/debug/incremental") }
    private var ledger: CacheLedger { CacheLedger(url: root.appendingPathComponent(".record/cache.json")) }
    private var spent: SpentApprovals { SpentApprovals(url: root.appendingPathComponent(".record/spent.json")) }
    private let idle = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true })
    private var calls: [String] = []

    override func setUpWithError() throws {
        let temp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        let scratch = try XCTUnwrap(BuildCaches.realRoot(temp)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        root = scratch
        try cargo("A", bytes: 152)
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func cargo(_ project: String, bytes: Int) throws {
        let home = root.appendingPathComponent(project + "/target")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("debug/.fingerprint"), withIntermediateDirectories: true)
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8).write(to: home.appendingPathComponent("CACHEDIR.TAG"))
        try Data("{}".utf8).write(to: home.appendingPathComponent(".rustc_info.json"))
        try folder(home.appendingPathComponent("debug/incremental"), bytes: bytes)
    }

    private func folder(_ url: URL, bytes: Int) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let file = url.appendingPathComponent("part.bin")
        try Data(repeating: 65, count: bytes).write(to: file)
        for item in [file, url] {
            try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(-3600)], ofItemAtPath: item.path)
        }
    }

    private func swapTarget() throws {
        let other = root.appendingPathComponent(UUID().uuidString)
        try folder(other, bytes: 152)
        let before = ResultBundles.describe(target)
        var a = stat(), b = stat()
        XCTAssertEqual(lstat(target.path, &a), 0)
        XCTAssertEqual(renamex_np(target.path, other.path, UInt32(RENAME_SWAP)), 0)
        XCTAssertEqual(lstat(target.path, &b), 0)
        let after = ResultBundles.describe(target)
        XCTAssertNotEqual(a.st_ino, b.st_ino)
        XCTAssertEqual(before.bytes, after.bytes)
        XCTAssertEqual(before.modified, after.modified)
        XCTAssertNotEqual(before.fingerprint, after.fingerprint)
    }

    // Leave the original in place so a second call would still find an eligible folder.
    private func count(_ url: URL) -> URL {
        calls.append(url.path)
        return url
    }

    private typealias Offer = PhoneCacheOffer
    private var scope: Offer.Scope { .init(registration: "P", root: root, revision: 1) }
    private var clock: Date { start.addingTimeInterval(599) }

    private func offer() throws -> Offer {
        try XCTUnwrap(Offer(scope: scope, now: start, activity: idle, ledger: ledger, eligible: { _ in true }))
    }

    private func reply(_ card: Offer, id: UUID? = nil, registration: String = "P", revision: Int = 1,
                       approve: Bool = true, current: (() -> Offer.Scope?)? = nil, now: (() -> Date)? = nil,
                       activity: CacheActivity? = nil, beforeMove: () throws -> Void = {}) -> Result<CacheReceipt?, ResultCleanup.Held> {
        var first = true
        return card.respond(id: id ?? card.id, registration: registration, revision: revision, approve: approve,
                            current: current ?? { self.scope }, now: now ?? { self.clock },
                            activity: activity ?? idle, ledger: ledger, spent: spent, free: { _ in
            if first {
                first = false
                do { try beforeMove() } catch { XCTFail("Synthetic change failed: \(error)") }
            }
            return 100
        }, mover: count)
    }

    func testOnlyLargestEligibleCacheOnceEvenAfterReplay() throws {
        try cargo("CI", bytes: 131072)
        try cargo("B", bytes: 65536)
        try folder(root.appendingPathComponent("A/target/debug/deps"), bytes: 32768)
        let activity = CacheActivity(openFiles: { _ in false }, working: { $0.lastPathComponent == "B" },
                                     reproducible: { _ in true })
        let card = try XCTUnwrap(Offer(scope: scope, now: start, activity: activity, ledger: ledger,
                                       eligible: { !$0.project.hasSuffix("/CI") }))
        XCTAssertEqual(card.cache.folders, [root.appendingPathComponent("A/target/debug/deps").path])
        XCTAssertEqual(card.expires, start.addingTimeInterval(600))
        XCTAssertTrue(calls.isEmpty)
        let receipt = try XCTUnwrap(reply(card, activity: activity).get())
        XCTAssertEqual(receipt.planned, card.cache.folders)
        XCTAssertEqual(receipt.moved.map(\.original), card.cache.folders)
        XCTAssertEqual(reply(card), .failure(.alreadyUsed))
        XCTAssertEqual(calls, card.cache.folders)
        XCTAssertEqual(try ledger.read().cleaned.count, 1)
    }

    func testSameMetadataReplacementAtReplyOrJustBeforeMove() throws {
        for late in [false, true] {
            let card = try offer()
            if !late { try swapTarget() }
            XCTAssertEqual(reply(card, beforeMove: { if late { try self.swapTarget() } }), .failure(.changed))
            XCTAssertEqual(reply(card), .failure(.alreadyUsed))
            XCTAssertTrue(calls.isEmpty)
            XCTAssertTrue(try ledger.read().cleaned.isEmpty)
        }
    }

    func testOriginalAt599SecondsAndNestedReplay() throws {
        let card = try offer()
        let receipt = try XCTUnwrap(reply(card, beforeMove: {
            XCTAssertEqual(self.reply(card), .failure(.alreadyUsed))
        }).get())
        XCTAssertEqual(receipt.planned, [target.path])
        XCTAssertEqual(reply(card), .failure(.alreadyUsed))
        XCTAssertEqual(calls, [target.path])
    }

    func testBindingAndKeepCannotTurnIntoApproval() throws {
        let card = try offer()
        XCTAssertEqual(reply(card, id: UUID()), .failure(.changed))
        XCTAssertEqual(reply(card, registration: "Q"), .failure(.changed))
        XCTAssertEqual(reply(card, revision: 2), .failure(.changed))
        XCTAssertEqual(reply(card, approve: false), .success(nil))
        XCTAssertEqual(reply(card, approve: false), .failure(.alreadyUsed))
        XCTAssertEqual(reply(card), .failure(.alreadyUsed))
        XCTAssertTrue(calls.isEmpty)
    }

    func testWithdrawalOrChangedScopeBeforeOrDuringCheck() throws {
        let alternatives: [Offer.Scope?] = [nil, .init(registration: "Q", root: root, revision: 1),
            .init(registration: "P", root: root.appendingPathComponent("A"), revision: 1),
            .init(registration: "P", root: root, revision: 2)]
        for other in alternatives {
            for late in [false, true] {
                let card = try offer()
                var live = late ? scope : other
                XCTAssertEqual(reply(card, current: { live }, beforeMove: { live = other }), .failure(.changed))
                XCTAssertEqual(reply(card), .failure(.alreadyUsed))
                XCTAssertTrue(calls.isEmpty)
            }
        }
    }

    func testExpiryAtEntryAndAfterFreeSpaceCheck() throws {
        for delta in [599, 600, 601] {
            let card = try offer()
            var time = start.addingTimeInterval(Double(delta))
            XCTAssertEqual(reply(card, now: { time }, beforeMove: { time = card.expires }), .failure(.expired))
            XCTAssertTrue(calls.isEmpty)
        }
    }

    func testNewActivityOrKeepStopsMove() throws {
        let keep = CacheActivity(openFiles: { _ in false }, working: { _ in false },
                                 reproducible: { _ in true }, confirmedActivity: { _ in true })
        XCTAssertNil(Offer(scope: scope, now: start, activity: keep, ledger: ledger, eligible: { _ in true }))
        XCTAssertNil(Offer(scope: scope, now: start, activity: idle, ledger: ledger, eligible: { _ in false }))
        let card = try offer()
        let flag = root.appendingPathComponent("active")
        let busy = CacheActivity(openFiles: { _ in FileManager.default.fileExists(atPath: flag.path) },
                                 working: { _ in false }, reproducible: { _ in true })
        XCTAssertEqual(reply(card, activity: busy, beforeMove: { try Data().write(to: flag) }), .failure(.notReady([.running])))
        XCTAssertEqual(reply(card), .failure(.alreadyUsed))
        XCTAssertTrue(calls.isEmpty)
    }

    func testSelectionLinkRetargetedAndSamePathWithNewRootIdentity() throws {
        let link = root.appendingPathComponent("selection")
        let fm = FileManager.default
        let selected = root.appendingPathComponent("A")
        let replacement = root.appendingPathComponent("B")
        try cargo("B", bytes: 152)
        try fm.createSymbolicLink(at: link, withDestinationURL: selected)
        let live = Offer.Scope(registration: "P", root: link, revision: 1)
        let card = try XCTUnwrap(Offer(scope: live, now: start, activity: idle, ledger: ledger, eligible: { _ in true }))
        let alt = root.appendingPathComponent("second-link")
        try fm.createSymbolicLink(at: alt, withDestinationURL: replacement)
        XCTAssertEqual(renamex_np(link.path, alt.path, UInt32(RENAME_SWAP)), 0)
        XCTAssertEqual(reply(card, current: { live }), .failure(.changed))
        let next = try XCTUnwrap(Offer(scope: live, now: start, activity: idle, ledger: ledger, eligible: { _ in true }))
        XCTAssertEqual(renamex_np(selected.path, replacement.path, UInt32(RENAME_SWAP)), 0)
        // Put the original target back under a different root inode. Its own fingerprint still matches.
        XCTAssertEqual(renamex_np(selected.appendingPathComponent("target").path,
                                  replacement.appendingPathComponent("target").path, UInt32(RENAME_SWAP)), 0)
        XCTAssertTrue(BuildCaches.discover(in: link).contains(next.cache))
        XCTAssertEqual(reply(next, current: { live }), .failure(.changed))
        XCTAssertTrue(calls.isEmpty)
    }

    func testToolMarkerInvalidBeforeMove() throws {
        let card = try offer()
        let marker = root.appendingPathComponent("A/target/CACHEDIR.TAG")
        XCTAssertEqual(reply(card, beforeMove: { try Data("invalid".utf8).write(to: marker) }), .failure(.changed))
        XCTAssertTrue(calls.isEmpty)
    }

    func testFinalCheckAfterActivityProbe() throws {
        for revoke in [true, false] {
            let card = try offer()
            let flag = root.appendingPathComponent(card.id.uuidString)
            let probe = CacheActivity(openFiles: { _ in false }, working: { _ in
                do { try Data().write(to: flag) } catch { return nil }
                return false
            }, reproducible: { _ in true })
            func probed() -> Bool { FileManager.default.fileExists(atPath: flag.path) }
            let result = reply(card, current: { revoke && probed() ? nil : self.scope },
                               now: { !revoke && probed() ? card.expires : self.clock }, activity: probe)
            XCTAssertTrue(probed())
            XCTAssertEqual(result, .failure(revoke ? .changed : .expired))
            XCTAssertTrue(calls.isEmpty)
        }
    }

    func testEqualCountSwiftConfigurationsCannotSubstituteForOneAnother() throws {
        let home = root.appendingPathComponent("S/.build")
        for name in ["debug", "release"] {
            let config = home.appendingPathComponent("arm64/").appendingPathComponent(name)
            for part in ["One.build", "Two.build"] {
                try folder(config.appendingPathComponent(part), bytes: name == "debug" ? 152 : 65536)
            }
            try Data("{}".utf8).write(to: config.appendingPathComponent("description.json"))
        }
        try Data("{}".utf8).write(to: home.appendingPathComponent("workspace-state.json"))
        let card = try offer()
        XCTAssertEqual(card.cache.folders.count, 2)
        XCTAssertTrue(card.cache.folders.allSatisfy { $0.contains("/release/") })
        XCTAssertEqual(BuildCaches.discover(in: root).filter { $0.id == card.cache.id }.count, 2)
        let last = URL(fileURLWithPath: try XCTUnwrap(card.cache.folders.last))
        XCTAssertEqual(reply(card, beforeMove: {
            try Data("changed".utf8).write(to: last.appendingPathComponent("part.bin"))
        }), .failure(.changed))
        XCTAssertEqual(reply(card), .failure(.alreadyUsed))
        XCTAssertTrue(calls.isEmpty)
    }
}
