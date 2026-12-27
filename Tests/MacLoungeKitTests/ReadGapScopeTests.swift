import Foundation
import XCTest
@testable import MacLoungeKit

final class ReadGapScopeTests: XCTestCase {
    private typealias Gap = ReadGapConsent
    private let volume = "12345678-1234-4222-8222-123456789012"
    private let phone = Gap.Phone(mac: "one", registration: "first", generation: "initial")
    private let file = DurableFile(url: ReadGapTestFiles.directory.appendingPathComponent(UUID().uuidString))
    private var ledger: Gap { .init(file: file, comparingIntervals: true) }
    private let metrics = Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil)
    private let storage = MacStorage(notice: nil, reply: nil)
    private let receipt = SharingReceipt(id: UUID(), saved: true)


    // These unit tests feed the ledger directly. Bind each synthetic send to
    // a distinct measurement just before the fixed receipt time.
    private var delivery: UInt64 = 0
    private func stamp(_ card: ReadGapCard, at now: TimeInterval) -> ReadGapCard {
        delivery += 1
        return card.stamped(sequence: delivery, measuredAt: now - 0.1 / Double(delivery))
    }

    private func proof(_ start: Int = 0) -> Gap.Context {
        var samples = ReadGapSamples(comparingIntervals: true)
        var context = Gap.Context(mac: "one", volume: volume, agent: "reader", agentMac: "one",
                                  canRead: true, canPropose: true, phone: phone, alreadyListed: false,
                                  requiredFailures: 3, now: Double(start + 120), samples: [])
        for index in 0...2 {
            let disk = DiskReading.read(volume: { volume }, capacity: { throw CocoaError(.fileReadUnknown) })
            context = samples.record(disk, sequence: UInt64(start + index), measuredAt: Double(start + 60 * index),
                                     current: context, pending: nil)
        }
        return context
    }

    private func proposal() throws -> Gap.View {
        try XCTUnwrap(ledger.update(.discover(expires: 1020)) { proof() })
    }

    private func encoded<T: Encodable>(_ value: T) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    func testBothSharingChoicesAndTheStorageFrameAreRequiredForCardAndReceipt() throws {
        let card = try proposal().card
        let denied = MacStorage(notice: nil, reply: nil, withheld: true)
        let combinations: [(PhoneSharing?, Bool?, MacStorage?)] = [
            (.receive, nil, storage), (.receive, false, storage), (.receive, true, nil),
            (.receive, true, denied), (.notAsked, true, storage), (.decline, true, storage),
            (.unreadable, true, storage), (nil, true, storage),
        ]
        for (choice, shared, status) in combinations {
            let frame = MacPoll(metrics: metrics, receipt: nil, storage: status, phoneSharing: choice,
                                cacheShared: shared, readGap: card, readGapReceipt: receipt)
            XCTAssertNil(frame.readGap)
            XCTAssertNil(frame.readGapReceipt)
            var raw = try encoded(frame)
            raw["readGap"] = try encoded(card)
            raw["readGapReceipt"] = try encoded(receipt)
            let received = try JSONDecoder().decode(MacPoll.self, from: JSONSerialization.data(withJSONObject: raw))
            XCTAssertNil(received.readGap)
            XCTAssertNil(received.readGapReceipt)
            XCTAssertEqual(received.metrics, metrics)
        }
    }

    func testLargeRoomTrimmingPreservesCurrentC6NoticeAndReadGapTogether() throws {
        let card = try proposal().card
        let room = RoomFrame(sessionID: "s", kind: .delta, roomID: "r",
                             lines: [.init(seq: 1, author: "a", text: String(repeating: "a", count: Wire.maximumBodyLength))])
        let note = WorkNotice(id: UUID(), project: "p", detail: .runner)
        let project = ReadableProject(id: "p", name: "Example")
        let poll = MacPoll(metrics: metrics, receipt: nil, storage: storage, room: room, phoneSharing: .receive,
                           projectQuestion: .init(id: UUID(), projects: [project], reading: ["p"], asking: []),
                           cacheShared: true, workNotice: note, readGap: card, readGapReceipt: receipt)
        let encoded = try Wire.encode(poll.fittingRoom())
        let result = try Wire.decode(MacPoll.self, body: encoded.dropFirst(4))
        XCTAssertNil(result.room)
        XCTAssertEqual(result.visibleWork, note)
        XCTAssertEqual(result.readGap, card)
        XCTAssertEqual(result.readGapReceipt, receipt)
    }

    func testMalformedSharingOrAdditionalIntentCannotRideWithAnAnswer() throws {
        let p = try proposal().proposal
        let answer = ReadGapAnswer(id: UUID(), proposal: p.id, revision: p.revision,
                                   choice: .accept, explicit: true, revoking: nil)
        let valid = try encoded(PhoneStatus(action: nil, roomCapabilities: ["room"], readGapAnswer: answer))
        var badSharing = valid
        badSharing["sharingAnswer"] = ["choice": "unsupported"]
        var expanded = valid
        var extra = try encoded(answer)
        extra["permissions"] = ["unrelated"]
        expanded["readGapAnswer"] = extra
        for raw in [badSharing, expanded] {
            let received = try JSONDecoder().decode(PhoneStatus.self, from: JSONSerialization.data(withJSONObject: raw))
            XCTAssertNil(received.readGapAnswer)
            XCTAssertEqual(received.roomCapabilities, ["room"])
        }
    }

    func testOnlyFreshAcceptedDetectionCarriesItsOwnCurrentCount() throws {
        let p = try proposal()
        XCTAssertNil(try encoded(p.card)["detectedFailures"])
        let reply = Gap.Event.answer(p.proposal, .accept, id: UUID(), explicit: true, sender: phone)
        let accepted = try XCTUnwrap(ledger.update(reply) { proof() })
        XCTAssertNil(try encoded(accepted.card)["detectedFailures"])
        let again = try XCTUnwrap(ledger.update(.check) { proof(300) })
        XCTAssertTrue(again.active)
        XCTAssertEqual(again.detection?.samples.count, 3)
        XCTAssertEqual(try encoded(again.card)["detectedFailures"] as? Int, 3)
        var recovered = proof(300)
        recovered.samples = []
        let current = try XCTUnwrap(ledger.update(.check) { recovered })
        XCTAssertTrue(current.active)
        XCTAssertNil(try encoded(current.card)["detectedFailures"])
    }

    func testBrokenStoredProofCannotReactivateAnAcceptedItem() throws {
        let offer = try proposal()
        let reply = Gap.Event.answer(offer.proposal, .accept, id: UUID(), explicit: true, sender: phone)
        _ = try ledger.update(reply) { proof() }
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(file.read())) as? [String: Any])
        var p = try XCTUnwrap(record["proposal"] as? [String: Any])
        p["expires"] = 1021
        record["proposal"] = p
        let damaged = try JSONSerialization.data(withJSONObject: record)
        try file.write(damaged)
        XCTAssertThrowsError(try ledger.update(.check) { proof(300) })
        XCTAssertEqual(try file.read(), damaged)
    }

    func testNewlyBlockedScopeCannotLeaveTheEarlierActiveCardOnScreen() throws {
        let p = try proposal()
        let reply = Gap.Event.answer(p.proposal, .accept, id: UUID(), explicit: true, sender: phone)
        let accepted = try XCTUnwrap(ledger.update(reply) { proof() })
        var receiver = ReadGapPhone(registration: "first")
        func show(_ card: ReadGapCard) {
            let poll = MacPoll(metrics: metrics, receipt: nil, storage: storage, phoneSharing: .receive,
                               cacheShared: true, readGap: stamp(card, at: 150))
            receiver.receive(poll, registration: "first", now: 150) { _ in XCTFail(); return true }
        }
        show(accepted.card)
        XCTAssertEqual(receiver.card?.active, true)
        _ = try ledger.update(.check) {
            var c = proof()
            c.phone = nil
            return c
        }
        let blocked = try XCTUnwrap(ledger.update(.check) { proof() })
        show(blocked.card)
        XCTAssertNotEqual(receiver.card?.active, true)
        XCTAssertFalse(receiver.choose(.revoke, for: accepted.card, now: 151))
    }

    func testAcceptanceDoesNotTurnAnUnbrokenFailureRunIntoRepeatedNewDetections() throws {
        var source = ReadGapSamples(comparingIntervals: true)
        let disk = DiskReading.read(volume: { volume }, capacity: { throw CocoaError(.fileReadUnknown) })
        var c = proof()
        for tick in 0...2 {
            c = source.record(disk, sequence: UInt64(tick), measuredAt: Double(tick * 60), current: c, pending: nil)
        }
        let offer = try XCTUnwrap(ledger.update(.discover(expires: 1020)) { c })
        let accept = Gap.Event.answer(offer.proposal, .accept, id: UUID(), explicit: true, sender: phone)
        let chosen = try XCTUnwrap(ledger.update(accept) { c })
        XCTAssertTrue(chosen.active)
        c.alreadyListed = true
        for tick in 3...6 {
            c.now = Double(tick * 60)
            c = source.record(disk, sequence: UInt64(tick), measuredAt: c.now, current: c, pending: nil)
            XCTAssertNil(try ledger.update(.check) { c }?.detection)
        }
        c.now = 361
        let recovered = DiskReading.read(volume: { volume }, capacity: { [.systemFreeSize: 0] })
        c = source.record(recovered, sequence: 7, measuredAt: 361, current: c, pending: nil)
        for tick in 8...11 {
            c.now = Double(tick * 60)
            c = source.record(disk, sequence: UInt64(tick), measuredAt: c.now, current: c, pending: nil)
            let detection = try ledger.update(.check) { c }?.detection
            XCTAssertEqual(detection?.samples.map(\.sequence), tick >= 10 ? [8, 9, 10] : nil)
        }
    }

    func testMalformedOrPrematureOfferCannotRingOrQueueAChoice() throws {
        let raw = try encoded(proposal().card)
        for (key, value) in [("failures", 2), ("revision", 2), ("expires", 1021), ("detectedFailures", 3)] {
            var fields = raw
            fields[key] = value
            let card = try JSONDecoder().decode(ReadGapCard.self, from: JSONSerialization.data(withJSONObject: fields))
            var receiver = ReadGapPhone(registration: "first")
            let poll = MacPoll(metrics: metrics, receipt: nil, storage: storage, phoneSharing: .receive,
                               cacheShared: true, readGap: stamp(card, at: 120))
            XCTAssertNil(receiver.receive(poll, registration: "first", now: 120) { _ in true })
            XCTAssertNil(receiver.card)
        }
    }

    func testAReceiptAloneCannotReplaceTheMatchingStoredChoice() throws {
        let offer = try proposal()
        var receiver = ReadGapPhone(registration: "first")
        func show(_ receipt: SharingReceipt?) {
            let poll = MacPoll(metrics: metrics, receipt: nil, storage: storage, phoneSharing: .receive,
                               cacheShared: true, readGap: stamp(offer.card, at: 120), readGapReceipt: receipt)
            receiver.receive(poll, registration: "first", now: 120) { _ in true }
        }
        show(nil)
        XCTAssertTrue(receiver.choose(.accept, for: try XCTUnwrap(receiver.card), now: 120))
        let answer = try XCTUnwrap(receiver.outbound(registration: "first", now: 120))
        show(SharingReceipt(id: answer.id, saved: true))
        XCTAssertEqual(receiver.card?.phase, .pending)
        XCTAssertEqual(receiver.outbound(registration: "first", now: 121), answer)
    }
}
