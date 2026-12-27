import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

final class PhoneCacheExactItemTests: XCTestCase {
    private typealias Host = PhoneCacheExactItem
    private typealias Live = PhoneCacheDesk.Live

    // A real, isolated ledger and synthetic SwiftPM markers. No location ever changes on disk.
    private final class Fixture: @unchecked Sendable {
        let root: URL
        let live: Live
        let volume = UUID()
        var now = Date(timeIntervalSince1970: 4_102_444_800)
        var confirmed = true, changedVolume = false, measured = true
        var moves = 0, actions = 0, restores = 0
        var entries = [String: String]()
        var duringMove: (() -> Void)?
        var afterCall: (() -> Void)?
        var checkTwice = false
        var wrongSample = false
        var decision: UUID?
        var phone = CacheDecision()
        var resultLost = false, wrongResult = false, stillPresent = false
        var atBoundary: (() -> Void)?
        var beforeSample: (() -> Void)?
        var contents: Data? = Data([1])

        init(count: Int = 1) throws {
            let tmp = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
            let base = try XCTUnwrap(BuildCaches.realRoot(URL(fileURLWithPath: tmp)))
            root = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let home = root.appendingPathComponent(".build")
            let config = home.appendingPathComponent("fixture/debug")
            for i in 0..<count {
                let folder = config.appendingPathComponent("item\(i).build")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data([1]).write(to: folder.appendingPathComponent("part"))
                entries[folder.path] = ResultBundles.describe(folder).fingerprint
            }
            try Data("{}".utf8).write(to: home.appendingPathComponent("workspace-state.json"))
            try Data("{}".utf8).write(to: config.appendingPathComponent("description.json"))
            live = Live(registration: "P", folders: ["demo": root.path])
        }

        func host(supply: Bool = true, team: (@Sendable (UUID) -> CacheTeamNote?)? = nil) -> Host {
            let restore = ResultCleanup.RestoreIO(probe: { [self] path, expected in
                guard let actual = entries[path] else { return .absent }
                return actual == expected ? .matching : .different
            }, putBack: { [self] item in
                restores += 1
                entries[item.original] = entries.removeValue(forKey: item.trashed)
                return true
            })
            var tools = PhoneCacheDesk.Tools(now: { self.now }, activity: .init(openFiles: { _ in false },
                working: { _ in false }, reproducible: { _ in true }),
                ledger: CacheLedger(url: root.appendingPathComponent("record.json")),
                spent: SpentApprovals(url: root.appendingPathComponent("spent.json")),
                free: { _ in 98 }, restoreIO: restore, mover: { [self] url in
                    moves += 1
                    duringMove?()
                    let out = root.appendingPathComponent("virtual-\(moves)")
                    entries[out.path] = entries.removeValue(forKey: url.path)
                    return out
                }, confirm: { [self] in
                    return confirmed && $0.path == root.path
                })
            tools.team = team
            if !supply { return Host(tools: tools) }
            let provider = Host.Provider(witness: { [self] _ in contents }, commit: { [self] item, current in
                atBoundary?()
                guard current() else { return nil }
                if checkTwice { XCTAssertFalse(current(), "one operation cannot yield two permits") }
                decision = item.decision
                let a = item.action
                actions += 1
                XCTAssertEqual(item.witness, Data([1]))
                XCTAssertEqual(a.index, 0)
                XCTAssertEqual(a.volume, volume.uuidString)
                XCTAssertEqual(a.item.trashed, root.appendingPathComponent("virtual-1").path)
                XCTAssertEqual(entries[a.item.trashed], a.item.fingerprint)
                if !stillPresent { entries[a.item.trashed] = nil }
                afterCall?()
                return resultLost ? nil : (wrongResult ? UUID() : a.operation)
            })
            return Host(tools: tools, provider: provider, read: { [self] path in
                guard measured, let fingerprint = entries[path] else { return nil }
                return .init(path: path, fingerprint: fingerprint, volume: changedVolume ? UUID() : volume,
                             freeBytes: 0)
            }, measure: { [self] a, phase in
                if phase == .before { beforeSample?() }
                return .init(operation: wrongSample ? UUID() : a.operation, offer: a.offer, index: a.index, volume: a.volume,
                             phase: phase, at: now, bytes: phase == .before ? 0 : 3)
            }, eligible: { _ in true })
        }

        func offer(_ host: Host) throws -> CacheAnswer {
            host.update(live)
            host.searchIfNeeded()
            host.settle()
            let card = try XCTUnwrap(host.cacheOffer)
            phone.receive(offer: card, outcome: nil, now: 0, shared: true)
            return try XCTUnwrap(phone.choose(card, approve: true, now: 1))
        }

        @discardableResult
        func move(_ host: Host) throws -> CacheAnswer {
            let answer = try offer(host)
            host.receive(answer, nil, live: live, registration: "P")
            host.settle()
            let outcome = try XCTUnwrap(host.cacheOutcome)
            XCTAssertEqual(outcome.state, .moved)
            phone.receive(offer: nil, outcome: outcome, now: 2, shared: true)
            return answer
        }

        func send(_ host: Host, _ request: CacheReturnRequest?) {
            host.receive(nil, request, live: live, registration: "P")
            host.settle()
        }

        func lookup(_ host: Host) throws {
            send(host, try XCTUnwrap(phone.returnRequest))
            XCTAssertEqual(host.cacheReturn?.folders?.first?.state, .moved)
        }

        func poll(_ host: Host) {
            host.prepareInvitation()
            host.settle()
            phone.receive(offer: nil, outcome: host.cacheOutcome, now: 3, shared: true, returned: host.cacheReturn)
        }

        func reply(_ choice: CacheSecondReply.Choice) throws -> CacheReturnRequest {
            let key = try XCTUnwrap(phone.secondQuestion(now: 4))
            XCTAssertTrue(phone.chooseSecond(key, choice: choice, now: 4))
            let request = try XCTUnwrap(phone.takeReturnRequest(now: 5))
            return try JSONDecoder().decode(CacheReturnRequest.self, from: JSONEncoder().encode(request))
        }
    }

    func testInvitationChecksNeverTakeThePhonesSingleUseNote() throws {
        final class Outbound: @unchecked Sendable {
            private let lock = NSLock()
            private var next: CacheTeamNote?
            private var calls = 0
            func refresh(_ note: CacheTeamNote) { lock.withLock { next = note; calls = 0 } }
            func take() -> CacheTeamNote? {
                lock.withLock {
                    defer { calls += 1; next = nil }
                    return next
                }
            }
            var count: Int { lock.withLock { calls } }
        }
        let f = try Fixture()
        let pending = Outbound()
        let host = f.host(team: { _ in pending.take() })
        try f.move(host)
        try f.lookup(host)
        let note = CacheTeamNote(parts: [], reading: .init(agent: "watch", movedBytes: 1,
            changeBytes: 0, creditedBytes: 0), owner: nil, advisor: nil)
        pending.refresh(note)
        host.prepareInvitation()
        host.settle()
        XCTAssertEqual(pending.count, 0)
        XCTAssertNotNil(host.cacheReturn?.question)
        XCTAssertEqual(host.cacheOutcome?.team, note)
        XCTAssertEqual(pending.count, 1)
        XCTAssertNil(host.cacheOutcome?.team)
        XCTAssertEqual(f.actions, 0)
    }

    func testMetadataMatchAloneCannotAuthorizeChangedContents() throws {
        let f = try Fixture()
        let h = f.host()
        try f.move(h)
        try f.lookup(h)
        f.poll(h)
        let answer = try f.reply(.approvePermanently)
        f.contents = Data([2]) // Only the independent content witness changes.
        f.send(h, answer)
        print("unchanged metadata, changed content, calls", f.actions)
        XCTAssertEqual(f.actions, 0)
        XCTAssertNotEqual(h.cacheReturn?.secondResult?.state, .completed)
    }

    private func opened(_ f: Fixture) throws -> Host {
        let h = f.host()
        try f.move(h)
        try f.lookup(h)
        f.poll(h)
        XCTAssertNotNil(h.cacheReturn?.question)
        XCTAssertEqual(f.actions, 0)
        return h
    }

    func testExactOperationOnceIncludingStatusAndRelaunch() throws {
        let f = try Fixture()
        let h = try opened(f)
        let answer = try f.reply(.approvePermanently)
        f.send(h, answer)
        f.send(h, answer)
        let next = f.host()
        f.send(next, answer)
        f.send(next, f.phone.returnRequest)
        XCTAssertEqual(next.cacheReturn?.secondResult?.state, .completed)
        XCTAssertEqual(next.cacheReturn?.secondResult?.deltaBytes, 3)
        XCTAssertEqual(f.moves, 1)
        XCTAssertEqual(f.actions, 1)
        XCTAssertEqual(f.decision, answer.second?.key.decision)
        print("one exact simulated operation after duplicate and restart", f.actions)
    }

    func testNoBoundaryNoProofOrMultipleRowsKeepPutBack() throws {
        for mode in ["absent", "nil", "empty", "multiple", "no volume"] {
            let f = try Fixture(count: mode == "multiple" ? 2 : 1)
            if mode == "nil" { f.contents = nil }
            if mode == "empty" { f.contents = Data() }
            f.measured = mode != "no volume"
            let h = f.host(supply: mode != "absent")
            try f.move(h)
            f.contents = Data([1])
            f.measured = true
            try f.lookup(h)
            f.poll(h)
            XCTAssertNil(h.cacheReturn?.question, mode)
            XCTAssertTrue(f.phone.putBack(0))
            f.send(h, f.phone.returnRequest)
            XCTAssertEqual(f.restores, 1)
            XCTAssertEqual(f.actions, 0)
        }
    }

    func testDeclineLaterAndLostAnswerGiveNoAuthority() throws {
        for mode in ["decline", "later", "status"] {
            let f = try Fixture()
            let h = try opened(f)
            switch mode {
            case "decline":
                let reply = try f.reply(.decline)
                f.send(h, reply)
                f.send(h, reply)
                XCTAssertEqual(h.cacheReturn?.secondResult?.state, .cancelled)
            case "later":
                f.phone.dismissSecond()
                f.send(h, f.phone.returnRequest)
            default:
                let late = try f.reply(.approvePermanently)
                f.send(h, f.phone.returnRequest)
                f.send(h, late)
            }
            XCTAssertEqual(f.actions, 0)
        }
    }

    func testDifferentRegistrationOrItemAndRestoreWinBeforeReply() throws {
        for mode in ["other phone", "fingerprint", "volume", "return", "missing", "expired", "wrong decision"] {
            let f = try Fixture()
            let h = try opened(f)
            var restore = f.phone
            var answer = try f.reply(.approvePermanently)
            switch mode {
            case "other phone": h.update(Live(registration: "Q", folders: f.live.folders))
            case "fingerprint": f.entries[f.root.appendingPathComponent("virtual-1").path] = "other"
            case "volume": f.changedVolume = true
            case "return":
                XCTAssertTrue(restore.putBack(0))
                f.send(h, restore.returnRequest)
                XCTAssertEqual(f.restores, 1)
            case "missing": f.entries = [:]
            case "expired": f.now += 600
            default:
                let id = try XCTUnwrap(answer.second?.key.decision)
                let json = String(decoding: try JSONEncoder().encode(answer), as: UTF8.self)
                answer = try JSONDecoder().decode(CacheReturnRequest.self,
                    from: Data(json.replacingOccurrences(of: id.uuidString, with: UUID().uuidString).utf8))
            }
            f.send(h, answer)
            XCTAssertEqual(f.actions, 0, mode)
        }
    }

    func testWithdrawalOrReplacementAtLastCheck() throws {
        for mode in ["pause", "session", "selection", "confirmation", "expired", "witness", "volume", "home", "clock"] {
            let f = try Fixture()
            let h = try opened(f)
            let answer = try f.reply(.approvePermanently)
            var checked = false
            f.atBoundary = {
                checked = true
                switch mode {
                case "pause": h.update(nil); h.update(f.live)
                case "session": h.interruptReturns()
                case "selection": h.update(Live(registration: "P", folders: [:]))
                case "confirmation": f.confirmed = false
                case "expired": f.now += 600
                case "witness": f.contents = nil
                case "volume": f.changedVolume = true
                case "home": f.entries[f.root.appendingPathComponent(".build/fixture/debug/item0.build").path] = "other"
                default: f.now -= 1
                }
            }
            f.send(h, answer)
            f.atBoundary = nil
            f.send(h, answer)
            XCTAssertTrue(checked, mode)
            XCTAssertEqual(f.actions, 0, mode)
            XCTAssertNotEqual(h.cacheReturn?.secondResult?.state, .completed)
        }
    }

    func testContentMismatchAfterBeforeSampleStopsDispatch() throws {
        let f = try Fixture()
        let h = try opened(f)
        f.beforeSample = { f.contents = Data([4]) }
        f.send(h, try f.reply(.approvePermanently))
        f.beforeSample = nil
        XCTAssertEqual(f.actions, 0)
        XCTAssertNotEqual(h.cacheReturn?.secondResult?.state, .completed)
    }

    func testUncertainResultIsNeverRetriedOrCalledSuccess() throws {
        for mode in ["lost", "wrong operation", "still present"] {
            let f = try Fixture()
            let h = try opened(f)
            f.resultLost = mode == "lost"
            f.wrongResult = mode == "wrong operation"
            f.stillPresent = mode == "still present"
            let answer = try f.reply(.approvePermanently)
            f.send(h, answer)
            let next = f.host()
            f.send(next, answer)
            f.send(next, f.phone.returnRequest)
            XCTAssertEqual(next.cacheReturn?.secondResult?.state, .unknown, mode)
            XCTAssertNil(next.cacheReturn?.secondResult?.deltaBytes)
            XCTAssertEqual(f.actions, 1)
        }
    }

    func testContentChangedDuringMoveGivesNoInvitation() throws {
        let f = try Fixture()
        f.duringMove = { f.contents = Data([2]) }
        let h = f.host()
        try f.move(h)
        f.duringMove = nil
        try f.lookup(h)
        f.poll(h)
        XCTAssertNil(h.cacheReturn?.question)
        XCTAssertTrue(f.phone.canPutBack(0))
        XCTAssertEqual(f.actions, 0)
    }

    func testLostContentProofBeforeQuestionKeepsPutBack() throws {
        for stale in [nil, Data([9])] {
            let f = try Fixture()
            let h = f.host()
            try f.move(h)
            try f.lookup(h)
            f.contents = stale
            f.poll(h)
            f.contents = Data([1])
            f.poll(h)
            XCTAssertNil(h.cacheReturn?.question)
            XCTAssertTrue(f.phone.canPutBack(0))
            XCTAssertEqual(f.actions, 0)
        }
    }

    func testMismatchedOperationInSampleCannotReachHandler() throws {
        let f = try Fixture()
        let h = try opened(f)
        f.wrongSample = true
        f.send(h, try f.reply(.approvePermanently))
        XCTAssertEqual(f.actions, 0)
        XCTAssertNotEqual(h.cacheReturn?.secondResult?.state, .completed)
    }

    func testChangedLedgerClaimAtCommitIsNotAuthority() throws {
        for mode in ["operation", "decision", "restore", "another row"] {
            let f = try Fixture()
            let h = try opened(f)
            let answer = try f.reply(.approvePermanently)
            let key = try XCTUnwrap(answer.second?.key)
            var changed = false
            f.atBoundary = {
                do {
                    try CacheLedger(url: f.root.appendingPathComponent("record.json")).update { record in
                        let id = key.offer.uuidString
                        var progress = try XCTUnwrap(record.phoneReturns?[id])
                        let claim = try XCTUnwrap(progress.secondChoices?[key.decision])
                        if mode == "restore" {
                            progress.finished = [0]
                        } else if mode == "another row" {
                            progress.inFlight = [1]
                        } else {
                            let previous = mode == "operation" ? claim.operation : claim.decision
                            let text = String(decoding: try JSONEncoder().encode(claim), as: UTF8.self)
                            let altered = text.replacingOccurrences(of: previous.uuidString, with: UUID().uuidString)
                            progress.secondChoices?[key.decision] = try JSONDecoder().decode(
                                PhoneCacheSecondChoice.Outcome.self, from: Data(altered.utf8))
                        }
                        record.phoneReturns?[id] = progress
                    }
                    changed = true
                } catch { XCTFail("synthetic claim mutation failed") }
            }
            f.send(h, answer)
            f.atBoundary = nil
            f.send(h, answer)
            XCTAssertTrue(changed)
            XCTAssertEqual(f.actions, 0, mode)
            XCTAssertNotEqual(h.cacheReturn?.secondResult?.state, .completed)
        }
    }

    func testOneBoundaryCheckOnly() throws {
        let f = try Fixture()
        let h = try opened(f)
        f.checkTwice = true
        f.send(h, try f.reply(.approvePermanently))
        XCTAssertEqual(f.actions, 1)
    }

    func testLostProjectConfirmationAfterCallCannotBeCalledComplete() throws {
        let f = try Fixture()
        let h = try opened(f)
        f.afterCall = { f.confirmed = false }
        let answer = try f.reply(.approvePermanently)
        f.send(h, answer)
        f.afterCall = nil
        f.confirmed = true
        f.send(h, answer)
        f.send(h, f.phone.returnRequest)
        XCTAssertEqual(f.actions, 1)
        XCTAssertEqual(h.cacheReturn?.secondResult?.state, .unknown)
        XCTAssertNil(h.cacheReturn?.secondResult?.deltaBytes)
    }
}
