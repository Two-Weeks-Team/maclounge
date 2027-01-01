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

    private func reply(_ card: Offer, id: UUID? = nil, target: String? = nil, registration: String = "P", revision: Int = 1,
                       approve: Bool = true, current: (() -> Offer.Scope?)? = nil, now: (() -> Date)? = nil,
                       activity: CacheActivity? = nil, beforeMove: () throws -> Void = {}) -> Result<CacheReceipt?, ResultCleanup.Held> {
        var first = true
        return card.respond(id: id ?? card.id, target: target ?? card.target, registration: registration, revision: revision, approve: approve,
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
        XCTAssertEqual(reply(card), .success(receipt))
        XCTAssertEqual(calls, card.cache.folders)
        XCTAssertEqual(try ledger.read().cleaned.count, 1)
    }

    func testSameMetadataReplacementAtReplyOrJustBeforeMove() throws {
        for late in [false, true] {
            let card = try offer()
            if !late { try swapTarget() }
            XCTAssertEqual(reply(card, beforeMove: { if late { try self.swapTarget() } }), .failure(.changed))
            XCTAssertEqual(reply(card), .failure(.changed))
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
        XCTAssertEqual(reply(card), .success(receipt))
        XCTAssertEqual(calls, [target.path])
    }

    func testLostKeepReplySurvivesUpgradeAndDoesNotCrossRegistrations() throws {
        let card = try offer()
        XCTAssertEqual(ledger.stampProposal(at: start)?.sequence, 1)
        func lookup(_ current: Offer.Scope?) -> Result<CacheReceipt?, ResultCleanup.Held>? {
            Offer.replay(id: card.id, target: card.target, registration: "P", revision: 1, approve: false,
                         current: { current }, ledger: CacheLedger(url: ledger.url))
        }
        XCTAssertNil(lookup(scope))
        XCTAssertEqual(reply(card, approve: false), .success(nil))
        // The previous writer stored the very same refusal in extended v1.
        var prior = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: ledger.url)) as? [String: Any])
        let result = try XCTUnwrap((prior["phoneResults"] as? [String: String])?[card.id.uuidString])
        prior["version"] = 1
        prior.removeValue(forKey: "protectedFields")
        let original = try JSONSerialization.data(withJSONObject: prior)
        try original.write(to: ledger.url)
        XCTAssertEqual(lookup(scope), .success(nil))
        XCTAssertEqual(try Data(contentsOf: ledger.url), original)
        try ledger.update { _ in }
        XCTAssertEqual(try ledger.read().version, 3)
        let checkpoint = try Data(contentsOf: ledger.url)
        XCTAssertEqual(lookup(scope), .success(nil))
        XCTAssertEqual(lookup(nil), .failure(.changed))
        XCTAssertEqual(lookup(.init(registration: "Q", root: root, revision: 1)), .failure(.changed))
        XCTAssertEqual(lookup(scope), .success(nil))
        XCTAssertEqual(try Data(contentsOf: ledger.url), checkpoint)
        XCTAssertEqual(try ledger.read().hostSequence, 1)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: checkpoint) as? [String: Any])
        XCTAssertEqual(saved["phoneResults"] as? [String: String], [card.id.uuidString: result])
        prior.removeValue(forKey: "phoneResults")
        prior.removeValue(forKey: "hostSequence")
        try JSONSerialization.data(withJSONObject: prior).write(to: ledger.url)
        XCTAssertNil(lookup(scope), "No result can be inferred from a stripped v1 copy")
        XCTAssertNil(try ledger.read().hostSequence)
        XCTAssertTrue(calls.isEmpty)
    }

    func testBindingAndKeepCannotTurnIntoApproval() throws {
        let card = try offer()
        XCTAssertEqual(reply(card, id: UUID()), .failure(.changed))
        XCTAssertEqual(reply(card, registration: "Q"), .failure(.changed))
        XCTAssertEqual(reply(card, revision: 2), .failure(.changed))
        XCTAssertEqual(reply(card, approve: false), .success(nil))
        XCTAssertEqual(reply(card, approve: false), .success(nil))
        XCTAssertEqual(reply(card), .failure(.changed))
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
                XCTAssertEqual(reply(card), .failure(.changed))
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
        XCTAssertEqual(reply(card), .failure(.notReady([.running])))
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
        XCTAssertEqual(reply(card), .failure(.changed))
        XCTAssertTrue(calls.isEmpty)
    }

    func testLostReplySurvivesReopenWithoutRescanningOrRecounting() throws {
        let card = try offer()
        let time = start.addingTimeInterval(42.375)
        var free: [Int64] = [701, 689]
        let first = try XCTUnwrap(card.respond(id: card.id, target: card.target, registration: "P", revision: 1,
            approve: true, current: { self.scope }, now: { time }, activity: idle, ledger: ledger, spent: spent,
            free: { _ in free.removeFirst() }, mover: count).get())
        XCTAssertEqual(first.at, time)
        XCTAssertEqual(first.measuredChange, -12)
        let history = try ledger.read().cleaned
        XCTAssertEqual(history.count, 1)
        try swapTarget()
        let bytes = try Data(contentsOf: ledger.url)
        // No offer object, approval file, mover or activity probe needed on restart.
        let answer = Offer.replay(id: card.id, target: card.target, registration: "P", revision: 1, approve: true,
                                  current: { self.scope }, ledger: CacheLedger(url: ledger.url))
        XCTAssertEqual(answer, .success(first))
        XCTAssertEqual(reply(card, now: { card.expires }), .success(first))
        XCTAssertEqual(try Data(contentsOf: ledger.url), bytes)
        XCTAssertEqual(try ledger.read().cleaned, history)
        XCTAssertEqual(calls, [target.path])
    }

    func testReplayBoundToCurrentGrantTargetAndDecision() throws {
        let card = try offer()
        XCTAssertEqual(reply(card, target: "other"), .failure(.changed))
        XCTAssertTrue(calls.isEmpty)
        let receipt = try XCTUnwrap(reply(card).get())
        let old = try Data(contentsOf: ledger.url)
        func replay(_ registration: String = "P", _ revision: Int = 1, target: String? = nil,
                    approve: Bool = true, live: Offer.Scope?) -> Result<CacheReceipt?, ResultCleanup.Held>? {
            Offer.replay(id: card.id, target: target ?? card.target, registration: registration, revision: revision,
                         approve: approve, current: { live }, ledger: ledger)
        }
        XCTAssertEqual(replay("Q", live: .init(registration: "Q", root: root, revision: 1)), .failure(.changed))
        XCTAssertEqual(replay("P", 2, live: .init(registration: "P", root: root, revision: 2)), .failure(.changed))
        XCTAssertEqual(replay(live: nil), .failure(.changed))
        XCTAssertEqual(replay(live: .init(registration: "P", root: root.appendingPathComponent("A"), revision: 1)), .failure(.changed))
        XCTAssertEqual(replay(approve: false, live: scope), .failure(.changed))
        XCTAssertEqual(reply(card, current: { nil }), .failure(.changed))
        try swapTarget()
        let other = try offer()
        XCTAssertNotEqual(other.target, card.target)
        XCTAssertEqual(replay(target: other.target, live: scope), .failure(.changed))
        XCTAssertNil(Offer.replay(id: other.id, target: card.target, registration: "P", revision: 1,
                                  approve: true, current: { self.scope }, ledger: ledger))
        XCTAssertEqual(replay(live: scope), .success(receipt))
        XCTAssertEqual(try Data(contentsOf: ledger.url), old)
        XCTAssertEqual(calls.count, 1)
    }

    func testInterruptedClaimHasNoReceiptAndCannotRunAgain() throws {
        let card = try offer()
        XCTAssertTrue(spent.spend(card.id))
        XCTAssertNil(Offer.replay(id: card.id, target: card.target, registration: "P", revision: 1, approve: true,
                                  current: { self.scope }, ledger: ledger))
        XCTAssertEqual(reply(card), .failure(.alreadyUsed))
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(try ledger.read().cleaned.isEmpty)
    }

    func testCommitFailureKeepsPreviousReceiptAndDoesNotRetryMove() throws {
        let old = try offer()
        let original = try XCTUnwrap(reply(old).get())
        let next = try offer()
        let lock = ledger.url.path + ".lock"
        let before = try ledger.read()
        let failed = next.respond(id: next.id, target: next.target, registration: "P", revision: 1, approve: true,
            current: { self.scope }, now: { self.clock }, activity: idle, ledger: ledger, spent: spent,
            free: { _ in 100 }, mover: { url in
                // Break only the synthetic ledger lock after preflight. Original still occupied, so undo cannot write.
                try FileManager.default.removeItem(atPath: lock)
                try FileManager.default.createDirectory(atPath: lock, withIntermediateDirectories: false)
                return self.count(url)
            })
        guard case .failure(.incomplete(.unreadable, let left)) = failed else { return XCTFail("uncommitted move") }
        XCTAssertEqual(left.map(\.why), [.occupied])
        try FileManager.default.removeItem(atPath: lock)
        XCTAssertNil(Offer.replay(id: next.id, target: next.target, registration: "P", revision: 1, approve: true,
                                  current: { self.scope }, ledger: ledger))
        XCTAssertEqual(reply(next), .failure(.alreadyUsed))
        XCTAssertEqual(reply(old), .success(original))
        XCTAssertEqual(try ledger.read(), before)
        XCTAssertEqual(calls.count, 2)
    }

    func testIncompleteMoveReplaysOnlyTheRecordedRemainder() throws {
        let home = root.appendingPathComponent("S/.build")
        let config = home.appendingPathComponent("arm64/debug")
        for part in ["One.build", "Two.build"] {
            try folder(config.appendingPathComponent(part), bytes: 65536)
        }
        try Data("{}".utf8).write(to: home.appendingPathComponent("workspace-state.json"))
        try Data("{}".utf8).write(to: config.appendingPathComponent("description.json"))
        let card = try offer()
        let first = card.respond(id: card.id, target: card.target, registration: "P", revision: 1, approve: true,
            current: { self.scope }, now: { self.clock }, activity: idle, ledger: ledger, spent: spent,
            free: { _ in 100 }, mover: { url in
                _ = self.count(url)
                if self.calls.count == 2 { throw CacheLedger.Unreadable() }
                return url
            })
        guard case .failure(.incomplete(.moveFailed, let left)) = first else { return XCTFail("missing remainder") }
        XCTAssertEqual(left.map(\.why), [.occupied])
        XCTAssertEqual(left.map(\.item.original), [card.cache.folders[0]])
        XCTAssertEqual(Offer.replay(id: card.id, target: card.target, registration: "P", revision: 1, approve: true,
                                    current: { self.scope }, ledger: ledger), first)
        XCTAssertEqual(reply(card), first)
        XCTAssertEqual(calls, card.cache.folders)
        XCTAssertTrue(try ledger.read().cleaned.isEmpty)
    }

    func testLegacyHistorySurvivesAndReceiptAloneNeverPermitsAnotherMove() throws {
        try ledger.update { $0.cleaned.append(.init(folder: "prior", allocated: 137, at: start)) }
        let prior = try ledger.read()
        XCTAssertFalse(try String(contentsOf: ledger.url, encoding: .utf8).contains("phoneResults"))
        let first = try offer()
        let receipt = try XCTUnwrap(reply(first).get())
        let second = try offer()
        XCTAssertEqual(reply(second, approve: false), .success(nil))
        let history = try ledger.read().cleaned
        XCTAssertEqual(history.count, 2)
        XCTAssertEqual(history.first, prior.cleaned.first)
        try FileManager.default.removeItem(at: spent.url)
        XCTAssertEqual(reply(first), .success(receipt))
        XCTAssertEqual(reply(second, approve: false), .success(nil))
        XCTAssertEqual(reply(second), .failure(.changed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: spent.url.path))
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try ledger.read().cleaned, history)
    }

    func testRevocationBeforeDeliverySuppressesCommittedReceipt() throws {
        let card = try offer()
        var live: Offer.Scope? = scope
        let response = card.respond(id: card.id, target: card.target, registration: "P", revision: 1, approve: true,
            current: { live }, now: { self.clock }, activity: idle, ledger: ledger, spent: spent,
            free: { _ in 100 }, mover: { url in live = nil; return self.count(url) })
        XCTAssertEqual(response, .failure(.changed))
        XCTAssertEqual(reply(card, current: { live }), .failure(.changed))
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try ledger.read().cleaned.count, 1)
    }

    private enum Fault: String {
        case occupied, rollback, race, missing, replaced, unreadable, failed, falseSuccess, throwAfter, saveFailed, lostOnSave
    }

    private func recoveryCase(_ fault: Fault, _ states: [Offer.Recovery.State],
                              _ effects: [Int], file: StaticString = #filePath, line: UInt = #line) throws {
        let home = root.appendingPathComponent("S/.build")
        let config = home.appendingPathComponent("arm64/debug")
        for part in ["U.build", "V.build"] {
            try folder(config.appendingPathComponent(part), bytes: 65536)
        }
        try Data("{}".utf8).write(to: home.appendingPathComponent("workspace-state.json"))
        try Data("{}".utf8).write(to: config.appendingPathComponent("description.json"))
        let card = try offer()
        let paths = card.cache.folders
        XCTAssertEqual(paths.count, 2)
        let u = paths[0], v = paths[1]
        func away(_ path: String) -> String { path + ".away" }
        let original = Dictionary(uniqueKeysWithValues: zip(paths, card.cache.items.map(\.fingerprint)))
        var locations = original
        var moved = 0, writes = 0, restored = 0
        var failing = false
        let io = ResultCleanup.RestoreIO(probe: { path, fingerprint in
            if failing && fault == .unreadable && path == away(u) { return .unknown }
            guard let actual = locations[path] else { return .absent }
            return actual == fingerprint ? .matching : .different
        }, putBack: { item in
            writes += 1
            if fault == .race { locations[u] = "G" }
            guard locations[item.original] == nil else { return false }
            if fault == .failed { return false }
            if fault == .falseSuccess { return true }
            locations[item.original] = locations.removeValue(forKey: item.trashed)
            restored += 1
            return true
        })
        let lock = ledger.url.path + ".lock"
        let breakSave = fault == .saveFailed || fault == .lostOnSave
        var rows: [Offer.Recovery] = []
        let first = card.respond(id: card.id, target: card.target, registration: "P", revision: 1, approve: true,
            current: { self.scope }, now: { self.clock }, activity: idle, ledger: ledger, spent: spent,
            free: { _ in 100 }, restoreIO: io, recovery: { rows = $0 }, mover: { url in
                self.calls.append(url.path)
                if url.path == v && !breakSave {
                    failing = true
                    switch fault {
                    case .occupied: locations[u] = "G"
                    case .missing: locations[away(u)] = nil
                    case .replaced: locations[away(u)] = "other"
                    case .throwAfter:
                        locations[away(v)] = locations.removeValue(forKey: v)
                        moved += 1
                    default: break
                    }
                    throw CacheLedger.Unreadable()
                }
                locations[away(url.path)] = locations.removeValue(forKey: url.path)
                moved += 1
                if breakSave && url.path == v {
                    try FileManager.default.removeItem(atPath: lock)
                    try FileManager.default.createDirectory(atPath: lock, withIntermediateDirectories: false)
                    if fault == .lostOnSave { locations[u] = "G" }
                }
                return URL(fileURLWithPath: away(url.path))
            })
        if breakSave { try FileManager.default.removeItem(atPath: lock) }
        guard case .failure(let held) = first else { return XCTFail("reported success", file: file, line: line) }
        XCTAssertEqual(rows.map(\.original), paths, file: file, line: line)
        XCTAssertEqual(rows.map(\.state), states, file: file, line: line)
        XCTAssertEqual(rows.compactMap { $0.move?.original }, breakSave ? paths : [u])
        XCTAssertEqual(rows.first?.move?.fingerprint, original[u])
        if fault == .rollback || fault == .throwAfter { XCTAssertEqual(held, .moveFailed) }
        if fault == .saveFailed { XCTAssertEqual(held, .unreadable) }
        if fault == .occupied || fault == .race || fault == .lostOnSave {
            XCTAssertEqual(locations[u], "G")
            XCTAssertEqual(locations[away(u)], original[u])
            guard case .incomplete(let cause, let left) = held else { return XCTFail("missing conflict") }
            XCTAssertEqual(cause, breakSave ? .unreadable : .moveFailed)
            XCTAssertEqual(left.map(\.why), [.occupied])
            XCTAssertEqual(left.map(\.item.original), [u])
        }
        if fault != .throwAfter { XCTAssertEqual(locations[v], original[v]) }
        if fault == .rollback || fault == .saveFailed { XCTAssertEqual(locations, original) }
        if fault == .throwAfter { XCTAssertEqual(locations[away(v)], original[v]) }
        if fault == .replaced { XCTAssertEqual(locations[away(u)], "other") }
        let before = locations
        let bytes = try Data(contentsOf: ledger.url)
        var seen: [[Offer.Recovery]] = []
        let replay = Offer.replay(id: card.id, target: card.target, registration: "P", revision: 1, approve: true,
            current: { self.scope }, ledger: CacheLedger(url: ledger.url), recovery: { seen.append($0) })
        let again = card.respond(id: card.id, target: card.target, registration: "P", revision: 1, approve: true,
            current: { self.scope }, now: { self.clock }, activity: idle, ledger: ledger, spent: spent,
            free: { _ in XCTFail("remeasure"); return nil }, restoreIO: io, recovery: { seen.append($0) }, mover: count)
        XCTAssertEqual(replay, breakSave ? nil : first)
        XCTAssertEqual(again, breakSave ? .failure(.alreadyUsed) : first)
        XCTAssertEqual(Offer.replay(id: card.id, target: card.target, registration: "P", revision: 1, approve: true,
            current: { nil }, ledger: ledger, recovery: { seen.append($0) }), breakSave ? nil : .failure(.changed))
        XCTAssertEqual(seen, breakSave ? [] : [rows, rows])
        XCTAssertEqual(try Data(contentsOf: ledger.url), bytes)
        XCTAssertEqual(locations, before)
        let actual = [calls.count, moved, writes, restored, try ledger.read().cleaned.count]
        print("R8", fault.rawValue, actual, rows.map(\.state))
        XCTAssertEqual(actual, effects, file: file, line: line)
        XCTAssertEqual(calls, paths)
    }

    func testPartial() throws { try recoveryCase(.occupied, [.pending(.occupied), .notMoved], [2,1,0,0,0]) }
    func testRollback() throws { try recoveryCase(.rollback, [.restored, .notMoved], [2,1,1,1,0]) }
    func testLateOccupant() throws { try recoveryCase(.race, [.pending(.occupied), .notMoved], [2,1,1,0,0]) }
    func testMissing() throws { try recoveryCase(.missing, [.unknown(.missing), .notMoved], [2,1,0,0,0]) }
    func testReplaced() throws { try recoveryCase(.replaced, [.unknown(.replaced), .notMoved], [2,1,0,0,0]) }
    func testUnreadableLocation() throws { try recoveryCase(.unreadable, [.unknown(.failed), .notMoved], [2,1,0,0,0]) }
    func testRestoreFailed() throws { try recoveryCase(.failed, [.pending(.failed), .notMoved], [2,1,1,0,0]) }
    func testRestoreMustBeVerified() throws { try recoveryCase(.falseSuccess, [.pending(.failed), .notMoved], [2,1,1,0,0]) }
    func testThrowAfter() throws { try recoveryCase(.throwAfter, [.moved, .unknown(nil)], [2,2,0,0,0]) }
    func testSaveRollback() throws { try recoveryCase(.saveFailed, [.restored, .restored], [2,2,2,2,0]) }
    func testSaveConflict() throws { try recoveryCase(.lostOnSave, [.pending(.occupied), .restored], [2,2,1,1,0]) }

    func testCorruptConsumptionRecordStopsBeforeMovement() throws {
        let card = try offer()
        try FileManager.default.createDirectory(at: spent.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("invalid".utf8)
        try damaged.write(to: spent.url)
        let io = ResultCleanup.RestoreIO(probe: { _, _ in XCTFail("unexpected probe"); return .unknown },
                                         putBack: { _ in XCTFail("unexpected write"); return false })
        for _ in 0..<2 {
            let result = card.respond(id: card.id, target: card.target, registration: "P", revision: 1, approve: true,
                current: { self.scope }, now: { self.clock }, activity: idle, ledger: ledger, spent: spent,
                free: { _ in XCTFail("unexpected measurement"); return nil }, restoreIO: io,
                recovery: { _ in XCTFail("invented outcome") }, mover: count)
            XCTAssertEqual(result, .failure(.alreadyUsed))
        }
        XCTAssertEqual(try Data(contentsOf: spent.url), damaged)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(try ledger.read().cleaned.isEmpty)
    }
}
