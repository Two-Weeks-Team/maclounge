import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

final class CacheMetricBatchTests: XCTestCase {
    typealias Batch = CacheMetricBatch

    private func access(_ f: CacheTrialFixture, pin: PhoneCacheDesk.Proposal,
                        duplicate: Bool = false, requiresPlan: Bool = false) throws -> Batch.Access {
        let job = try XCTUnwrap(f.survey.jobScope(project: f.id))
        let scope = Batch.Scope(device: job.deviceID, registration: f.alias, phone: "phone-alias",
                                grant: job.grant, selection: f.live.revision)
        let item = Batch.Target(original: scope, offer: pin.offer, target: pin.target,
                                project: f.id, requiresPlan: requiresPlan)
        let seq = try XCTUnwrap(f.ledger.read().hostSequence)
        return .init(scope: scope, live: f.live, through: seq,
                     targets: duplicate ? [item, item] : [item], complete: true)
    }

    func testC7AndC8ReadTheSameWholeMoveAndDoNotChangeTheLedger() throws {
        let f = try CacheTrialFixture()
        try f.add(8 * CacheTrialFixture.day)
        try f.add(9 * CacheTrialFixture.day, name: "B.build")
        let card = try XCTUnwrap(f.search())
        let pin = try XCTUnwrap(f.pins.first)
        f.moveDelay = 2
        try f.answer(card)
        let entry = try f.entry(card.id).get()
        let manifest = try access(f, pin: pin, duplicate: true)
        let original = try f.ledger.read()
        let batch = try XCTUnwrap(Batch.read(ledger: f.ledger, survey: f.survey, current: { manifest }))
        XCTAssertEqual(batch.receipts.count, 1)
        let item = try XCTUnwrap(batch.receipts.first)
        XCTAssertEqual(item.sample.rows, 2)
        XCTAssertEqual(item.sample.allocatedBytes, entry.record.sample.allocatedBytes)
        XCTAssertEqual(item.proposed?.at, entry.record.proposed.at)
        XCTAssertEqual(item.proposed?.seq, entry.record.proposed.seq)
        XCTAssertEqual(item.moved?.at, entry.record.moved.at)
        XCTAssertEqual(item.moved?.seq, entry.record.moved.seq)
        XCTAssertEqual(batch.through, entry.record.through)
        let bytes = try JSONEncoder().encode(batch)
        let text = String(decoding: bytes, as: UTF8.self)
        for value in [f.base.path, pin.target, "local-phone", "B.build", "Sample", "workspace", "evidence"] {
            XCTAssertFalse(text.contains(value))
        }
        XCTAssertEqual(try f.ledger.read(), original)
        XCTAssertEqual(f.attemptedMoves, 2)
        let missingPlan = try access(f, pin: pin, requiresPlan: true)
        XCTAssertNil(Batch.read(ledger: f.ledger, survey: f.survey, current: { missingPlan }))
    }

    func testCurrentScopeIsIndependentOfOriginalRegistrationAndWithdrawal() throws {
        let f = try CacheTrialFixture()
        try f.add(7 * CacheTrialFixture.day)
        let card = try XCTUnwrap(f.search())
        let pin = try XCTUnwrap(f.pins.first)
        let pending = try access(f, pin: pin)
        XCTAssertNil(Batch.read(ledger: f.ledger, survey: f.survey, current: { pending }))
        try f.answer(card)
        let live = try access(f, pin: pin)
        let s = live.scope
        let other = Batch.Scope(device: s.device, registration: s.registration,
                                phone: "other", grant: s.grant, selection: s.selection)
        let unknown = Batch.Target(original: s, offer: UUID(), target: pin.target, project: f.id, requiresPlan: false)
        let changed = Batch.Target(original: s, offer: card.id, target: "other", project: f.id, requiresPlan: false)
        for stale in [
            pending,
            .init(scope: other, live: f.live, through: live.through, targets: live.targets, complete: true),
            .init(scope: s, live: f.live, through: live.through, targets: live.targets, complete: false),
            .init(scope: s, live: f.live, through: live.through, targets: live.targets + [unknown], complete: true),
            .init(scope: s, live: f.live, through: live.through, targets: live.targets + [changed], complete: true),
        ] {
            XCTAssertNil(Batch.read(ledger: f.ledger, survey: f.survey, current: { stale }))
        }
        var n = 0
        XCTAssertNil(Batch.read(ledger: f.ledger, survey: f.survey, current: {
            n += 1
            return n > 2 ? nil : live
        }))
        f.survey.update(nil)
        f.survey.update(f.live)
        XCTAssertNil(Batch.read(ledger: f.ledger, survey: f.survey, current: { live }))
    }
}
