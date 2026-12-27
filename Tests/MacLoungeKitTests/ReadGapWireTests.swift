import Foundation
import XCTest
@testable import MacLoungeKit

final class ReadGapWireTests: XCTestCase {
    typealias Gap = ReadGapConsent
    private let metrics = Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 42, diskFree: 0)
    private let sender = Gap.Phone(mac: "privateMac", registration: "privatePhone", generation: "privateEpoch")
    private var file: DurableFile = {
        let folder = ReadGapTestFiles.directory
        return DurableFile(url: folder.appendingPathComponent(UUID().uuidString))
    }()
    private var mac: Gap { Gap(file: file) }
    private var current: Gap.Context {
        .init(mac: sender.mac, volume: "privateVolume", agent: "privateAgent", agentMac: sender.mac,
              canRead: true, canPropose: true, phone: sender, alreadyListed: false,
              requiredFailures: 3, now: 5, samples: [1, 2, 3].map {
                  Gap.Sample(mac: sender.mac, volume: "privateVolume", sequence: UInt64($0),
                             measuredAt: Double($0), result: .failed)
              })
    }
    private var phone = ReadGapPhone(registration: "localTag")
    private var marks = Set<UUID>()

    // These unit tests feed the ledger directly. Bind each synthetic send to
    // a distinct measurement just before the fixed receipt time.
    private var delivery: UInt64 = 0
    private func stamp(_ card: ReadGapCard, at now: TimeInterval) -> ReadGapCard {
        delivery += 1
        return card.stamped(sequence: delivery, measuredAt: now - 0.1 / Double(delivery))
    }


    private func wire<T: Codable>(_ value: T) throws -> T {
        let frame = try Wire.encode(value)
        XCTAssertEqual(try Wire.bodyLength(frame.prefix(4)), frame.count - 4)
        XCTAssertFalse(String(decoding: frame, as: UTF8.self).contains("private"))
        return try Wire.decode(T.self, body: frame.dropFirst(4))
    }

    @discardableResult
    private func deliver(_ event: Gap.Event = .check, receipt: SharingReceipt? = nil,
                         now: Double = 5) throws -> CatSignal? {
        let card = try mac.update(event) { current }?.card
        let poll = MacPoll(metrics: metrics, receipt: nil, storage: .init(notice: nil, reply: nil),
                           phoneSharing: .receive, cacheShared: true,
                           readGap: card.map { stamp($0, at: now) }, readGapReceipt: receipt)
        return phone.receive(try wire(poll.fittingRoom()), registration: "localTag", now: now) {
            marks.insert($0).inserted
        }
    }

    private func choose(_ choice: Gap.Choice) throws -> PhoneStatus {
        let card = try XCTUnwrap(phone.card)
        XCTAssertTrue(phone.choose(choice, for: card, now: 5))
        let answer = try XCTUnwrap(phone.outbound(registration: "localTag", now: 5))
        return try wire(PhoneStatus(action: nil, readGapAnswer: answer))
    }

    func testStoredOfferOneBellAcceptLostReceiptThenRevoke() throws {
        XCTAssertEqual(try deliver(.discover(expires: 10)), .bell)
        XCTAssertNil(try deliver())
        XCTAssertEqual(phone.card?.failures, 3)
        XCTAssertEqual(phone.card?.active, false)
        let request = try choose(.accept)
        let ack = try XCTUnwrap(mac.receive(request, from: sender, sharing: .receive) { current })
        XCTAssertTrue(ack.saved)
        let saved = try file.read()
        XCTAssertEqual(try mac.receive(request, from: sender, sharing: .receive) { current }, ack)
        XCTAssertEqual(try file.read(), saved)
        phone = ReadGapPhone(registration: "localTag")
        XCTAssertNil(try deliver())
        XCTAssertEqual(phone.card?.answer, ack.id)
        XCTAssertEqual(phone.card?.phase, .accepted)
        XCTAssertTrue(try XCTUnwrap(phone.card).active)
        let revoke = try choose(.revoke)
        let receipt = try XCTUnwrap(mac.receive(revoke, from: sender, sharing: .receive) { current })
        XCTAssertEqual(try mac.receive(revoke, from: sender, sharing: .receive) { current }, receipt)
        XCTAssertNil(try deliver(receipt: receipt))
        XCTAssertEqual(phone.card?.phase, .revoked)
        XCTAssertEqual(phone.card?.revocation, receipt.id)
        XCTAssertEqual(phone.card?.active, false)
        XCTAssertNil(phone.outbound(registration: "localTag", now: 6))
        _ = try mac.receive(request, from: sender, sharing: .receive) { current }
        XCTAssertNil(try deliver())
        XCTAssertEqual(phone.card?.phase, .revoked)
        XCTAssertEqual(marks.count, 1)
    }

    func testDismissMissingAndUnknownChoicesGiveNoConsent() throws {
        try deliver(.discover(expires: 10))
        let card = try XCTUnwrap(phone.card)
        XCTAssertFalse(phone.choose(nil, for: card, now: 5))
        XCTAssertNil(phone.outbound(registration: "localTag", now: 5))
        let request = try choose(.accept)
        let original = try file.read()
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        for (key, value) in [("choice", "" as Any), ("choice", "later"), ("choice", NSNull()),
                             ("explicit", false), ("explicit", NSNull()), ("revision", 99),
                             ("proposal", UUID().uuidString), ("choice", "revoke")] {
            var body = try XCTUnwrap(raw["readGapAnswer"] as? [String: Any])
            body[key] = value
            let data = try JSONSerialization.data(withJSONObject: ["readGapAnswer": body, "roomCapabilities": ["room"]])
            let status = try JSONDecoder().decode(PhoneStatus.self, from: data)
            XCTAssertEqual(status.roomCapabilities, ["room"])
            XCTAssertNil(try mac.receive(status, from: sender, sharing: .receive) { current })
        }
        XCTAssertNil(try mac.receive(PhoneStatus(action: nil), from: sender, sharing: .receive) { current })
        XCTAssertEqual(try file.read(), original)
    }

    func testPhoneExpiryAndMacRejectsLateResponseAtExactDeadline() throws {
        try deliver(.discover(expires: 10))
        let status = try choose(.accept)
        XCTAssertNil(phone.outbound(registration: "localTag", now: 10))
        var late = current
        late.now = 10
        XCTAssertNil(try mac.receive(status, from: sender, sharing: .receive) { late })
        XCTAssertEqual(try mac.update(.check) { current }?.phase, .blocked)
        XCTAssertNil(try mac.update(.check) { current }?.answer)
    }

    func testWrongSenderUnpairAndSameFrameSharingChangeCannotApprove() throws {
        try deliver(.discover(expires: 10))
        let request = try choose(.accept)
        let other = Gap.Phone(mac: sender.mac, registration: sender.registration, generation: "next")
        XCTAssertNil(try mac.receive(request, from: nil, sharing: .receive) { current })
        XCTAssertNil(try mac.receive(request, from: other, sharing: .receive) { current })
        XCTAssertNil(try mac.receive(request, from: sender, sharing: .decline) { current })
        let both = PhoneStatus(action: nil, sharingAnswer: SharingAnswer(choice: .decline),
                               readGapAnswer: request.readGapAnswer)
        XCTAssertNil(try mac.receive(try wire(both), from: sender, sharing: .receive) { current })
        XCTAssertEqual(try mac.update(.check) { current }?.phase, .pending)
        XCTAssertNil(phone.outbound(registration: "replacement", now: 5))
        XCTAssertNil(phone.outbound(registration: "localTag", now: 5))
        var replaced = current
        replaced.phone = other
        XCTAssertNil(try mac.receive(request, from: sender, sharing: .receive) { replaced })
        XCTAssertNil(try mac.receive(request, from: sender, sharing: .receive) { current })
        XCTAssertEqual(try mac.update(.check) { current }?.phase, .blocked)
    }

    func testEvidenceLossBetweenDisplayAndSave() throws {
        try deliver(.discover(expires: 10))
        let status = try choose(.accept)
        var changed = current
        changed.samples.removeLast()
        XCTAssertNil(try mac.receive(status, from: sender, sharing: .receive) { changed })
        XCTAssertEqual(try mac.update(.check) { current }?.phase, .blocked)
    }

    func testRejectStopsOldAcceptAndRepeatedPoll() throws {
        try deliver(.discover(expires: 10))
        let initial = try XCTUnwrap(phone.card)
        let previous = MacPoll(metrics: metrics, receipt: nil, storage: .init(notice: nil, reply: nil),
                           phoneSharing: .receive, cacheShared: true, readGap: initial)
        let reject = try choose(.reject)
        let receipt = try XCTUnwrap(mac.receive(reject, from: sender, sharing: .receive) { current })
        XCTAssertEqual(try mac.receive(reject, from: sender, sharing: .receive) { current }, receipt)
        XCTAssertNil(try deliver(receipt: receipt))
        XCTAssertEqual(phone.card?.phase, .rejected)
        XCTAssertNil(phone.receive(previous, registration: "localTag", now: 6) { _ in XCTFail(); return true })
        XCTAssertFalse(phone.choose(.accept, for: initial, now: 6))
        XCTAssertEqual(phone.card?.phase, .rejected)
        XCTAssertFalse(try XCTUnwrap(phone.card).active)
    }

    func testAppliedCanPauseWithoutForgettingAcceptanceAndCanRevokeAfterDeadline() throws {
        try deliver(.discover(expires: 10))
        let status = try choose(.accept)
        _ = try mac.receive(status, from: sender, sharing: .receive) { current }
        var paused = current
        paused.now = 11
        paused.canRead = false
        let card = try stamp(XCTUnwrap(mac.update(.check) { paused }?.card), at: 11)
        XCTAssertEqual(card.phase, .accepted)
        XCTAssertFalse(card.active)
        let poll = MacPoll(metrics: metrics, receipt: nil, storage: .init(notice: nil, reply: nil),
                           phoneSharing: .receive, cacheShared: true, readGap: card)
        XCTAssertNil(phone.receive(try wire(poll), registration: "localTag", now: 11) { _ in XCTFail(); return false })
        XCTAssertTrue(phone.choose(.revoke, for: card, now: 11))
        let answer = try XCTUnwrap(phone.outbound(registration: "localTag", now: 11))
        let revoke = try wire(PhoneStatus(action: nil, readGapAnswer: answer))
        let receipt = try XCTUnwrap(mac.receive(revoke, from: sender, sharing: .receive) { paused })
        XCTAssertTrue(receipt.saved)
        XCTAssertEqual(try mac.update(.check) { current }?.phase, .revoked)
    }

    func testWhereBellIsSavedAndWhenToSuppressIt() throws {
        var noEvidence = current
        noEvidence.samples = []
        XCTAssertNil(try mac.update(.discover(expires: 10)) { noEvidence })
        XCTAssertNil(try file.read())
        let stored = try XCTUnwrap(mac.update(.discover(expires: 10)) { current })
        let poll = MacPoll(metrics: metrics, receipt: nil, storage: .init(notice: nil, reply: nil),
                           phoneSharing: .receive, cacheShared: true, readGap: stamp(stored.card, at: 5))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(stored.card)) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["id", "revision", "failures", "expires", "phase", "active", "bell"])
        XCTAssertEqual(phone.receive(poll, registration: "localTag", now: 5) { marks.insert($0).inserted }, .bell)
        phone = ReadGapPhone(registration: "localTag")
        XCTAssertNil(phone.receive(poll, registration: "localTag", now: 5) { marks.insert($0).inserted })
        phone.interrupt()
        XCTAssertNil(phone.receive(poll, registration: "localTag", now: 5) { _ in false })
        let disabled = MacPoll(metrics: metrics, receipt: nil, phoneSharing: .decline, readGap: stored.card)
        XCTAssertNil(try wire(disabled).readGap)
        XCTAssertNil(phone.receive(disabled, registration: "localTag", now: 5) { _ in XCTFail(); return true })
        XCTAssertNil(phone.card)
    }

    func testWriteFailureIsNotAReceiptOfAcceptance() throws {
        try deliver(.discover(expires: 10))
        let status = try choose(.accept)
        let original = try XCTUnwrap(file.read())
        // A readable synthetic record, but the longer atomic draft name cannot be created.
        let name = UUID().uuidString + String(repeating: "x", count: 189)
        let url = file.url.deletingLastPathComponent().appendingPathComponent(name)
        try original.write(to: url, options: .withoutOverwriting)
        let bad = Gap(file: DurableFile(url: url))
        let receipt = try XCTUnwrap(bad.receive(status, from: sender, sharing: .receive) { current })
        XCTAssertFalse(receipt.saved)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertNil(try deliver(receipt: receipt))
        XCTAssertEqual(phone.unsaved, status.readGapAnswer?.id)
        XCTAssertNil(phone.outbound(registration: "localTag", now: 5))
        XCTAssertEqual(phone.card?.phase, .pending)
        XCTAssertEqual(phone.card?.active, false)
        let impossible = Gap(file: DurableFile(url: url.appendingPathComponent("child")))
        XCTAssertThrowsError(try impossible.update(.discover(expires: 10)) { current })
    }

    func testBlankPollInterruptAndOldPeerDoNotSendAnAnswer() throws {
        let poll = try JSONDecoder().decode(MacPoll.self, from: Data(#"{"metrics":{"memoryTotal":42}}"#.utf8))
        XCTAssertNil(poll.readGap)
        try deliver(.discover(expires: 10))
        _ = try choose(.accept)
        XCTAssertNil(phone.receive(poll, registration: "localTag", now: 6) { _ in XCTFail(); return false })
        XCTAssertNil(phone.outbound(registration: "localTag", now: 6))
        XCTAssertNil(try deliver())
        _ = try choose(.reject)
        phone.interrupt()
        XCTAssertNil(phone.outbound(registration: "localTag", now: 6))
        XCTAssertEqual(try mac.update(.check) { current }?.phase, .pending)
    }

    func testQuietRefreshDoesNotInvalidateTheQuestionAlreadyOnScreen() throws {
        try deliver(.discover(expires: 10))
        let shown = try XCTUnwrap(phone.card)
        XCTAssertNil(try deliver())
        XCTAssertTrue(phone.choose(.accept, for: shown, now: 6))
        let first = try XCTUnwrap(phone.outbound(registration: "localTag", now: 6))
        XCTAssertNil(try deliver(receipt: .init(id: UUID(), saved: false)))
        XCTAssertEqual(phone.outbound(registration: "localTag", now: 7), first)
        XCTAssertNil(phone.unsaved)
    }

    func testFailedAckDoesNotHideAnAlreadySavedDecision() throws {
        try deliver(.discover(expires: 10))
        let request = try choose(.accept)
        let receipt = try XCTUnwrap(mac.receive(request, from: sender, sharing: .receive) { current })
        XCTAssertNil(try deliver(receipt: .init(id: receipt.id, saved: false)))
        XCTAssertEqual(phone.card?.phase, .accepted)
        XCTAssertNil(phone.unsaved)
    }
    func testAuthorityCheckedAgainAtCommit() throws {
        try deliver(.discover(expires: 10))
        let request = try choose(.accept)
        var first = true
        let ack = try mac.receive(request, from: sender, sharing: .receive) {
            var c = current
            if !first { c.samples = [] }
            first = false
            return c
        }
        XCTAssertNil(ack)
        let stored = try XCTUnwrap(mac.update(.check) { current })
        XCTAssertNil(stored.answer)
        XCTAssertFalse(stored.active)
        XCTAssertEqual(stored.phase, .blocked)
    }

    func testRevokeMustReferenceTheSavedAcceptance() throws {
        try deliver(.discover(expires: 10))
        let accept = try choose(.accept)
        let ack = try mac.receive(accept, from: sender, sharing: .receive) { current }
        try deliver(receipt: ack)
        let status = try choose(.revoke)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(status)) as? [String: Any])
        var reply = try XCTUnwrap(raw["readGapAnswer"] as? [String: Any])
        reply["revoking"] = UUID().uuidString
        raw["readGapAnswer"] = reply
        let wrong = try JSONDecoder().decode(PhoneStatus.self, from: JSONSerialization.data(withJSONObject: raw))
        XCTAssertNil(try mac.receive(wrong, from: sender, sharing: .receive) { current })
        XCTAssertEqual(try mac.update(.check) { current }?.phase, .accepted)
    }

    private func forward(_ card: ReadGapCard, now: TimeInterval = 5) throws {
        let poll = MacPoll(metrics: metrics, receipt: nil, storage: .init(notice: nil, reply: nil),
                           phoneSharing: .receive, cacheShared: true, readGap: stamp(card, at: now))
        XCTAssertNil(phone.receive(try wire(poll), registration: "localTag", now: now) { _ in false })
    }

    private func editing(_ card: ReadGapCard, _ fields: [String: Any]) throws -> ReadGapCard {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(card)) as? [String: Any])
        fields.forEach { json[$0.key] = $0.value }
        return try JSONDecoder().decode(ReadGapCard.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testConflictingAcceptanceCannotReplaceTheExplicitCurrentAnswer() throws {
        _ = try deliver(.discover(expires: 10))
        let yes = try choose(.accept)
        let ack = try XCTUnwrap(mac.receive(yes, from: sender, sharing: .receive) { current })
        let saved = try XCTUnwrap(mac.update(.check) { current }?.card)
        try forward(editing(saved, ["answer": UUID().uuidString]))
        XCTAssertEqual(phone.card?.phase, .pending)
        XCTAssertEqual(phone.outbound(registration: "localTag", now: 5), yes.readGapAnswer)
        try forward(saved)
        XCTAssertEqual(phone.card?.answer, ack.id)
        XCTAssertNil(phone.outbound(registration: "localTag", now: 5))
        try forward(editing(saved, ["answer": UUID().uuidString]))
        XCTAssertEqual(phone.card?.answer, ack.id)
    }

    func testConflictingAcceptCannotTurnAnExplicitRejectionIntoAnActiveEntry() throws {
        _ = try deliver(.discover(expires: 10))
        let no = try choose(.reject)
        let ack = try XCTUnwrap(mac.receive(no, from: sender, sharing: .receive) { current })
        let saved = try XCTUnwrap(mac.update(.check) { current }?.card)
        try forward(editing(saved, ["phase": "accepted", "active": true]))
        XCTAssertEqual(phone.card?.phase, .pending)
        XCTAssertEqual(phone.outbound(registration: "localTag", now: 5), no.readGapAnswer)
        try forward(saved)
        XCTAssertEqual(phone.card?.answer, ack.id)
        XCTAssertEqual(phone.card?.phase, .rejected)
    }

    func testConflictingOtherOfferCannotClearTheQueuedAnswerOrReplaceTheCurrentOffer() throws {
        _ = try deliver(.discover(expires: 10))
        let yes = try choose(.accept)
        _ = try mac.receive(yes, from: sender, sharing: .receive) { current }
        let saved = try XCTUnwrap(mac.update(.check) { current }?.card)
        let other = try editing(saved, ["id": UUID().uuidString])
        try forward(other)
        try forward(other)
        XCTAssertEqual(phone.card?.phase, .pending)
        XCTAssertEqual(phone.card?.id, saved.id)
        XCTAssertEqual(phone.outbound(registration: "localTag", now: 5), yes.readGapAnswer)
        try forward(saved)
        XCTAssertEqual(phone.card?.answer, yes.readGapAnswer?.id)
    }

    func testConflictingNewAcceptanceNeedsAChoiceInThisPendingSessionButRestoresAfterRestart() throws {
        _ = try deliver(.discover(expires: 10))
        let pending = try XCTUnwrap(mac.update(.check) { current })
        let event = Gap.Event.answer(pending.proposal, .accept, id: UUID(), explicit: true, sender: sender)
        let saved = try XCTUnwrap(mac.update(event) { current }?.card)
        try forward(saved)
        XCTAssertEqual(phone.card?.phase, .pending)
        XCTAssertEqual(phone.card?.active, false)
        phone = ReadGapPhone(registration: "localTag")
        try forward(saved)
        XCTAssertEqual(phone.card?.answer, saved.answer)
        XCTAssertEqual(phone.card?.active, true)
    }

    func testConflictingRevocationIDCannotAcknowledgeOurRevokeOrRemoveTheChoice() throws {
        _ = try deliver(.discover(expires: 10))
        let yes = try choose(.accept)
        _ = try mac.receive(yes, from: sender, sharing: .receive) { current }
        try deliver()
        let stop = try choose(.revoke)
        _ = try mac.receive(stop, from: sender, sharing: .receive) { current }
        let saved = try XCTUnwrap(mac.update(.check) { current }?.card)
        try forward(editing(saved, ["revocation": UUID().uuidString]))
        XCTAssertEqual(phone.card?.phase, .accepted)
        XCTAssertEqual(phone.outbound(registration: "localTag", now: 5), stop.readGapAnswer)
        try forward(saved)
        XCTAssertEqual(phone.card?.revocation, stop.readGapAnswer?.id)
        XCTAssertEqual(phone.card?.active, false)
    }

    func testLostInitialPollAnnouncesOnlyOnTheFirstPersistedPendingArrival() throws {
        let created = try XCTUnwrap(mac.update(.discover(expires: 10)) { current })
        XCTAssertEqual(created.bell, .bell)
        XCTAssertNil(try mac.update(.check) { current }?.bell)
        XCTAssertEqual(try deliver(), .bell)
        XCTAssertEqual(marks, [created.proposal.id])
        XCTAssertNil(try deliver())
        phone.interrupt()
        XCTAssertNil(try deliver())
        phone = ReadGapPhone(registration: "localTag")
        XCTAssertNil(try deliver())
        XCTAssertEqual(phone.card?.id, created.proposal.id)
        XCTAssertEqual(marks.count, 1)
    }

    func testDeferredBellRechecksWithdrawalExpiryAndSeenWriteAtThePointOfPresentation() throws {
        let offer = try XCTUnwrap(mac.update(.discover(expires: 10)) { current })
        let first = MacPoll(metrics: metrics, receipt: nil, storage: .init(notice: nil, reply: nil),
                            phoneSharing: .receive, cacheShared: true, readGap: stamp(offer.card, at: 8))
        XCTAssertTrue(phone.receive(try wire(first), registration: "localTag", now: 8))
        let shown = try XCTUnwrap(phone.card)
        var attempts = 0
        XCTAssertNil(phone.announce(shown, registration: "localTag", now: 8) { _ in
            attempts += 1
            return false
        })
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(phone.outbound(registration: "localTag", now: 8))
        let atDeadline = phone
        let withdrawn = try XCTUnwrap(mac.update(.withdraw(offer.proposal.id)) { current })
        XCTAssertEqual(withdrawn.phase, .withdrawn)
        let next = MacPoll(metrics: metrics, receipt: nil, storage: .init(notice: nil, reply: nil),
                           phoneSharing: .receive, cacheShared: true, readGap: stamp(withdrawn.card, at: 9))
        XCTAssertTrue(phone.receive(try wire(next), registration: "localTag", now: 9))
        XCTAssertNil(phone.announce(shown, registration: "localTag", now: 9) { _ in XCTFail(); return true })
        XCTAssertNil(phone.outbound(registration: "localTag", now: 9))
        XCTAssertNil(atDeadline.announce(shown, registration: "localTag", now: 10) { _ in XCTFail(); return true })
    }

    #if DEBUG
    func testFailedOrderingPositionRequiresBothANewerSequenceAndANewerMeasurement() throws {
        let offer = try XCTUnwrap(mac.update(.discover(expires: 10)) { current })
        let history = DurableFile(url: ReadGapTestFiles.directory.appendingPathComponent(UUID().uuidString))
        defer { try? history.remove() }
        phone = ReadGapPhone(registration: "localTag", history: history)
        func packet(_ sequence: UInt64, _ measuredAt: Double) -> MacPoll {
            MacPoll(metrics: metrics, receipt: nil, storage: .init(notice: nil, reply: nil),
                    phoneSharing: .receive, cacheShared: true,
                    readGap: offer.card.stamped(sequence: sequence, measuredAt: measuredAt))
        }
        XCTAssertTrue(phone.receive(packet(4, 5), registration: "localTag", now: 5))
        let saved = try XCTUnwrap(history.read())
        phone.failNextHistoryWriteForTesting()
        XCTAssertFalse(phone.receive(packet(6, 6), registration: "localTag", now: 6))
        for old in [packet(6, 6), packet(6, 7), packet(5, 7), packet(7, 6), packet(7, 5.5)] {
            XCTAssertFalse(phone.receive(old, registration: "localTag", now: 7))
            XCTAssertNil(phone.card)
            XCTAssertNil(phone.outbound(registration: "localTag", now: 7))
            XCTAssertEqual(try history.read(), saved)
        }
        XCTAssertTrue(phone.receive(packet(8, 7.5), registration: "localTag", now: 7.5))
        XCTAssertEqual(phone.card?.measuredAt, 7.5)
        XCTAssertNil(phone.historyIssue)
        XCTAssertNil(phone.outbound(registration: "localTag", now: 7.5))
    }
    #endif
}
