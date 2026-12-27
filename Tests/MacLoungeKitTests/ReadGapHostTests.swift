import Foundation
import XCTest
@testable import MacLoungeKit

final class ReadGapHostTests: XCTestCase {
    private typealias Host = ReadGapHost
    private typealias Gap = ReadGapConsent
    private let folder = ReadGapTestFiles.directory.appendingPathComponent(UUID().uuidString)
    private let disk = UUID(uuidString: "12345678-1234-4222-8222-123456789012")!
    private let paired = Gap.Phone(mac: "local-device", registration: "paired", generation: "first")
    private var clock = Host.Time(now: 0, uptime: 0)
    private lazy var live = Host.Live(registration: paired.registration, diskShared: true, sharing: .receive,
                                     grant: .init(phone: paired, epoch: "grant-1", volume: disk, agent: "reader",
                                                  agentMac: paired.mac, canRead: true, canPropose: true,
                                                  alreadyListed: false, validFrom: 0, validUntil: 20_000))
    private func newHost() -> Host { Host(folder: folder, clock: { [unowned self] in self.clock }) }
    private lazy var host = newHost()
    private var phone = ReadGapPhone(registration: "paired")
    private var marks = Set<UUID>()
    private var bells = 0

    private func failed(_ volume: UUID? = nil) -> DiskReading {
        .read(volume: { (volume ?? disk).uuidString }, capacity: { throw CocoaError(.fileReadUnknown) })
    }
    private func at(_ second: Double, uptime: Double? = nil) {
        clock = Host.Time(now: second, uptime: uptime ?? second)
    }
    @discardableResult
    private func tick(_ second: Double, _ reading: DiskReading? = nil, connected: Bool = true,
                      uptime: Double? = nil) throws -> Host.Frame? {
        at(second, uptime: uptime)
        return try host.observe(reading ?? failed(), at: clock, connected: connected) { self.live }
    }
    private func run(_ start: Int, through end: Int, connected: Bool = true) throws -> Host.Frame? {
        var frame: Host.Frame?
        for time in stride(from: start, through: end, by: 5) {
            frame = try tick(Double(time), connected: connected)
        }
        return frame
    }
    private func offer() throws -> Host.Frame {
        XCTAssertNil(try run(0, through: 115))
        XCTAssertNil(try tick(119))
        let frame = try XCTUnwrap(tick(120))
        XCTAssertEqual(frame.card.phase, .pending)
        XCTAssertFalse(frame.card.active)
        XCTAssertNil(frame.card.detectedFailures)
        XCTAssertEqual(frame.card.failures, 26)
        XCTAssertEqual(frame.card.expires, 1020)
        return frame
    }
    private func show(_ frame: Host.Frame) throws {
        let metrics = Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil)
        let poll = MacPoll(metrics: metrics, receipt: nil, storage: .init(notice: nil, reply: nil),
                           phoneSharing: .receive, cacheShared: true, readGap: frame.card, readGapReceipt: frame.receipt)
        let wire = try Wire.encode(poll)
        let text = String(decoding: wire, as: UTF8.self)
        for secret in [paired.mac, paired.registration, paired.generation, disk.uuidString, "reader", "grant-1"] {
            XCTAssertFalse(text.contains(secret))
        }
        let decoded = try Wire.decode(MacPoll.self, body: wire.dropFirst(4))
        let signal = phone.receive(decoded, registration: paired.registration, now: clock.now) { marks.insert($0).inserted }
        if signal == .bell { bells += 1 }
    }
    private func answer(_ choice: Gap.Choice) throws -> PhoneStatus {
        let visible = try XCTUnwrap(phone.card)
        XCTAssertTrue(phone.choose(choice, for: visible, now: clock.now))
        let answer = try XCTUnwrap(phone.outbound(registration: paired.registration, now: clock.now))
        let data = try Wire.encode(PhoneStatus(action: nil, readGapAnswer: answer))
        return try Wire.decode(PhoneStatus.self, body: data.dropFirst(4))
    }
    @discardableResult
    private func receive(_ status: PhoneStatus, _ frame: Host.Frame) throws -> SharingReceipt? {
        try host.receive(status, from: paired.registration, for: frame) { self.live }
    }

    func testOneBellExplicitAcceptanceThenRecoveryAndCountedRecurrence() throws {
        let first = try offer()
        try show(first)
        XCTAssertEqual(bells, 1)
        XCTAssertFalse(phone.choose(nil, for: try XCTUnwrap(phone.card), now: clock.now))
        XCTAssertNil(phone.outbound(registration: paired.registration, now: clock.now))
        let next = try XCTUnwrap(tick(121))
        try show(next)
        XCTAssertEqual(next.card.id, first.card.id)
        XCTAssertFalse(next.card.active)
        let request = try answer(.accept)
        let receipt = try XCTUnwrap(receive(request, next))
        XCTAssertTrue(receipt.saved)
        XCTAssertEqual(try receive(request, next), receipt)
        let accepted = try XCTUnwrap(tick(122))
        XCTAssertEqual(accepted.receipt, receipt)
        XCTAssertTrue(accepted.card.active)
        try show(accepted)
        XCTAssertNil(phone.outbound(registration: paired.registration, now: clock.now))
        XCTAssertNil(try run(123, through: 243)?.card.detectedFailures)
        let recovered = DiskReading.read(volume: { disk.uuidString }, capacity: { [.systemFreeSize: 0] })
        XCTAssertNil(try tick(244, recovered)?.card.detectedFailures)
        XCTAssertNil(try run(245, through: 360)?.card.detectedFailures)
        let detected = try XCTUnwrap(tick(365))
        XCTAssertEqual(detected.card.detectedFailures, 25)
        XCTAssertEqual(detected.card.failures, 26)
        let more = try XCTUnwrap(tick(366))
        XCTAssertEqual(more.card.detectedFailures, 26)
        try show(more)
        XCTAssertEqual(bells, 1)
        XCTAssertEqual(more.card.id, first.card.id)
        XCTAssertNil(try tick(367, recovered)?.card.detectedFailures)
    }

    func testNewHostKeepsAnAcceptanceButNeverPendingEvidenceOrAnOldFrame() throws {
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        try receive(yes, first)
        host = newHost()
        XCTAssertNil(try receive(yes, first))
        let reopened = try XCTUnwrap(tick(121))
        XCTAssertEqual(reopened.card.phase, .accepted)
        XCTAssertEqual(reopened.card.answer, yes.readGapAnswer?.id)
        XCTAssertTrue(reopened.card.active)
        XCTAssertNil(reopened.card.detectedFailures)
        XCTAssertEqual(try receive(yes, reopened)?.saved, true)
        let again = try XCTUnwrap(run(126, through: 241))
        XCTAssertEqual(again.card.detectedFailures, 25)
        try show(again)
        let stop = try answer(.revoke)
        let ack = try XCTUnwrap(receive(stop, again))
        XCTAssertEqual(try receive(stop, again), ack)
        XCTAssertNil(try receive(yes, again))
        host = newHost()
        let off = try XCTUnwrap(tick(242))
        XCTAssertEqual(off.card.phase, .revoked)
        XCTAssertEqual(off.card.revocation, ack.id)
        XCTAssertFalse(off.card.active)
        XCTAssertNil(try run(247, through: 367)?.card.detectedFailures)
        XCTAssertEqual(bells, 1)
    }

    func testReopeningAPendingOfferNeverAcceptsAnUnobservedInterval() throws {
        let first = try offer()
        try show(first)
        let answer = try answer(.accept)
        host = newHost()
        let reopened = try XCTUnwrap(tick(121))
        XCTAssertEqual(reopened.card.phase, .blocked)
        XCTAssertNil(try receive(answer, first))
        XCTAssertNil(try receive(answer, reopened))
        XCTAssertEqual(try run(126, through: 246)?.card.phase, .blocked)
    }

    func testRejectedItemDoesNotReopenAcrossRestartOrRepeatedReplies() throws {
        let first = try offer()
        try show(first)
        let no = try answer(.reject)
        let ack = try XCTUnwrap(receive(no, first))
        let path = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        let saved = try Data(contentsOf: path)
        XCTAssertEqual(try receive(no, first), ack)
        host = newHost()
        let after = try XCTUnwrap(run(121, through: 241))
        try show(after)
        XCTAssertEqual(after.card.id, first.card.id)
        XCTAssertEqual(after.card.phase, .rejected)
        XCTAssertFalse(after.card.active)
        XCTAssertEqual(try Data(contentsOf: path), saved)
        XCTAssertEqual(bells, 1)
    }

    func testExpiryAtLastCitedSamplePlusFifteenMinutesNeverSlides() throws {
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        _ = try run(125, through: 1015)
        let last = try XCTUnwrap(tick(1019))
        XCTAssertEqual(last.card.phase, .pending)
        XCTAssertEqual(last.card.expires, first.card.expires)
        at(1020)
        XCTAssertNil(try receive(yes, last))
        let ended = try XCTUnwrap(tick(1021))
        XCTAssertEqual(ended.card.phase, .blocked)
        XCTAssertNil(ended.card.answer)
        host = newHost()
        XCTAssertEqual(try run(1022, through: 1142)?.card.phase, .blocked)
    }

    func testNoCurrentGrantNoEvidenceAndNoIdentityFallback() throws {
        let valid = live
        let forbidden: [(inout Host.Live) -> Void] = [
            { $0.grant = nil }, { $0.registration = nil }, { $0.registration = "other" },
            { $0.sharing = .unreadable }, { $0.sharing = .notAsked }, { $0.sharing = .decline },
            { $0.diskShared = false }, { $0.grant?.canRead = false }, { $0.grant?.canPropose = false },
            { $0.grant?.alreadyListed = true }, { $0.grant?.agent = " " }, { $0.grant?.agentMac = "other" },
            { $0.grant?.epoch = "" }, { $0.grant?.volume = UUID() },
            { $0.grant?.validFrom = 1_000 }, { $0.grant?.validUntil = 120 },
            { $0.grant?.validUntil = .nan }, { $0.grant?.validFrom = .infinity },
        ]
        for change in forbidden {
            host = newHost()
            live = valid
            change(&live)
            XCTAssertNil(try run(0, through: 120))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testDeadlineAndUptimeMustBothBeReachedAndSkippedSlotsBreakTheRun() throws {
        XCTAssertNil(try tick(0))
        XCTAssertNil(try tick(60))
        XCTAssertNil(try tick(120))
        XCTAssertNil(try run(125, through: 235))
        XCTAssertNil(try tick(240, uptime: 239))
        let exact = try XCTUnwrap(tick(241, uptime: 240))
        XCTAssertEqual(exact.card.phase, .pending)
        XCTAssertEqual(exact.card.failures, 26)
        try show(exact)
        let yes = try answer(.accept)
        at(247, uptime: 246)
        XCTAssertNil(try receive(yes, exact))
        XCTAssertEqual(try tick(248)?.card.phase, .blocked)
    }

    func testWrongVolumeUnknownUncollectedCancelledAndSuccessInterruptPendingProof() throws {
        let cases: [DiskReading] = [
            .notCollected, failed(UUID()), .read(volume: { nil }, capacity: { throw CocoaError(.fileReadUnknown) }),
            .read(volume: { disk.uuidString }, capacity: { [:] }),
            .read(volume: { disk.uuidString }, capacity: { throw CancellationError() }),
            .read(volume: { disk.uuidString }, capacity: { [.systemFreeSize: 0] }),
            .read(volume: { disk.uuidString }, capacity: { [.systemFreeSize: 1] }),
        ]
        for (index, item) in cases.enumerated() {
            live.grant?.phone = .init(mac: paired.mac, registration: paired.registration, generation: "other-\(index)")
            host = newHost()
            phone = ReadGapPhone(registration: paired.registration)
            let first = try offer()
            try show(first)
            let yes = try answer(.accept)
            let invalidated = try XCTUnwrap(tick(121, item))
            XCTAssertEqual(invalidated.card.phase, .blocked)
            XCTAssertNil(try receive(yes, first))
            XCTAssertNil(try receive(yes, invalidated))
            XCTAssertEqual(try run(122, through: 242)?.card.phase, .blocked)
        }
    }

    func testBadRouteOrSenderCannotConsumeAValidQuestion() throws {
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        XCTAssertNil(try host.receive(yes, from: "another", for: first) { self.live })
        host.interrupt()
        XCTAssertNil(try receive(yes, first))
        XCTAssertNil(try tick(121, connected: false))
        let reconnected = try XCTUnwrap(tick(122))
        XCTAssertEqual(reconnected.card.id, first.card.id)
        XCTAssertEqual(reconnected.card.phase, .pending)
        phone = ReadGapPhone(registration: paired.registration)
        try show(reconnected)
        XCTAssertEqual(bells, 1)
        let current = try answer(.accept)
        XCTAssertEqual(try receive(current, reconnected)?.saved, true)
        XCTAssertEqual(try tick(123)?.card.phase, .accepted)
    }

    func testSharingStopInSameReplyWinsAndReenablingDoesNotRestoreTheOldQuestion() throws {
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        let combined = PhoneStatus(action: nil, sharingAnswer: SharingAnswer(choice: .decline),
                                   readGapAnswer: yes.readGapAnswer)
        live.sharing = .decline
        XCTAssertNil(try receive(combined, first))
        XCTAssertNil(try tick(121))
        live.sharing = .receive
        let resumed = try XCTUnwrap(tick(122))
        XCTAssertNil(try receive(yes, resumed))
        XCTAssertEqual(resumed.card.phase, .blocked)
        XCTAssertNil(resumed.receipt)
        XCTAssertFalse(resumed.card.active)
    }

    func testPauseBetweenSamplesAndClockRegressionBothInvalidatePendingProof() throws {
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        live.diskShared = false
        try host.pause()
        live.diskShared = true
        XCTAssertNil(try receive(yes, first))
        XCTAssertEqual(try tick(121)?.card.phase, .blocked)

        live.grant?.phone = .init(mac: paired.mac, registration: paired.registration, generation: "second")
        let next = try XCTUnwrap(run(125, through: 245))
        XCTAssertEqual(next.card.phase, .pending)
        XCTAssertNil(try tick(244, uptime: 246))
        XCTAssertEqual(try tick(247)?.card.phase, .blocked)
    }

    func testPhoneReplacementSeesNeitherEarlierQuestionsNorReceipts() throws {
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        XCTAssertEqual(try receive(yes, first)?.saved, true)
        let original = live
        try host.pause(removing: true)
        live.registration = "replacement"
        live.grant?.phone = .init(mac: paired.mac, registration: "replacement", generation: "second")
        XCTAssertNil(try tick(121))
        let other = try XCTUnwrap(run(126, through: 241))
        XCTAssertNotEqual(other.card.id, first.card.id)
        XCTAssertEqual(other.card.phase, .pending)
        XCTAssertNil(other.receipt)
        XCTAssertNil(try receive(yes, first))
        XCTAssertNil(try host.receive(yes, from: "replacement", for: other) { self.live })
        host = newHost()
        live = original
        XCTAssertEqual(try tick(242)?.card.phase, .blocked)
    }

    func testReplacedGrantCannotReuseAcceptedEntryAfterRestart() throws {
        let first = try offer()
        try show(first)
        try receive(answer(.accept), first)
        let old = live
        host = newHost()
        live.grant?.epoch = "grant-2"
        let next = try XCTUnwrap(tick(121))
        XCTAssertFalse(next.card.active)
        XCTAssertEqual(next.card.phase, .blocked)
        host = newHost()
        live = old
        XCTAssertFalse(try XCTUnwrap(tick(122)).card.active)
    }

    func testSharingLostInsideTheHistoryReadSuppressesCardAndReceipt() throws {
        let first = try offer()
        try show(first)
        try receive(answer(.accept), first)
        var lookups = 0
        at(121)
        let result = try host.observe(failed(), at: clock, connected: true) {
            lookups += 1
            if lookups > 1 { self.live.diskShared = false }
            return self.live
        }
        XCTAssertNil(result)
        XCTAssertNil(try tick(122))
        live.diskShared = true
        XCTAssertNil(try tick(123)?.receipt)
    }

    func testLostConsentAtWritePreventsFirstAcceptance() throws {
        let initial = try offer()
        try show(initial)
        let yes = try answer(.accept)
        var reads = 0
        let ack = try host.receive(yes, from: paired.registration, for: initial) {
            reads += 1
            if reads >= 3 { self.live.grant?.canRead = false }
            return self.live
        }
        XCTAssertNil(ack)
        live.grant?.canRead = true
        let after = try XCTUnwrap(tick(121))
        XCTAssertNil(after.card.answer)
        XCTAssertEqual(after.card.phase, .blocked)
    }

    func testRevocationStillTargetsTheSameSavedAcceptanceAsCurrentCountChanges() throws {
        let first = try offer()
        try show(first)
        try receive(answer(.accept), first)
        let recovered = DiskReading.read(volume: { disk.uuidString }, capacity: { [.systemFreeSize: 1] })
        _ = try tick(121, recovered)
        let detected = try XCTUnwrap(run(122, through: 242))
        try show(detected)
        let shown = try XCTUnwrap(phone.card)
        XCTAssertEqual(shown.detectedFailures, 25)
        let more = try XCTUnwrap(tick(243))
        try show(more)
        XCTAssertEqual(phone.card?.detectedFailures, 26)
        XCTAssertTrue(phone.choose(.revoke, for: shown, now: 243))
        let answer = try XCTUnwrap(phone.outbound(registration: paired.registration, now: 243))
        XCTAssertEqual(answer.revoking, shown.answer)
        XCTAssertEqual(try receive(.init(action: nil, readGapAnswer: answer), more)?.saved, true)
        XCTAssertEqual(try tick(244)?.card.phase, .revoked)
    }

    func testRestartWithReusedGrantIdentifierButDifferentObserverRetiresEarlierConsent() throws {
        let first = try offer()
        try show(first)
        try receive(answer(.accept), first)
        let old = live
        host = newHost()
        live.grant?.agent = "other-reader"
        XCTAssertEqual(try tick(121)?.card.phase, .blocked)
        host = newHost()
        live = old
        XCTAssertFalse(try XCTUnwrap(tick(122)).card.active)
    }

    func testTimeBeforeSavedProposalCannotActivateAStoredAcceptanceAfterRestart() throws {
        let first = try offer()
        try show(first)
        try receive(answer(.accept), first)
        host = newHost()
        let back = try XCTUnwrap(tick(10))
        XCTAssertFalse(back.card.active)
        XCTAssertNil(back.card.detectedFailures)
    }

    func testFirstLivePhoneMaySeeAnUnbrokenCurrentFindingButNeverAnOfflineBell() throws {
        XCTAssertNil(try run(0, through: 120, connected: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let first = try XCTUnwrap(tick(121))
        try show(first)
        XCTAssertEqual(bells, 1)
        XCTAssertEqual(first.card.failures, 25)
        XCTAssertEqual(first.card.expires, 1020)
        host.interrupt()
        XCTAssertNil(try tick(122, connected: false))
        phone = ReadGapPhone(registration: paired.registration)
        let current = try XCTUnwrap(tick(123))
        try show(current)
        XCTAssertEqual(current.card.id, first.card.id)
        XCTAssertEqual(bells, 1)
    }

    func testARecoveredOrExpiredOfflineFindingCanNeverBeProposedOnReturn() throws {
        XCTAssertNil(try run(0, through: 120, connected: false))
        let recovered = DiskReading.read(volume: { disk.uuidString }, capacity: { [.systemFreeSize: 0] })
        XCTAssertNil(try tick(121, recovered))
        XCTAssertNil(try run(122, through: 1142, connected: false))
        XCTAssertNil(try tick(1143))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testRemovingAnExternalListEntryCannotReuseItsPreviouslyCollectedFailures() throws {
        live.grant?.alreadyListed = true
        XCTAssertNil(try run(0, through: 115))
        live.grant?.alreadyListed = false
        XCTAssertNil(try tick(120))
        XCTAssertNil(try run(125, through: 235))
        XCTAssertEqual(try tick(240)?.card.phase, .pending)
    }
}
