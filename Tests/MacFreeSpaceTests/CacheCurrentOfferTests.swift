import Foundation
@testable import MacLoungeKit
import XCTest
@testable import MacFreeSpace

/// Only the desk worker writes the local pins. The driver changes the live selection
/// at a semaphore boundary, then waits for settle before inspecting the result.
final class CacheCurrentOfferTests: XCTestCase {
    private final class Pause: @unchecked Sendable {
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        func stop() {
            entered.signal()
            XCTAssertEqual(resume.wait(timeout: .now() + 10), .success)
        }
    }

    private final class Run: @unchecked Sendable {
        typealias Reply = @Sendable (CacheTeamLink.Reply?) -> Void
        let f: CacheTrialFixture
        let trial: Bool
        var keys: [CacheTeamLink.Key] = []
        var answers: [Reply] = []
        var queries: [CacheTeamLink.Key] = []
        var pendingNote: Reply?
        var entered: XCTestExpectation?
        var before: () -> Void = {}
        var after: () -> Void = {}
        lazy var link = CacheTeamLink { [unowned self] action, key, reply in
            switch action {
            case "proposed":
                XCTAssertNil(f.host.cacheOffer, "the phone cannot read the card before the team is notified")
                XCTAssertEqual((try? f.ledger.read())?.hostSequence, key.seq)
                let saved = UUID(uuidString: key.offer).map { FileManager.default.fileExists(atPath: f.local($0).path) }
                XCTAssertEqual(saved == true, trial)
                print("before delivery", key.seq, "trial", trial, "fact", saved == true, "card", f.host.cacheOffer != nil)
                keys.append(key)
                answers.append(reply)
            case "team":
                queries.append(key)
                if let entered {
                    pendingNote = reply
                    entered.fulfill()
                    return
                }
                reply(.init(ready: nil, row: nil, note: .init(parts: [], reading: nil, owner: nil, advisor: nil)))
            default:
                XCTFail("unexpected work")
                reply(nil)
            }
        }

        init(trial: Bool = false) throws {
            self.trial = trial
            let f = try CacheTrialFixture()
            self.f = f
            try f.add(9 * CacheTrialFixture.day)
            let activity = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true })
            var tools = PhoneCacheDesk.Tools(now: { [unowned f] in f.now }, activity: activity, ledger: f.ledger,
                spent: .init(url: f.base.appendingPathComponent("no-approvals")), free: { _ in 100 },
                mover: { _ in XCTFail("no moves"); throw ResultCleanup.Held.changed })
            tools.survey = f.survey
            tools.trial = trial ? f.link : nil
            link.attach(to: &tools)
            let pin = try XCTUnwrap(tools.proposed)
            tools.proposed = { [unowned self, unowned f] proposal in
                XCTAssertNil(f.host.cacheOffer)
                XCTAssertEqual((try? f.ledger.read())?.hostSequence, proposal.stamp.sequence)
                f.pins.append(proposal)
                before()
                pin(proposal)
                after()
            }
            f.host = PhoneCacheExactItem(tools: tools, provider: nil, read: { _ in nil },
                measure: { _, _ in XCTFail(); return nil }, eligible: PhoneCacheDesk.eligible)
            f.host.update(f.live)
        }

        func duringPin(beforeAttach: Bool, _ change: () -> Void) throws {
            let priorPins = f.pins.count
            let pause = Pause()
            if beforeAttach { before = pause.stop } else { after = pause.stop }
            f.host.searchIfNeeded()
            XCTAssertEqual(pause.entered.wait(timeout: .now() + 10), .success)
            XCTAssertNil(f.host.cacheOffer)
            change()
            pause.resume.signal()
            f.host.settle()
            before = {}
            after = {}
            XCTAssertEqual(f.pins.count, priorPins + 1)
            XCTAssertTrue(try f.ledger.read().cleaned.isEmpty)
            print("after pin", beforeAttach ? "before attach" : "after attach",
                  "trial", trial, "card", f.host.cacheOffer != nil, "sends", keys.count)
        }
    }

    func testNormalOneNotificationBeforeDisplayAfterTrialStorage() throws {
        for trial in [false, true] {
            let r = try Run(trial: trial)
            if trial {
                r.after = { [unowned r] in
                    XCTAssertTrue(r.keys.isEmpty, "only the local copy may precede the trial fact")
                }
            }
            let card = try XCTUnwrap(r.f.search())
            XCTAssertEqual(r.f.search()?.id, card.id)
            XCTAssertEqual(r.keys, [try XCTUnwrap(CacheTeamLink.Key(try XCTUnwrap(r.f.pins.first)))])
            XCTAssertEqual(r.keys.first?.offer, card.id.uuidString.lowercased())
            XCTAssertEqual(FileManager.default.fileExists(atPath: r.f.local(card.id).path), trial)
        }
    }

    func testSharingAndRegistrationCannotRebindAnEarlierStamp() async throws {
        for before in [false, true] {
            for change in ["sharing", "deselect", "registration"] {
                let r = try Run()
                try r.duringPin(beforeAttach: before) {
                    r.link.reset()
                    switch change {
                    case "sharing": r.f.host.update(nil)
                    case "deselect": r.f.host.update(.init(registration: r.f.live.registration, folders: [:]))
                    default: r.f.host.update(.init(registration: "replacement", folders: r.f.live.folders))
                    }
                    r.f.host.update(r.f.live)
                }
                XCTAssertNil(r.f.host.cacheOffer)
                print("withdrawn", change, "sends", r.keys.count, "pending answers", r.answers.count)
                XCTAssertTrue(r.keys.isEmpty, change)
                r.answers.first?(.init(ready: true, row: nil, note: nil))
                await r.link.refresh()
                XCTAssertTrue(r.queries.isEmpty, change)
                let new = try XCTUnwrap(r.f.search())
                XCTAssertEqual(r.keys.map(\.offer), [new.id.uuidString.lowercased()])
                XCTAssertGreaterThan(try XCTUnwrap(r.keys.last?.seq), try XCTUnwrap(r.f.pins.first?.stamp.sequence))
            }
        }
    }

    func testProjectReplyInvalidatesQueuedTrialEvenWhenTheSameFoldersReturn() throws {
        for stop in [false, true] {
            let r = try Run(trial: true)
            let f = r.f
            f.activate()
            let old = try XCTUnwrap(f.search())
            var phone = CacheDecision()
            phone.receive(offer: old, outcome: nil, now: 0, shared: true)
            let answer = try XCTUnwrap(phone.choose(old, approve: true, now: 1))
            let question = try XCTUnwrap(f.keeper.question)
            let selection = ProjectAnswer(question: question.id, reading: stop ? [] : question.reading)
            let status = PhoneStatus(action: nil, projectAnswer: selection, cacheAnswer: answer)
            let tag = f.live.registration
            func current(_ reply: PhoneStatus? = nil) -> PhoneCacheDesk.Live? {
                .current(registration: tag, folders: f.keeper.cacheFolders(in: f.rows),
                         diskShared: true, sharing: .receive, reply: reply)
            }

            // A fresh look has pinned its candidate but has not saved a trial fact or notified the team.
            f.host.update(nil)
            f.host.update(current())
            try r.duringPin(beforeAttach: false) {
                XCTAssertEqual(f.keeper.receive(selection), .saved)
                XCTAssertEqual(current(), stop ? nil : f.live)
                f.host.receive(status.cacheAnswer, status.cacheReturn, live: current(status), registration: tag)
                XCTAssertNil(f.survey.jobScope(project: f.id))
                // Even an identical selection on the very next poll cannot revive this look.
                f.host.update(current())
            }
            let interrupted = try XCTUnwrap(f.pins.last)
            XCTAssertNotEqual(old.id, interrupted.offer)
            XCTAssertEqual(try f.ledger.read().hostSequence, interrupted.stamp.sequence)
            XCTAssertFalse(FileManager.default.fileExists(atPath: f.local(interrupted.offer).path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: f.local(old.id).path))
            XCTAssertNil(f.host.cacheOffer)
            XCTAssertNil(f.host.cacheOutcome)
            XCTAssertEqual(r.keys.map(\.offer), [old.id.uuidString.lowercased()])
            XCTAssertTrue(r.queries.isEmpty)
            if stop {
                XCTAssertNil(f.search())
                XCTAssertEqual(f.pins.count, 2)
            } else {
                let fresh = try XCTUnwrap(f.search())
                XCTAssertNotEqual(fresh.id, interrupted.offer)
                XCTAssertNotEqual(fresh.id, old.id)
                XCTAssertEqual(r.keys.count, 2)
                XCTAssertEqual(r.keys.last?.offer, fresh.id.uuidString.lowercased())
                XCTAssertGreaterThan(try XCTUnwrap(r.keys.last?.seq), interrupted.stamp.sequence)
            }
        }
    }

    func testBusyDeskCannotSubmitAnUnadoptedProposal() throws {
        let r = try Run()
        try r.duringPin(beforeAttach: true) {
            let old = CacheAnswer(offer: UUID(), target: "old", revision: r.f.live.revision, approve: false)
            r.f.host.receive(old, nil, live: r.f.live, registration: r.f.live.registration)
        }
        XCTAssertNil(r.f.host.cacheOffer)
        XCTAssertTrue(r.keys.isEmpty)
    }

    func testAConnectionResetCannotBeUndoneByTheWorker() throws {
        let r = try Run()
        try r.duringPin(beforeAttach: true) {
            r.link.reset()
            r.f.host.interruptReturns()
        }
        XCTAssertTrue(r.keys.isEmpty)
        // A connection break interrupts C5 and returns, without revoking C4 permission.
        let earlier = try XCTUnwrap(r.f.host.cacheOffer)
        XCTAssertEqual(r.f.search()?.id, earlier.id)
        XCTAssertTrue(r.keys.isEmpty)
        r.f.host.update(nil)
        r.f.host.update(r.f.live)
        let fresh = try XCTUnwrap(r.f.search())
        XCTAssertEqual(r.keys.map(\.offer), [fresh.id.uuidString.lowercased()])
    }

    func testUnstoredProposalNumberOrTrialFactCannotReachTheTeam() throws {
        for trial in [false, true] {
            let r = try Run(trial: trial)
            try r.f.ledger.update { $0.hostSequence = 0 }
            XCTAssertEqual(r.f.search() == nil, trial)
            XCTAssertTrue(r.keys.isEmpty)
        }
        let r = try Run(trial: true)
        try Data("obstruction".utf8).write(to: r.f.folder)
        XCTAssertNil(r.f.search())
        XCTAssertEqual(r.f.holds, [.storage])
        XCTAssertTrue(r.keys.isEmpty)
    }

    func testLastTrialCheckMustStillAcceptTheOriginalSelection() throws {
        let r = try Run(trial: true)
        r.f.onAccess = { [unowned r] _ in
            if let pin = r.f.pins.first, FileManager.default.fileExists(atPath: r.f.local(pin.offer).path) {
                r.f.available = false
            }
        }
        XCTAssertNil(r.f.search())
        XCTAssertFalse(r.f.available)
        XCTAssertEqual(r.f.holds, [.authority])
        XCTAssertTrue(r.keys.isEmpty)
    }

    func testAReplyAfterTheCurrentProjectWasReplacedCannotArmTheTeam() async throws {
        let r = try Run()
        let card = try XCTUnwrap(r.f.search())
        let reply = try XCTUnwrap(r.answers.first)
        let folders = ProjectReadingKeeper.CacheFolders(registration: r.f.live.registration,
            paths: r.f.live.folders, bindings: [r.f.id: "other"])
        r.f.host.update(.init(registration: r.f.live.registration, folders: folders))
        XCTAssertNil(r.f.host.cacheOffer)
        print("before replaced-project reply", "card", r.f.host.cacheOffer != nil, "sends", r.keys.count)
        reply(.init(ready: true, row: nil, note: nil))
        await r.link.refresh()
        XCTAssertTrue(r.queries.isEmpty)
        XCTAssertNil(r.link.note(card.id))
    }

    func testChangingOnlyTheProjectBindingDropsAnInFlightExplanation() async throws {
        let r = try Run()
        let card = try XCTUnwrap(r.f.search())
        try XCTUnwrap(r.answers.first)(.init(ready: true, row: nil, note: nil))
        let entered = expectation(description: "the explanation is in flight")
        r.entered = entered
        let asking = Task { await r.link.refresh() }
        await fulfillment(of: [entered], timeout: 5)
        let finish = try XCTUnwrap(r.pendingNote)
        r.entered = nil

        // An updated catalog can change the project behind the same selected path.
        let folders = ProjectReadingKeeper.CacheFolders(registration: r.f.live.registration,
            paths: r.f.live.folders, bindings: [r.f.id: "replacement"])
        r.f.host.update(.init(registration: r.f.live.registration, folders: folders))
        XCTAssertNil(r.f.host.cacheOffer)
        finish(.init(ready: nil, row: nil, note: .init(parts: [], reading: nil, owner: nil, advisor: nil)))
        await asking.value
        XCTAssertNil(r.link.note(card.id))
        await r.link.refresh()
        XCTAssertEqual(r.queries.count, 1, "no more requests for the previous project")
        XCTAssertNil(r.link.note(card.id))
    }

    func testPendingExplanationCannotOverwriteTheNewTeamsNote() async throws {
        let r = try Run()
        let old = try XCTUnwrap(r.f.search())
        try XCTUnwrap(r.answers.first)(.init(ready: true, row: nil, note: nil))
        let entered = expectation(description: "the previous team's explanation is in flight")
        r.entered = entered
        let asking = Task { await r.link.refresh() }
        await fulfillment(of: [entered], timeout: 5)
        let finish = try XCTUnwrap(r.pendingNote)
        r.entered = nil
        r.link.reset()
        r.f.host.update(nil)
        r.f.host.update(r.f.live)
        let next = try XCTUnwrap(r.f.search())
        try XCTUnwrap(r.answers.last)(.init(ready: true, row: nil, note: nil))
        await r.link.refresh()
        print("before old note", "current card", r.f.host.cacheOffer?.id == next.id, "queries", r.queries.count)
        let previous = CacheTeamNote(parts: [.init(agent: "earlier", role: .researcher)],
                                     reading: nil, owner: nil, advisor: nil)
        finish(.init(ready: nil, row: nil, note: previous))
        await asking.value
        XCTAssertEqual(r.queries.map(\.offer), [old.id, next.id].map { $0.uuidString.lowercased() })
        XCTAssertNil(r.link.note(old.id))
        XCTAssertEqual(r.link.note(next.id)?.parts, [])
        XCTAssertNil(r.link.note(next.id))
    }

    func testLateFirstReplyCannotChangeTheNextTeam() async throws {
        let r = try Run()
        let old = try XCTUnwrap(r.f.search())
        let first = try XCTUnwrap(r.answers.first)
        r.link.reset()
        r.f.host.update(nil)
        r.f.host.update(r.f.live)
        let new = try XCTUnwrap(r.f.search())
        XCTAssertNotEqual(old.id, new.id)
        XCTAssertEqual(r.keys.count, 2)
        print("before old reply", "current card", r.f.host.cacheOffer?.id == new.id, "sends", r.keys.count)
        first(.init(ready: true, row: nil, note: nil))
        await r.link.refresh()
        XCTAssertTrue(r.queries.isEmpty)
        try XCTUnwrap(r.answers.last)(.init(ready: true, row: nil, note: nil))
        await r.link.refresh()
        XCTAssertNil(r.link.note(old.id))
        XCTAssertNotNil(r.link.note(new.id))
        XCTAssertNil(r.link.note(new.id))
        XCTAssertEqual(r.queries.map(\.offer), [new.id.uuidString.lowercased()])
    }
}
