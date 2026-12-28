import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

final class CacheTrialRecheckTests: XCTestCase {
    typealias Fixture = CacheTrialFixture

    func testProtectionIsAppliedBeforeRankingAndRecheckedBeforePublication() throws {
        for withdraw in [false, true] {
            let f = try Fixture(["Big", "Small"])
            try f.add(9 * Fixture.day, project: "Big", size: 65_536)
            try f.add(8 * Fixture.day, project: "Small")
            f.excluded.insert("Big")
            if withdraw { f.onPin = { [unowned f] in f.excluded.insert("Small") } }
            let offer = f.search()
            XCTAssertEqual(offer?.project, withdraw ? nil : "Small")
            XCTAssertEqual(f.pins.count, 1)
            XCTAssertEqual(f.holds.isEmpty, !withdraw)
        }
    }

    func testACommitCannotUseTheLastUnobservableC4Number() throws {
        for last in [Int.max - 2, Int.max - 1] {
            let f = try Fixture()
            try f.add(8 * Fixture.day)
            try f.ledger.update { $0.hostSequence = last }
            XCTAssertNil(f.search())
            XCTAssertTrue(f.pins.isEmpty)
            XCTAssertEqual(f.holds, [.stamp])
        }
    }

    func testAuthorityLostDuringReceiptReadIsNotReportedAsMissingMove() throws {
        let f = try Fixture()
        try f.add(8 * Fixture.day)
        let card = try XCTUnwrap(f.search())
        try f.answer(card)
        var checks = 0
        f.onAccess = { [unowned f] purpose in
            guard purpose == .observe else { return }
            checks += 1
            if checks == 2 { f.observing = false }
        }
        XCTAssertEqual(f.reason(card.id), .authority)
    }

    func testTrialHasNoSayInC4ApprovalAndCannotClaimACompleteWatchAfterReturn() throws {
        let f = try Fixture()
        try f.add(8 * Fixture.day)
        let card = try XCTUnwrap(f.search())
        f.available = false
        try f.answer(card)
        XCTAssertEqual(f.host.cacheOutcome?.state, .moved)
        XCTAssertEqual(f.attemptedMoves, 1)
        XCTAssertEqual(f.reason(card.id), .authority)
        f.available = true
        try f.ledger.update { book in
            var progress = CacheRecord.ReturnProgress()
            progress.generation = 1
            progress.inFlight.insert(0)
            book.phoneReturns = [card.id.uuidString: progress]
        }
        XCTAssertTrue(try f.entry(card.id).get().record.sample.interrupted)
        f.open()
        XCTAssertTrue(try f.entry(card.id).get().record.sample.interrupted)
        XCTAssertEqual(f.attemptedMoves, 1)
    }

    func testEarlierWinnerAndStampAreNotReusableAcrossAnInterruptedLook() throws {
        for replacement in [false, true] {
            let f = try Fixture()
            try f.add(8 * Fixture.day)
            f.onPin = { [unowned f] in
                if replacement {
                    f.host.update(.init(registration: f.live.registration, folders: [:]))
                } else {
                    f.host.update(nil)
                }
                f.host.update(f.live)
            }
            XCTAssertNil(f.search())
            let missing = try XCTUnwrap(f.pins.first)
            XCTAssertEqual(f.reason(missing.offer), .unpublished)
            f.onPin = {}
            let fresh = try XCTUnwrap(f.search())
            XCTAssertNotEqual(fresh.id, missing.offer)
            XCTAssertGreaterThan(try XCTUnwrap(f.pins.last?.stamp.sequence), missing.stamp.sequence)
        }
    }

    func testExpiryAndDecisionDuringPinCannotLeakAPreviousSurvey() throws {
        for fault in 0...3 {
            let f = try Fixture()
            try f.add(5 * Fixture.day)
            f.activate()
            f.end = f.tick + 1
            f.onPin = { [unowned f] in
                switch fault {
                case 0: f.now += 0.25
                case 1: f.mode = nil
                case 2: f.alias = "replaced"
                default: f.now += 900
                }
            }
            XCTAssertNil(f.search())
            XCTAssertEqual(f.holds.count, 1)
            XCTAssertEqual(f.pins.count, 1)
            XCTAssertEqual(f.attemptedMoves, 0)
        }
    }

    func testLocalOriginalDistinguishesTheFivePhasesAcrossRelaunch() throws {
        typealias Phase = CacheTrialLink.Original.Phase
        let phases: [(Phase, Int, Int, String?)] = [
            (.baseline, 1, 7, nil), (.trial, 2, 3, nil), (.pending, 2, 7, nil),
            (.keep, 2, 3, "keep"), (.rollback, 1, 7, "rollback")
        ]
        for (phase, current, days, decision) in phases {
            let f = try Fixture()
            let measured = f.now
            f.current = current
            f.days = days
            f.end = phase == .baseline ? nil : phase == .trial ? f.tick + 100 : f.tick
            f.decision = decision
            try f.add(9 * Fixture.day)
            f.onPin = { [unowned f] in f.now += 0.125 }
            let card = try XCTUnwrap(f.search())
            try f.answer(card)
            f.open()
            f.now += 1200
            let local = try f.entry(card.id).get().original
            XCTAssertEqual(local.phase, phase)
            XCTAssertEqual(local.measuredAt, measured.timeIntervalSince1970)
            XCTAssertEqual(local.checkedAt, measured.timeIntervalSince1970 + 0.125)
            XCTAssertEqual(local.days, days)
            XCTAssertEqual(local.version, days == 7 ? 1 : 2)
            XCTAssertEqual(local.current, current)
            XCTAssertEqual(local.sequence, f.sequence)
            XCTAssertEqual(local.idleSeconds, 9 * 86_400)
            XCTAssertEqual(local.proposalSeq, f.pins.first?.stamp.sequence)
        }
    }

    func testProofAtAnotherOfferOrAChangedHostStampCannotSupplyAResult() throws {
        let f = try Fixture()
        try f.add(8 * Fixture.day)
        let card = try XCTUnwrap(f.search())
        try f.answer(card)
        let alien = UUID()
        try Data(contentsOf: f.local(card.id)).write(to: f.local(alien))
        XCTAssertEqual(f.reason(alien), .changed)
        let saved = try Data(contentsOf: f.ledger.url)
        XCTAssertThrowsError(try f.ledger.update { $0.hostStamps?[card.id.uuidString] = nil })
        XCTAssertEqual(try Data(contentsOf: f.ledger.url), saved)
        XCTAssertNil(f.reason(card.id))
        // Reproduce the older writer's missing stamp without weakening v3.
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        legacy["version"] = 1
        legacy.removeValue(forKey: "protectedFields")
        legacy["hostStamps"] = [String: Any]()
        try JSONSerialization.data(withJSONObject: legacy).write(to: f.ledger.url)
        XCTAssertEqual(f.reason(card.id), .noCompleteMove)
    }
}
