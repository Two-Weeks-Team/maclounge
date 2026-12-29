import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

final class PhoneCacheInvitationTests: XCTestCase {
    private typealias Host = PhoneCacheInvitation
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
        var duringCheck: (() -> Void)?
        var phone = CacheDecision()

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

        func host(supply: Bool = true) -> Host {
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
                    let out = root.appendingPathComponent("virtual-\(moves)")
                    entries[out.path] = entries.removeValue(forKey: url.path)
                    return out
                }, confirm: { [self] in
                    let callback = duringCheck
                    duringCheck = nil
                    callback?()
                    return confirmed && $0.path == root.path
                })
            if supply {
                tools.second = .init(readVolume: { [self] path in
                    guard measured, let fingerprint = entries[path] else { return nil }
                    return .init(path: path, fingerprint: fingerprint,
                                 volume: changedVolume ? UUID() : volume, freeBytes: 0)
                }, measure: { [self] a, phase in
                    .init(operation: a.operation, offer: a.offer, index: a.index, volume: a.volume,
                          phase: phase, at: now, bytes: phase == .before ? 0 : 3)
                }, perform: { [self] a in
                    actions += 1
                    XCTAssertEqual(a.index, 0)
                    XCTAssertEqual(a.volume, volume.uuidString)
                    XCTAssertEqual(entries.removeValue(forKey: a.item.trashed), a.item.fingerprint)
                    return a.operation
                })
            }
            if !supply { return Host(tools: tools, performExactItem: nil) }
            return Host(tools: tools, eligible: { _ in true })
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

    func testOneNewResultGivesOneQuestionButNoAction() throws {
        let f = try Fixture()
        let host = f.host()
        try f.move(host)
        host.settle()
        XCTAssertNil(host.cacheReturn?.question)
        try f.lookup(host)
        f.now += 25
        f.poll(host)
        print("moves", f.moves, "question", host.cacheReturn?.question != nil, "actions", f.actions)
        let first = try XCTUnwrap(host.cacheReturn?.question)
        XCTAssertEqual(first.key.index, 0)
        XCTAssertEqual(first.secondsLeft, 575)
        for _ in 0..<3 {
            f.now += 6
            try f.lookup(host)
            f.poll(host)
            XCTAssertEqual(host.cacheReturn?.question?.key, first.key)
        }
        XCTAssertEqual(f.moves, 1)
        XCTAssertEqual(f.actions, 0)
    }

    private func opened(_ f: Fixture) throws -> Host {
        let h = f.host()
        try f.move(h)
        try f.lookup(h)
        f.poll(h)
        XCTAssertNotNil(h.cacheReturn?.question)
        return h
    }

    func testDeclineAndDuplicateCannotReinviteOrBlockPutBack() throws {
        let f = try Fixture()
        let h = try opened(f)
        let decline = try f.reply(.decline)
        f.send(h, decline)
        f.send(h, decline)
        f.send(h, f.phone.returnRequest)
        f.poll(h)
        XCTAssertEqual(f.phone.secondResult?.state, .cancelled)
        XCTAssertNil(h.cacheReturn?.question)
        XCTAssertTrue(f.phone.putBack(0))
        f.send(h, f.phone.returnRequest)
        XCTAssertEqual(h.cacheReturn?.folders?.first?.state, .putBack)
        XCTAssertEqual(f.restores, 1)
        XCTAssertEqual(f.actions, 0)
    }

    func testSeparateAnswerOnlyOnceEvenAfterResultLostAndRestart() throws {
        let f = try Fixture()
        let h = try opened(f)
        let reply = try f.reply(.approvePermanently)
        XCTAssertEqual(f.actions, 0)
        f.send(h, reply)
        f.send(h, reply)
        let reopened = f.host()
        f.send(reopened, reply)
        f.send(reopened, f.phone.returnRequest)
        f.poll(reopened)
        XCTAssertEqual(reopened.cacheReturn?.secondResult?.state, .completed)
        XCTAssertEqual(reopened.cacheReturn?.secondResult?.deltaBytes, 3)
        XCTAssertNil(reopened.cacheReturn?.question)
        XCTAssertEqual(f.moves, 1)
        XCTAssertEqual(f.actions, 1)
        XCTAssertEqual(f.restores, 0)
        print("explicit D3 and replay, moves", f.moves, "actions", f.actions)
    }

    func testLostAnswerStatusBeforeLateReplyDoesNotAct() throws {
        let f = try Fixture()
        let h = try opened(f)
        let reply = try f.reply(.approvePermanently)
        f.send(h, f.phone.returnRequest)
        f.send(h, reply)
        f.poll(h)
        XCTAssertNil(h.cacheReturn?.question)
        XCTAssertEqual(f.actions, 0)
    }

    func testLaterOrClosingDoesNotGenerateAnotherDecision() throws {
        let f = try Fixture()
        let h = try opened(f)
        let first = try XCTUnwrap(h.cacheReturn?.question)
        f.phone.dismissSecond()
        try f.lookup(h)
        f.poll(h)
        XCTAssertNil(f.phone.secondQuestion(now: 4))
        XCTAssertEqual(h.cacheReturn?.question?.key, first.key)
        f.send(h, nil)
        try f.lookup(h)
        f.poll(h)
        XCTAssertNil(h.cacheReturn?.question)
        XCTAssertTrue(f.phone.canPutBack(0))
        XCTAssertEqual(f.actions, 0)
    }

    func testPlainReadAndReplayAfterRestartCannotInvite() throws {
        let f = try Fixture()
        let answer = try f.move(f.host())
        let h = f.host()
        try f.lookup(h)
        f.poll(h)
        XCTAssertNil(h.cacheReturn?.question)
        h.receive(answer, nil, live: f.live, registration: "P")
        h.settle()
        XCTAssertEqual(h.cacheOutcome?.state, .moved)
        try f.lookup(h)
        f.poll(h)
        XCTAssertNil(h.cacheReturn?.question)
        XCTAssertEqual(f.moves, 1)
        XCTAssertEqual(f.actions, 0)
    }

    func testNoHandlerOrMultipleRowsStillAllowD2() throws {
        for count in [1, 2] {
            let f = try Fixture(count: count)
            let h = f.host(supply: count != 1)
            try f.move(h)
            try f.lookup(h)
            f.poll(h)
            XCTAssertEqual(h.cacheReturn?.folders?.count, count)
            XCTAssertNil(h.cacheReturn?.question)
            XCTAssertTrue(f.phone.putBack(0))
            f.send(h, f.phone.returnRequest)
            XCTAssertEqual(f.restores, 1)
            XCTAssertEqual(f.actions, 0)
        }
    }

    func testInsufficientEvidenceNeverRetriesOnLaterPoll() throws {
        for condition in ["no pair", "volume changed", "no confirmation", "expired", "clock reversed"] {
            let f = try Fixture()
            let h = f.host()
            f.measured = condition != "no pair"
            try f.move(h)
            try f.lookup(h)
            let start = f.now
            f.measured = true
            f.changedVolume = condition == "volume changed"
            f.confirmed = condition != "no confirmation"
            if condition == "expired" { f.now += 600 }
            if condition == "clock reversed" { f.now -= 1 }
            f.poll(h)
            XCTAssertNil(h.cacheReturn?.question, condition)
            f.confirmed = true
            f.changedVolume = false
            f.now = start + 10
            try f.lookup(h)
            f.poll(h)
            XCTAssertNil(h.cacheReturn?.question, condition)
            XCTAssertEqual(f.actions, 0)
        }
    }

    func testDisconnectBeforeFirstAnswerDoesNotCarryOfferAcrossSessions() throws {
        let f = try Fixture()
        let h = f.host()
        let answer = try f.offer(h)
        h.interruptReturns()
        _ = h.cacheOffer
        h.receive(answer, nil, live: f.live, registration: "P")
        h.settle()
        f.phone.receive(offer: nil, outcome: h.cacheOutcome, now: 2, shared: true)
        try f.lookup(h)
        f.poll(h)
        XCTAssertNil(h.cacheReturn?.question)
        XCTAssertEqual(f.actions, 0)
    }

    func testLossOfContinuityDuringCheckCannotPublish() throws {
        for event in ["disconnect", "sharing", "project", "registration", "close"] {
            let f = try Fixture()
            let h = f.host()
            try f.move(h)
            try f.lookup(h)
            f.duringCheck = {
                switch event {
                case "disconnect": h.interruptReturns()
                case "sharing": h.update(nil)
                case "project": h.update(Live(registration: "P", folders: [:]))
                case "registration": h.update(Live(registration: "Q", folders: f.live.folders))
                default: h.receive(nil, nil, live: f.live, registration: "P")
                }
                h.update(f.live)
            }
            f.poll(h)
            XCTAssertNil(f.duringCheck)
            try f.lookup(h)
            f.poll(h)
            XCTAssertNil(h.cacheReturn?.question, event)
            XCTAssertEqual(f.actions, 0)
        }
    }

    func testLateApprovalAfterExpiryChangeWithdrawalOrRestoreIsInert() throws {
        for event in ["expiry", "volume", "project", "withdrawal", "session", "restore"] {
            let f = try Fixture()
            let h = try opened(f)
            var other = f.phone
            let answer = try f.reply(.approvePermanently)
            switch event {
            case "expiry": f.now += 600
            case "volume": f.changedVolume = true
            case "project": f.confirmed = false
            case "withdrawal": h.update(nil)
            case "session": h.interruptReturns()
            default:
                XCTAssertTrue(other.putBack(0))
                f.send(h, other.returnRequest)
                XCTAssertEqual(f.restores, 1)
            }
            f.send(h, answer)
            f.send(h, answer)
            f.poll(h)
            XCTAssertNil(h.cacheReturn?.question, event)
            XCTAssertEqual(f.actions, 0, event)
        }
    }

    func testClosingResultBeforeFirstLookupCannotArmLaterOrdinaryRead() throws {
        let f = try Fixture()
        let h = f.host()
        try f.move(h)
        f.send(h, nil)
        try f.lookup(h)
        f.poll(h)
        XCTAssertNil(h.cacheReturn?.question)
        XCTAssertTrue(f.phone.canPutBack(0))
        XCTAssertEqual(f.actions, 0)
    }

    func testInvitationDoesNotOutliveClockReversalDuringCheck() throws {
        let f = try Fixture()
        let h = f.host()
        try f.move(h)
        try f.lookup(h)
        f.now += 30
        f.duringCheck = { f.now -= 10 }
        f.poll(h)
        XCTAssertNil(h.cacheReturn?.question)
        XCTAssertEqual(f.actions, 0)
    }

    func testFirstAnswerRetransmissionAndLostLookupKeepOneOpportunity() throws {
        let f = try Fixture()
        let h = f.host()
        let first = try f.move(h)
        h.receive(first, nil, live: f.live, registration: "P")
        h.settle()
        try f.lookup(h)
        for _ in 0..<5 { h.prepareInvitation() }
        h.settle()
        let key = try XCTUnwrap(h.cacheReturn?.question?.key)
        try f.lookup(h)
        f.poll(h)
        XCTAssertEqual(h.cacheReturn?.question?.key, key)
        XCTAssertEqual(f.moves, 1)
        XCTAssertEqual(f.actions, 0)
    }

    func testProjectNotConfirmedOnAnswerCannotExecuteEvenIfConfirmationReturns() throws {
        let f = try Fixture()
        let h = try opened(f)
        let approval = try f.reply(.approvePermanently)
        f.confirmed = false
        f.send(h, approval)
        f.confirmed = true
        f.send(h, approval)
        f.send(h, f.phone.returnRequest)
        XCTAssertNil(h.cacheReturn?.question)
        XCTAssertEqual(f.actions, 0)
    }

    func testEvenMatchingStoredSuccessAtSameInstantIsNotANewMove() throws {
        let f = try Fixture()
        let h = f.host()
        let answer = try f.offer(h)
        let entry = try XCTUnwrap(f.entries.first)
        let away = f.root.appendingPathComponent("virtual-1").path
        f.entries = [away: entry.value]
        let row = ResultReceipt.Moved(original: entry.key, trashed: away, fingerprint: entry.value)
        let receipt = CacheReceipt(cache: "fixture", planned: [entry.key], moved: [row], allocated: 0,
                                   regenerated: false, freeBefore: nil, freeAfter: nil, at: f.now)
            .recordingVolumes(offer: answer.offer, pairs: [(
                .init(path: entry.key, fingerprint: entry.value, volume: f.volume, freeBytes: 0),
                .init(path: away, fingerprint: entry.value, volume: f.volume, freeBytes: 0))])
        func object<T: Encodable>(_ value: T) throws -> Any {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        }
        let saved: [String: Any] = [
            "id": answer.offer.uuidString, "target": answer.target, "approve": true,
            "scope": try object(XCTUnwrap(f.live.scope(f.root))),
            "root": try object(XCTUnwrap(PhoneCacheOffer.Root(f.root))),
            "outcome": ["moved": ["_0": try object(receipt)]]
        ]
        let bytes = try JSONSerialization.data(withJSONObject: saved)
        let record: [String: Any] = ["version": 1, "cleaned": [],
                                     "phoneResults": [answer.offer.uuidString: bytes.base64EncodedString()]]
        try JSONSerialization.data(withJSONObject: record).write(to: f.root.appendingPathComponent("record.json"))
        h.receive(answer, nil, live: f.live, registration: "P")
        h.settle()
        XCTAssertEqual(h.cacheOutcome?.state, .moved)
        f.phone.receive(offer: nil, outcome: h.cacheOutcome, now: 2, shared: true)
        try f.lookup(h)
        f.poll(h)
        XCTAssertNil(h.cacheReturn?.question)
        XCTAssertTrue(f.phone.canPutBack(0))
        XCTAssertEqual(f.moves, 0)
        XCTAssertEqual(f.actions, 0)
    }
}
