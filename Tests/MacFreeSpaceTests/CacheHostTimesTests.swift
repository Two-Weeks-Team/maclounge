import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

/// The times and order this Mac keeps for an offer, its move and each put back, read from its own clock only when
/// it saw the step happen. Synthetic SwiftPM markers on disk; every move and put back is a dictionary operation.
final class CacheHostTimesTests: XCTestCase {
    private typealias Host = PhoneCacheExactItem
    private typealias Live = PhoneCacheDesk.Live

    private final class Fixture: @unchecked Sendable {
        let root: URL
        var live: Live?
        let volume = UUID()
        var now = Date(timeIntervalSince1970: 4_102_444_800)
        var moves = 0, restores = 0, readings = 0
        var entries = [String: String]()
        var putBackWrites = true
        var phone = CacheDecision()
        var ledger: CacheLedger { CacheLedger(url: root.appendingPathComponent("record.json")) }

        init() throws {
            let tmp = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
            let base = try XCTUnwrap(BuildCaches.realRoot(URL(fileURLWithPath: tmp)))
            root = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let home = root.appendingPathComponent(".build")
            let config = home.appendingPathComponent("fixture/debug")
            let folder = config.appendingPathComponent("item.build")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1]).write(to: folder.appendingPathComponent("part"))
            entries[folder.path] = ResultBundles.describe(folder).fingerprint
            try Data("{}".utf8).write(to: home.appendingPathComponent("workspace-state.json"))
            try Data("{}".utf8).write(to: config.appendingPathComponent("description.json"))
            live = Live(registration: "P", folders: ["demo": root.path])
        }

        var tools: PhoneCacheDesk.Tools {
            let restore = ResultCleanup.RestoreIO(probe: { [self] path, expected in
                guard let actual = entries[path] else { return .absent }
                return actual == expected ? .matching : .different
            }, putBack: { [self] item in
                restores += 1
                guard putBackWrites else { return false }
                now += 7
                entries[item.original] = entries.removeValue(forKey: item.trashed)
                return true
            })
            return PhoneCacheDesk.Tools(now: { self.now }, activity: .init(openFiles: { _ in false },
                working: { _ in false }, reproducible: { _ in true }), ledger: ledger,
                spent: SpentApprovals(url: root.appendingPathComponent("spent.json")),
                free: { _ in 98 }, restoreIO: restore, mover: { [self] url in
                    moves += 1
                    now += 5
                    let out = root.appendingPathComponent("virtual-\(moves)")
                    entries[out.path] = entries.removeValue(forKey: url.path)
                    return out
                }, confirm: { [self] in $0.path == root.path })
        }

        /// The app's owner, with no handler for the separate choice, and a synthetic same-volume reader.
        func host() -> Host {
            Host(tools: tools, provider: nil, read: { [self] path in
                readings += 1
                guard let fingerprint = entries[path] else { return nil }
                return .init(path: path, fingerprint: fingerprint, volume: volume, freeBytes: path.hasSuffix(".build") ? 10 : 25)
            }, measure: { _, _ in XCTFail("no separate choice without a handler"); return nil }, eligible: { _ in true })
        }

        func offer(_ host: Host) throws -> (CacheOffer, Date) {
            host.update(live)
            let made = now
            host.searchIfNeeded()
            host.settle()
            let card = try XCTUnwrap(host.cacheOffer)
            phone.receive(offer: card, outcome: nil, now: 0, shared: true)
            return (card, made)
        }

        func answer(_ host: Host, _ answer: CacheAnswer?) {
            host.receive(answer, nil, live: live, registration: "P")
            host.settle()
            host.prepareInvitation()
            host.settle()
        }

        func send(_ host: Host, _ request: CacheReturnRequest?) {
            host.receive(nil, request, live: live, registration: "P")
            host.settle()
            host.prepareInvitation()
            host.settle()
            phone.receive(offer: nil, outcome: host.cacheOutcome, now: 3, shared: true, returned: host.cacheReturn)
        }

        func times(_ a: CacheAnswer) throws -> CacheHostTimes? {
            try ledger.read().hostTimes(offer: a.offer, target: a.target, revision: a.revision, registration: "P")
        }
    }

    private func moved(_ f: Fixture, _ h: Host) throws -> (CacheAnswer, Date) {
        let (card, made) = try f.offer(h)
        let a = try XCTUnwrap(f.phone.choose(card, approve: true, now: 1))
        f.answer(h, a)
        let outcome = try XCTUnwrap(h.cacheOutcome)
        XCTAssertEqual(outcome.state, .moved)
        f.phone.receive(offer: nil, outcome: outcome, now: 2, shared: true)
        return (a, made)
    }

    func testMoveKeepsWhenThisMacMadeTheOfferAndFinishedTheMove() throws {
        let f = try Fixture()
        let (a, made) = try moved(f, f.host())
        let times = try XCTUnwrap(try f.times(a))
        XCTAssertEqual(times.proposed?.at, made)
        XCTAssertEqual(times.moved?.at, made.addingTimeInterval(5), "after the folder landed, not the time before")
        let proposed = try XCTUnwrap(times.proposed?.sequence), finished = try XCTUnwrap(times.moved?.sequence)
        XCTAssertLessThan(proposed, finished)
        XCTAssertNil(times.restored)
        let receipt = try XCTUnwrap(PhoneCacheOffer.returnSource(in: try f.ledger.read(), id: a.offer, target: a.target,
                                                                 revision: a.revision, registration: "P")).receipt
        XCTAssertEqual(receipt.at, made, "the receipt's own time stays the time before the move")
        print("proposed", proposed, "moved", finished)
    }

    func testMovesKeepSameVolumeReadingsWithoutAHandlerForTheSeparateChoice() throws {
        let f = try Fixture()
        let h = f.host()
        let (a, _) = try moved(f, h)
        let receipt = try XCTUnwrap(PhoneCacheOffer.returnSource(in: try f.ledger.read(), id: a.offer, target: a.target,
                                                                 revision: a.revision, registration: "P")).receipt
        let row = try XCTUnwrap(receipt.measurement(offer: a.offer, index: 0))
        XCTAssertEqual(row.before.volume, f.volume)
        XCTAssertEqual(row.after.volume, f.volume)
        XCTAssertEqual(row.change, 15)
        XCTAssertEqual(receipt.freeBefore, 10)
        XCTAssertEqual(receipt.freeAfter, 25)
        // The readings grant nothing: no question about the moved folder is asked.
        f.send(h, try XCTUnwrap(f.phone.returnRequest))
        XCTAssertEqual(h.cacheReturn?.folders?.first?.state, .moved)
        XCTAssertNil(h.cacheReturn?.question)
        print("readings", f.readings, "change", row.change)
    }

    func testReplayRestartAndLookupsNeverFillOrMoveTheTimes() throws {
        let f = try Fixture()
        let (a, _) = try moved(f, f.host())
        let before = try f.ledger.read()
        f.now += 3600
        // The same answer again, a restarted Mac and a lookup with nothing chosen only read.
        let again = f.host()
        f.answer(again, a)
        XCTAssertEqual(again.cacheOutcome?.state, .moved)
        f.send(again, try XCTUnwrap(f.phone.returnRequest))
        XCTAssertEqual(again.cacheReturn?.folders?.first?.state, .moved)
        XCTAssertEqual(try f.ledger.read(), before)
        XCTAssertEqual(f.moves, 1)
    }

    func testKeptExpiredOrChangedAnswersKeepNoTimes() throws {
        for mode in ["keep", "expired", "withdrawn"] {
            let f = try Fixture()
            let h = f.host()
            let (card, _) = try f.offer(h)
            let a = try XCTUnwrap(f.phone.choose(card, approve: mode != "keep", now: 1))
            if mode == "expired" { f.now += 601 }
            if mode == "withdrawn" { f.live = nil }
            f.answer(h, a)
            let record = try f.ledger.read()
            XCTAssertNil(record.hostTimes(offer: a.offer, target: a.target, revision: a.revision, registration: "P"), mode)
            XCTAssertNil(record.hostStamps?[a.offer.uuidString], mode)
            XCTAssertEqual(f.moves, 0, mode)
            print(mode, "sequence used by the offer", record.hostSequence ?? 0)
        }
    }

    func testPutBackTimeOnlyWhenThisMacWroteItAndSawItHome() throws {
        let f = try Fixture()
        let h = f.host()
        let (a, _) = try moved(f, h)
        f.send(h, try XCTUnwrap(f.phone.returnRequest))
        XCTAssertTrue(f.phone.putBack(0))
        let started = f.now
        f.send(h, try XCTUnwrap(f.phone.returnRequest))
        XCTAssertEqual(f.restores, 1)
        let times = try XCTUnwrap(try f.times(a))
        let back = try XCTUnwrap(times.restored?[0])
        XCTAssertEqual(back.at, started.addingTimeInterval(7))
        XCTAssertGreaterThan(back.sequence, try XCTUnwrap(times.moved?.sequence))
        // Asking again, or after a restart, reads the same time; nothing more goes back.
        let saved = try f.ledger.read()
        f.now += 60
        f.send(f.host(), try XCTUnwrap(f.phone.returnRequest))
        XCTAssertEqual(try f.ledger.read(), saved)
        XCTAssertEqual(f.restores, 1)
    }

    func testFailedPutBackOrOneFoundHomeHasNoTime() throws {
        for mode in ["failed", "found home"] {
            let f = try Fixture()
            let h = f.host()
            let (a, _) = try moved(f, h)
            f.send(h, try XCTUnwrap(f.phone.returnRequest))
            XCTAssertTrue(f.phone.putBack(0), mode)
            if mode == "failed" { f.putBackWrites = false }
            if mode == "found home" {
                // Someone else put it back: this Mac did not, and cannot say when.
                let item = try XCTUnwrap(PhoneCacheOffer.returnSource(in: try f.ledger.read(), id: a.offer, target: a.target,
                                                                      revision: a.revision, registration: "P")).receipt.moved[0]
                f.entries[item.original] = f.entries.removeValue(forKey: item.trashed)
            }
            f.send(h, try XCTUnwrap(f.phone.returnRequest))
            let times = try XCTUnwrap(try f.times(a), mode)
            XCTAssertNil(times.restored, mode)
            XCTAssertNotNil(times.moved, mode)
        }
    }

    func testOldLedgerReadsUnknownAndIsNeverFilledIn() throws {
        let f = try Fixture()
        let h = f.host()
        let (a, _) = try moved(f, h)
        // A ledger written before these fields: the same receipt without times or order.
        try f.ledger.update { r in
            r.hostStamps = nil
            r.hostSequence = nil
        }
        XCTAssertEqual(try f.times(a), CacheHostTimes(), "readable, every time unknown")
        f.send(h, try XCTUnwrap(f.phone.returnRequest))
        XCTAssertEqual(try f.times(a), CacheHostTimes())
        XCTAssertTrue(f.phone.putBack(0))
        f.send(h, try XCTUnwrap(f.phone.returnRequest))
        let times = try XCTUnwrap(try f.times(a))
        XCTAssertNil(times.proposed)
        XCTAssertNil(times.moved)
        XCTAssertEqual(times.restored?[0]?.sequence, 1, "a new step is kept; earlier ones stay unknown")
        XCTAssertNil(try f.ledger.read().hostTimes(offer: a.offer, target: a.target, revision: a.revision,
                                                    registration: "Q"), "another registration reads nothing")
    }

    /// The order MacLink follows on each authenticated reply, for one owner with no handler.
    func testAppOwnerOrderAcrossDuplicateLossReauthAndWithdrawal() throws {
        let f = try Fixture()
        let h = f.host()
        let (card, _) = try f.offer(h)
        let a = try XCTUnwrap(f.phone.choose(card, approve: true, now: 1))
        f.answer(h, a)
        // The reply was lost: the iPhone sends the same answer again; nothing moves twice.
        f.answer(h, a)
        XCTAssertEqual(h.cacheOutcome?.state, .moved)
        XCTAssertEqual(f.moves, 1)
        f.phone.receive(offer: nil, outcome: h.cacheOutcome, now: 2, shared: true)
        // Reauthentication on the same route: anything from before is dropped before this reply is read.
        XCTAssertTrue(PhoneCacheSession.breaks(previous: .wifi, route: .wifi, lastSeen: 10, now: 16))
        h.interruptReturns()
        f.send(h, try XCTUnwrap(f.phone.returnRequest))
        XCTAssertEqual(h.cacheReturn?.folders?.first?.state, .moved)
        XCTAssertNil(h.cacheReturn?.question)
        // Withdrawal of sharing between two polls: the lookup and a put back go nowhere.
        XCTAssertTrue(f.phone.putBack(0))
        let request = try XCTUnwrap(f.phone.returnRequest)
        h.update(nil)
        f.live = nil
        f.send(h, request)
        XCTAssertEqual(f.restores, 0)
        XCTAssertNil(try f.times(a)?.restored)
    }

    func testSessionBreaksOnRouteChangeOrLostConnectionOnly() {
        XCTAssertFalse(PhoneCacheSession.breaks(previous: .usb, route: .usb, lastSeen: 10, now: 11))
        XCTAssertFalse(PhoneCacheSession.breaks(previous: .wifi, route: .wifi, lastSeen: 10, now: 14.9))
        XCTAssertTrue(PhoneCacheSession.breaks(previous: .wifi, route: .wifi, lastSeen: 10, now: 15))
        XCTAssertTrue(PhoneCacheSession.breaks(previous: .usb, route: .wifi, lastSeen: 10, now: 11))
        XCTAssertTrue(PhoneCacheSession.breaks(previous: nil, route: .usb, lastSeen: nil, now: 1))
    }
}
