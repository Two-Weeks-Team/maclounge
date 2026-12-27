import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

extension CacheTrialFixture {
    func answer(_ card: CacheOffer, approve: Bool = true) throws {
        var phone = CacheDecision()
        phone.receive(offer: card, outcome: nil, now: 0, shared: true)
        let reply = try XCTUnwrap(phone.choose(card, approve: approve, now: 1))
        host.receive(reply, nil, live: live, registration: live.registration)
        host.settle()
    }

    func entry(_ offer: UUID) -> Result<CacheTrialLink.Entry, CacheTrialLink.Hold> {
        link.entry(offer: offer, project: id, survey: survey, ledger: ledger, at: now)
    }

    func reason(_ offer: UUID) -> CacheTrialLink.Hold? {
        if case let .failure(why) = entry(offer) { return why }
        return nil
    }

    func local(_ offer: UUID) -> URL {
        folder.appendingPathComponent(offer.uuidString + ".json")
    }
}

final class CacheTrialObservationTests: XCTestCase {
    typealias Fixture = CacheTrialFixture

    func testOneObservationForManyRowsWithExactProposalTimeAndLaterCompletion() throws {
        let f = try Fixture()
        f.activate()
        let measured = f.now
        try f.add(8 * Fixture.day)
        try f.add(3 * Fixture.day + 0.25, name: "B.build")
        f.onPin = { [unowned f] in f.now += 0.125 }
        let card = try XCTUnwrap(f.search())
        XCTAssertEqual(f.reason(card.id), .noCompleteMove)
        let pin = try XCTUnwrap(f.pins.first)
        XCTAssertEqual(pin.stamp.at, measured)
        f.now += 2
        f.moveDelay = 3
        try f.answer(card)
        XCTAssertEqual(f.attemptedMoves, 2)
        XCTAssertEqual(f.host.cacheOutcome?.state, .moved)
        XCTAssertNotNil(try f.ledger.read().hostStamps?[card.id.uuidString]?.moved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.local(card.id).path))
        let first = try XCTUnwrap(try? f.entry(card.id).get())
        XCTAssertEqual(first.record.sample.rows, 2)
        XCTAssertEqual(first.record.sample.allocatedBytes, card.allocated)
        XCTAssertFalse(first.record.sample.interrupted)
        XCTAssertEqual(first.record.sample.offer, card.id)
        XCTAssertEqual(first.audit.idleSeconds, 259_200)
        XCTAssertEqual(first.audit.version, 2)
        XCTAssertEqual(first.audit.offer, pin.offer)
        XCTAssertEqual(first.audit.proposalSeq, pin.stamp.sequence)
        XCTAssertEqual(first.audit.proposedAt, Int(measured.timeIntervalSince1970))
        XCTAssertEqual(first.record.proposed.at, first.audit.proposedAt)
        XCTAssertEqual(first.record.moved.at, f.tick)
        XCTAssertEqual(first.record.moved.at - first.record.proposed.at, 8)
        XCTAssertGreaterThan(first.record.moved.seq, first.record.proposed.seq)
        let attrs = try FileManager.default.attributesOfItem(atPath: f.local(card.id).path)
        XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
        let data = try Data(contentsOf: f.local(card.id))
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(saved["measuredAt"] as? Double, measured.timeIntervalSince1970)
        XCTAssertEqual(saved["checkedAt"] as? Double, measured.timeIntervalSince1970 + 0.125)
        XCTAssertEqual(saved["days"] as? Int, 3)
        XCTAssertEqual(saved["version"] as? Int, 2)
        for secret in [f.base.path, "Sample", "local-phone", "alias", "basis", "plan", "file", "activity"] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(secret))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let original = try encoder.encode(first)
        f.open()
        f.now += 1600
        try f.answer(card)
        XCTAssertEqual(f.attemptedMoves, 2)
        XCTAssertEqual(try encoder.encode(f.entry(card.id).get()), original)
        XCTAssertEqual(try encoder.encode(f.entry(card.id).get()), original)
        XCTAssertEqual(try Data(contentsOf: f.local(card.id)), data)
        let again = try XCTUnwrap(f.search())
        XCTAssertNotEqual(again.id, card.id)
        XCTAssertEqual(f.reason(again.id), .noCompleteMove)
        XCTAssertEqual(try f.entry(card.id).get().audit.idleSeconds, 259_200)
    }

    func testMinimalEntryIsCompatibleWithLocalReceiverAndSameSecondOrder() throws {
        let f = try Fixture()
        try f.add(7 * Fixture.day)
        let card = try XCTUnwrap(f.search())
        try f.answer(card)
        let entry = try XCTUnwrap(try? f.entry(card.id).get())
        XCTAssertEqual(entry.record.proposed.at, entry.record.moved.at)
        XCTAssertLessThan(entry.record.proposed.seq, entry.record.moved.seq)
        let bytes = try JSONEncoder().encode(entry)
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(row.keys), ["device", "registration", "grant", "audit", "record", "watch"])
        XCTAssertEqual(row["registration"] as? String, f.alias)
        XCTAssertTrue(row["watch"] is NSNull)
        let audit = try XCTUnwrap(row["audit"] as? [String: Any])
        let record = try XCTUnwrap(row["record"] as? [String: Any])
        let sample = try XCTUnwrap(record["sample"] as? [String: Any])
        XCTAssertEqual(Set(audit.keys), ["offer", "selectionRevision", "proposedAt", "proposalSeq", "version",
                                         "allocatedBytes", "idleSeconds"])
        XCTAssertEqual(Set(record.keys), ["sample", "proposed", "moved", "through"])
        XCTAssertEqual(Set(sample.keys), ["offer", "selectionRevision", "allocatedBytes", "rows", "interrupted"])
        for key in ["moved", "proposed"] {
            XCTAssertEqual(Set(try XCTUnwrap(record[key] as? [String: Any]).keys), ["at", "seq"])
        }
        XCTAssertEqual(audit["offer"] as? String, card.id.uuidString)
        XCTAssertEqual(sample["offer"] as? String, card.id.uuidString)
        XCTAssertEqual(audit["version"] as? Int, 1)
        XCTAssertEqual(audit["idleSeconds"] as? Int, 604_800)
        for secret in [card.target, f.base.path, "local-phone", "Sample", "plan", "basis", "fingerprint"] {
            XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains(secret))
        }
    }

    func testLaterRuleDoesNotReplaceTheOriginalOrAllowAnOlderOrConflictingBinding() throws {
        let f = try Fixture()
        try f.add(8 * Fixture.day)
        let card = try XCTUnwrap(f.search())
        try f.answer(card)
        f.activate()
        XCTAssertNotNil(f.reason(card.id))
        f.sequence -= 1
        XCTAssertNotNil(f.reason(card.id))
        f.sequence += 2
        let original = try XCTUnwrap(try? f.entry(card.id).get())
        XCTAssertEqual(original.audit.version, 1)
        XCTAssertEqual(original.audit.idleSeconds, 691_200)
        f.evidence = "other"
        XCTAssertNotNil(f.reason(card.id))
    }

    func testObservationRevokedOrReboundCannotReadAnExistingOffer() throws {
        let f = try Fixture()
        try f.add(8 * Fixture.day)
        let card = try XCTUnwrap(f.search())
        try f.answer(card)
        XCTAssertNil(f.reason(card.id))
        f.observing = false
        XCTAssertEqual(f.reason(card.id), .authority)
        f.observing = true
        f.mode = .ordinary
        XCTAssertEqual(f.reason(card.id), .authority)
        f.mode = .participating
        f.registration = "new"
        f.alias = "new"
        XCTAssertNotNil(f.reason(card.id))
        f.registration = "alias"
        f.alias = "alias"
        f.wrongProject = true
        XCTAssertEqual(f.reason(card.id), .authority)
        f.wrongProject = false
        f.now -= 1
        XCTAssertNotNil(f.reason(card.id))
        f.now += 1
        var reads = 0
        f.onAccess = { [unowned f] purpose in
            if purpose == .observe {
                reads += 1
                if reads == 2 { f.observing = false }
            }
        }
        XCTAssertNotNil(f.reason(card.id))
        f.observing = true
        f.onAccess = { _ in }
        XCTAssertNil(f.reason(card.id))
        f.host.update(nil)
        f.host.update(f.live)
        XCTAssertNotNil(f.reason(card.id))
        f.open()
        XCTAssertNotNil(f.reason(card.id))
    }

    func testUnknownAndPartialMovesNeverBecomeSamples() throws {
        for approve in [true, false] {
            let f = try Fixture()
            try f.add(9 * Fixture.day)
            try f.add(8 * Fixture.day, name: "B.build")
            let card = try XCTUnwrap(f.search())
            f.failMove = 2
            try f.answer(card, approve: approve)
            XCTAssertEqual(f.attemptedMoves, approve ? 2 : 0)
            XCTAssertNotEqual(f.host.cacheOutcome?.state, .moved)
            XCTAssertEqual(f.reason(card.id), .noCompleteMove)
            f.open()
            XCTAssertEqual(f.reason(card.id), .noCompleteMove)
        }
    }

    func testNoBackfillForAnOrdinarySuccessOrCancelledPublication() throws {
        let f = try Fixture()
        try f.add(8 * Fixture.day)
        f.mode = .ordinary
        let ordinary = try XCTUnwrap(f.search())
        try f.answer(ordinary)
        XCTAssertEqual(f.host.cacheOutcome?.state, .moved)
        f.mode = .participating
        XCTAssertEqual(f.reason(ordinary.id), .unpublished)
        f.now += PhoneCacheDesk.searchPause
        f.onPin = { [unowned f] in f.available = false }
        XCTAssertNil(f.search())
        f.available = true
        let pinned = try XCTUnwrap(f.pins.last)
        XCTAssertNotEqual(pinned.offer, ordinary.id)
        XCTAssertEqual(f.reason(pinned.offer), .unpublished)
    }

    func testStampOrProofSaveFailureDoesNotOfferOrInventEvidence() throws {
        let f = try Fixture()
        try f.add(8 * Fixture.day)
        try f.ledger.update { $0.hostSequence = 0 }
        XCTAssertNil(f.search())
        XCTAssertEqual(f.holds, [.stamp])
        XCTAssertTrue(f.pins.isEmpty)
        let g = try Fixture()
        try g.add(8 * Fixture.day)
        try Data("not a folder".utf8).write(to: g.folder)
        XCTAssertNil(g.search())
        XCTAssertEqual(g.holds, [.storage])
        XCTAssertEqual(g.attemptedMoves, 0)
    }

    func testBrokenOrExchangedEvidenceAndMissingServiceFieldsHold() throws {
        let f = try Fixture()
        try f.add(9 * Fixture.day)
        let card = try XCTUnwrap(f.search())
        try f.answer(card)
        let prior = try XCTUnwrap(try? Data(contentsOf: f.local(card.id)))
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: prior) as? [String: Any])
        fields["idleSeconds"] = 1_000_000
        try JSONSerialization.data(withJSONObject: fields).write(to: f.local(card.id))
        XCTAssertNotNil(f.reason(card.id))
        try Data("{}".utf8).write(to: f.local(card.id))
        XCTAssertEqual(f.reason(card.id), .storage)
        try prior.write(to: f.local(card.id))
        XCTAssertNil(f.reason(card.id))
        for missingEnd in [false, true] {
            let g = try Fixture()
            try g.add(9 * Fixture.day)
            g.omitEnd = missingEnd
            g.omitDecision = !missingEnd
            XCTAssertNil(g.search())
            XCTAssertTrue(g.activityChecks.isEmpty)
        }
    }
}
