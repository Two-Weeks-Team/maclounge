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

    func testIndependentDiskFrameRequiresSharedStorageAndSettledReceivingEvenWithoutRoomSpace() throws {
        let frame = try offer()
        let storage = MacStorage(notice: nil, reply: nil)
        let revision = UUID()
        func poll(_ sharing: PhoneSharing?, _ disk: MacStorage?, stopping: Bool = false,
                  room: RoomFrame? = nil) -> MacPoll {
            MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                    receipt: nil, storage: disk, room: room, phoneSharing: sharing, sharingRevision: revision,
                    sharingStopPending: stopping, cacheShared: false).withReadGap(frame)
        }
        for withheld in [poll(.receive, nil), poll(.receive, storage, stopping: true),
                         poll(.receive, .init(notice: nil, reply: nil, withheld: true)),
                         poll(.unreadable, storage), poll(.notAsked, storage), poll(.decline, storage), poll(nil, storage)] {
            XCTAssertNil(withheld.readGap)
            XCTAssertNil(withheld.readGapReceipt)
        }
        let room = RoomFrame(sessionID: "s", kind: .delta, roomID: "r",
                             lines: [.init(seq: 1, author: "a", text: String(repeating: "a", count: Wire.maximumBodyLength))])
        let trimmed = poll(.receive, storage, room: room).fittingRoom()
        XCTAssertNil(trimmed.room)
        XCTAssertEqual(trimmed.sharingRevision, revision)
        XCTAssertEqual(trimmed.readGap, frame.card)
        XCTAssertEqual(trimmed.cacheShared, false)
        let cleared = trimmed.withoutReadGap()
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(cleared)) as? [String: Any]
        XCTAssertNil(try XCTUnwrap(body)["readGapShared"])
        XCTAssertNil(cleared.readGap)
        XCTAssertEqual(cleared.cacheShared, false)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(trimmed)) as? [String: Any])
        func decode() throws -> MacPoll {
            try JSONDecoder().decode(MacPoll.self, from: JSONSerialization.data(withJSONObject: raw))
        }
        XCTAssertEqual(try decode(), trimmed)
        raw["sharingStopPending"] = true
        XCTAssertNil(try decode().readGap)
        raw["sharingStopPending"] = false
        raw["readGapShared"] = nil
        XCTAssertNil(try decode().readGap)
        raw["cacheShared"] = true
        XCTAssertEqual(try decode().readGap, frame.card, "Older senders required both settings.")
        for unknown in [false, NSNull(), "yes"] as [Any] {
            raw["readGapShared"] = unknown
            XCTAssertNil(try decode().readGap)
        }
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
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let path = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("ReadGap-") })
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

    private func storedAcceptance() throws -> (Host.Frame, PhoneStatus) {
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        XCTAssertEqual(try receive(yes, first)?.saved, true)
        let frame = try XCTUnwrap(tick(121))
        XCTAssertTrue(frame.card.active)
        XCTAssertEqual(frame.receipt?.id, yes.readGapAnswer?.id)
        return (frame, yes)
    }

    private func assertRetiredAfterReturn(_ old: PhoneStatus) throws {
        host = newHost()
        let returned = try XCTUnwrap(tick(123))
        XCTAssertFalse(returned.card.active)
        XCTAssertEqual(returned.card.phase, .blocked)
        XCTAssertNil(returned.receipt)
        XCTAssertNil(try receive(old, returned))
        XCTAssertFalse(try XCTUnwrap(tick(124)).card.active)
    }

    func testReplacedActorAtFinalSendCheckRetiresAcceptanceAcrossRestart() throws {
        let (_, yes) = try storedAcceptance()
        var replacement = live
        replacement.grant?.agent = "another-reader"
        at(122)
        var reads = 0
        let stale = try host.observe(failed(), at: clock, connected: true) {
            reads += 1
            return reads == 3 ? replacement : self.live
        }
        XCTAssertGreaterThanOrEqual(reads, 3)
        XCTAssertNil(stale)
        try assertRetiredAfterReturn(yes)
    }

    func testReplacedGenerationInsideOfferCheckCannotResurfaceOnNextPoll() throws {
        let (_, yes) = try storedAcceptance()
        var replacement = live
        replacement.grant?.phone = .init(mac: paired.mac, registration: paired.registration, generation: "second")
        at(122)
        var reads = 0
        let stale = try host.observe(failed(), at: clock, connected: true) {
            reads += 1
            return reads == 2 ? replacement : self.live
        }
        XCTAssertNil(stale)
        try assertRetiredAfterReturn(yes)
    }

    func testReplacedEpochWhileHandlingAReplyRetiresStoredAcceptance() throws {
        let (frame, yes) = try storedAcceptance()
        var replacement = live
        replacement.grant?.epoch = "another-assignment"
        XCTAssertNil(try host.receive(yes, from: paired.registration, for: frame) { replacement })
        try assertRetiredAfterReturn(yes)
    }

    func testReplacedActorAtReplyReadInsideLockRetiresAcceptance() throws {
        let (frame, yes) = try storedAcceptance()
        var replacement = live
        replacement.grant?.agent = "another-reader"
        var reads = 0
        XCTAssertNil(try host.receive(yes, from: paired.registration, for: frame) {
            reads += 1
            return reads == 2 ? replacement : self.live
        })
        try assertRetiredAfterReturn(yes)
    }

    func testReplacedVolumeOnAuthenticatedStatusWithoutChoiceRetiresAcceptance() throws {
        let (frame, yes) = try storedAcceptance()
        var replacement = live
        replacement.grant?.volume = UUID()
        XCTAssertNil(try host.receive(PhoneStatus(action: nil), from: paired.registration, for: frame) { replacement })
        try assertRetiredAfterReturn(yes)
    }

    func testTemporaryLossWithoutReplacementDoesNotEraseSavedAcceptance() throws {
        let (frame, yes) = try storedAcceptance()
        var temporary = live
        temporary.grant = nil
        XCTAssertNil(try host.receive(yes, from: paired.registration, for: frame) { temporary })
        host = newHost()
        let restored = try XCTUnwrap(tick(123))
        XCTAssertTrue(restored.card.active)
        XCTAssertEqual(restored.card.answer, yes.readGapAnswer?.id)
        XCTAssertNil(restored.receipt)
        XCTAssertNil(restored.card.detectedFailures)
    }

    func testReplacedActorBetweenFirstSaveAndReceiptCannotExposeAnOldChoice() throws {
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        var replacement = live
        replacement.grant?.agent = "another-reader"
        var reads = 0
        XCTAssertNil(try host.receive(yes, from: paired.registration, for: first) {
            reads += 1
            return reads == 4 ? replacement : self.live
        })
        XCTAssertGreaterThanOrEqual(reads, 4)
        try assertRetiredAfterReturn(yes)
    }

    func testMaySendChecksOriginalDeadlineAndScopeAgainWithoutNewMeasurement() throws {
        let start = try offer()
        XCTAssertTrue(try host.maySend(start) { self.live })
        _ = try run(125, through: 1015)
        let lastPoll = try XCTUnwrap(tick(1019))
        XCTAssertFalse(try host.maySend(start) { self.live })
        XCTAssertTrue(try host.maySend(lastPoll) { self.live })
        at(1020)
        XCTAssertFalse(try host.maySend(lastPoll) { self.live })
        XCTAssertEqual(try tick(1021)?.card.phase, .blocked)
    }

    func testMaySendAfterEpochSwapRetiresAcceptanceBeforeFallback() throws {
        let (frame, answer) = try storedAcceptance()
        XCTAssertTrue(try host.maySend(frame) { self.live })
        var replacement = live
        replacement.grant?.epoch = "different"
        XCTAssertFalse(try host.maySend(frame) { replacement })
        XCTAssertFalse(try host.maySend(frame) { self.live })
        try assertRetiredAfterReturn(answer)
    }

    func testMaySendRejectsAnExpiredFrameEvenIfTheSameGrantWasExtended() throws {
        live.grant?.validUntil = 122
        let (frame, answer) = try storedAcceptance()
        at(122)
        live.grant?.validUntil = 240
        XCTAssertFalse(try host.maySend(frame) { self.live })
        XCTAssertNil(try receive(answer, frame))
        XCTAssertNil(try tick(123)?.receipt)
    }

    func testMaySendRejectsChangesOfReadScopeAndCurrentList() throws {
        let frame = try offer()
        live.grant?.canRead = false
        XCTAssertFalse(try host.maySend(frame) { self.live })
        live.grant?.canRead = true
        XCTAssertFalse(try host.maySend(frame) { self.live })
        let next = try XCTUnwrap(tick(121))
        XCTAssertEqual(next.card.phase, .blocked)
        live.grant?.alreadyListed = true
        XCTAssertFalse(try host.maySend(next) { self.live })
    }

    private func recovery() -> DiskReading {
        DiskReading.read(volume: { disk.uuidString }, capacity: { [.systemFreeSize: 0] })
    }

    func testLateDetectionCannotReplaceARecoveryOrANewerLargerCount() throws {
        let (saved, _) = try storedAcceptance()
        try show(saved)
        _ = try tick(122, recovery())
        let detection = try XCTUnwrap(run(123, through: 243))
        try show(detection)
        XCTAssertEqual(phone.card?.detectedFailures, 25)
        let more = try XCTUnwrap(tick(244))
        try show(more)
        try show(detection)
        XCTAssertEqual(phone.card?.detectedFailures, 26)
        let recovered = try XCTUnwrap(tick(245, recovery()))
        try show(recovered)
        try show(more)
        XCTAssertEqual(phone.card?.active, true)
        XCTAssertNil(phone.card?.detectedFailures)
        XCTAssertEqual(bells, 1)
    }

    func testLateActiveCannotReplacePausedStateOrReappearAfterAnInterruption() throws {
        let (active, _) = try storedAcceptance()
        try show(active)
        live.grant?.canRead = false
        let paused = try XCTUnwrap(tick(122))
        try show(paused)
        XCTAssertEqual(phone.card?.active, false)
        try show(active)
        XCTAssertEqual(phone.card?.active, false)
        phone.interrupt()
        try show(active)
        XCTAssertNil(phone.card)
        try show(try XCTUnwrap(tick(123)))
        XCTAssertEqual(phone.card?.active, false)
        live.grant?.canRead = true
        try show(try XCTUnwrap(tick(124)))
        XCTAssertEqual(phone.card?.active, true)
        XCTAssertEqual(phone.card?.answer, active.card.answer)
    }

    func testLateOriginalMeasurementAndFutureClockCannotAuthorizeButtonsOrAReply() throws {
        let first = try offer()
        try show(first)
        let shown = try XCTUnwrap(phone.card)
        XCTAssertFalse(phone.choose(.accept, for: shown, now: 119.999))
        phone.interrupt()
        let second = try XCTUnwrap(tick(121))
        try show(second)
        let current = try XCTUnwrap(phone.card)
        XCTAssertFalse(phone.choose(.accept, for: current, now: 126.001))
        phone.interrupt()
        let third = try XCTUnwrap(tick(122))
        try show(third)
        XCTAssertTrue(phone.choose(.accept, for: try XCTUnwrap(phone.card), now: 127))
        XCTAssertNil(phone.outbound(registration: paired.registration, now: 127.001))
    }

    func testLateOrFutureFirstDeliveryDoesNotBecomeAValidCurrentState() throws {
        let first = try offer()
        at(119.99)
        try show(first)
        XCTAssertNil(phone.card)
        XCTAssertEqual(bells, 0)
        phone.interrupt()
        at(125.001)
        try show(first)
        XCTAssertNil(phone.card)
        XCTAssertEqual(bells, 0)
    }

    func testLateButtonIsRejectedWhileARecentButtonOnSameQuestionRemainsUsable() throws {
        let first = try offer()
        try show(first)
        let oldest = try XCTUnwrap(phone.card)
        try show(try XCTUnwrap(tick(125)))
        let previous = try XCTUnwrap(phone.card)
        try show(try XCTUnwrap(tick(126)))
        XCTAssertFalse(phone.choose(.accept, for: oldest, now: 126))
        XCTAssertTrue(phone.choose(.accept, for: previous, now: 126))
        XCTAssertEqual(phone.outbound(registration: paired.registration, now: 126)?.proposal, first.card.id)
    }

    func testLateUnorderedLegacyStateWithoutEitherStampMustStayUnavailable() throws {
        let (accepted, _) = try storedAcceptance()
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(accepted.card)) as? [String: Any])
        for key in ["sequence", "measuredAt"] {
            var legacy = fields
            legacy[key] = nil
            let unmarked = try JSONDecoder().decode(ReadGapCard.self, from: JSONSerialization.data(withJSONObject: legacy))
            var fresh = ReadGapPhone(registration: "paired")
            let poll = MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                               receipt: nil, storage: .init(notice: nil, reply: nil),
                               phoneSharing: .receive, cacheShared: true, readGap: unmarked)
            XCTAssertNil(fresh.receive(poll, registration: "paired", now: 121) { _ in XCTFail(); return true })
            XCTAssertNil(fresh.card)
        }
    }

    func testLateFramesCarryOriginalMeasurementAndIncreaseAcrossMacRestart() throws {
        let (first, _) = try storedAcceptance()
        at(124)
        XCTAssertTrue(try host.maySend(first) { self.live })
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(first.card)) as? [String: Any])
        XCTAssertEqual(fields["measuredAt"] as? Double, 121)
        let older = try XCTUnwrap(fields["sequence"] as? NSNumber)
        XCTAssertGreaterThan(older.uint64Value, 0)
        host = newHost()
        let next = try XCTUnwrap(tick(125))
        let fresh = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(next.card)) as? [String: Any])
        XCTAssertGreaterThan(try XCTUnwrap(fresh["sequence"] as? NSNumber).uint64Value, older.uint64Value)
        XCTAssertEqual(fresh["measuredAt"] as? Double, 125)
        XCTAssertEqual(first.card.id, next.card.id)
        XCTAssertEqual(first.card.answer, next.card.answer)
    }

    func testLatePositionNeedsBothOrderingFieldsToAdvance() throws {
        let (active, _) = try storedAcceptance()
        try show(active)
        live.grant?.canRead = false
        let paused = try XCTUnwrap(tick(122))
        try show(paused)
        let sequence = try XCTUnwrap(paused.card.sequence)
        for (number, at) in [(sequence, 123.0), (sequence + 1, 122.0),
                             (sequence + 1, 121.5), (sequence - 1, 123.0)] {
            let old = active.card.stamped(sequence: number, measuredAt: at)
            let poll = MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                               receipt: nil, storage: .init(notice: nil, reply: nil),
                               phoneSharing: .receive, cacheShared: true, readGap: old)
            XCTAssertNil(phone.receive(poll, registration: "paired", now: 123) { _ in XCTFail(); return true })
            XCTAssertEqual(phone.card?.active, false)
        }
    }

    func testLatePositionCannotBeReissuedIfTheMacReservationIsUnreadable() throws {
        let (active, _) = try storedAcceptance()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let record = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("Delivery-") })
        let bound = try Data(contentsOf: record)
        XCTAssertNotNil(try tick(122))
        XCTAssertEqual(try Data(contentsOf: record), bound)
        for invalid in [Data("?".utf8), Data("2".utf8), Data(String(UInt64.max).utf8)] {
            try DurableFile(url: record).write(invalid)
            host = newHost()
            XCTAssertThrowsError(try tick(123))
            XCTAssertEqual(try Data(contentsOf: record), invalid)
        }
        try DurableFile(url: record).write(bound)
        host = newHost()
        let restored = try XCTUnwrap(tick(124))
        XCTAssertGreaterThan(try XCTUnwrap(restored.card.sequence), try XCTUnwrap(active.card.sequence))
        XCTAssertEqual(restored.card.answer, active.card.answer)
        XCTAssertTrue(restored.card.active)
    }

    private let phoneHistory = DurableFile(url: ReadGapTestFiles.directory.appendingPathComponent(UUID().uuidString))
    private func relaunchPhone() { phone = ReadGapPhone(registration: paired.registration, history: phoneHistory) }

    func testPhoneRestartRejectsOlderActiveFrameAndRestoresFreshSavedAcceptance() throws {
        relaunchPhone()
        let (accepted, yes) = try storedAcceptance()
        try show(accepted)
        live.grant?.canRead = false
        let paused = try XCTUnwrap(tick(122))
        try show(paused)
        let newerPaused = try XCTUnwrap(tick(123))
        try show(newerPaused)
        relaunchPhone()
        try show(accepted)
        XCTAssertNil(phone.card)
        try show(newerPaused)
        XCTAssertNil(phone.card)
        live.grant?.canRead = true
        host = newHost()
        let current = try XCTUnwrap(tick(124))
        try show(current)
        XCTAssertEqual(phone.card?.answer, yes.readGapAnswer?.id)
        XCTAssertEqual(phone.card?.active, true)
        XCTAssertNil(phone.outbound(registration: paired.registration, now: 124))
        XCTAssertEqual(bells, 1)
    }

    func testPhoneRestartCannotRestoreAnOldDetectionAfterRecovery() throws {
        relaunchPhone()
        let (accepted, _) = try storedAcceptance()
        try show(accepted)
        _ = try tick(122, recovery())
        let detected = try XCTUnwrap(run(123, through: 243))
        try show(detected)
        XCTAssertEqual(phone.card?.detectedFailures, 25)
        let restored = try XCTUnwrap(tick(244, recovery()))
        try show(restored)
        XCTAssertNil(phone.card?.detectedFailures)
        relaunchPhone()
        try show(detected)
        XCTAssertNil(phone.card)
        try show(try XCTUnwrap(tick(245, recovery())))
        XCTAssertEqual(phone.card?.active, true)
        XCTAssertNil(phone.card?.detectedFailures)
    }

    func testPhoneRestartWhenHistoryIsUnreadableCannotRingOrApprove() throws {
        let invalid = Data("not a saved position".utf8)
        try phoneHistory.write(invalid)
        relaunchPhone()
        try show(offer())
        XCTAssertNil(phone.card)
        XCTAssertEqual(bells, 0)
        XCTAssertEqual(try phoneHistory.read(), invalid)
    }

    func testPhoneRestartRestoresSavedAnswerAfterLossButNeverResendsTheQueuedTap() throws {
        relaunchPhone()
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        XCTAssertEqual(try receive(yes, first)?.saved, true)
        relaunchPhone()
        XCTAssertNil(phone.card)
        XCTAssertNil(phone.outbound(registration: paired.registration, now: 120))
        let confirmed = try XCTUnwrap(tick(121))
        try show(confirmed)
        XCTAssertEqual(phone.card?.answer, yes.readGapAnswer?.id)
        XCTAssertTrue(try XCTUnwrap(phone.card).active)
        let data = try XCTUnwrap(phoneHistory.read())
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(stored.keys), ["registration", "sequence", "measuredAt"])
        XCTAssertNil(phone.outbound(registration: paired.registration, now: 121))
    }

    func testPhoneRestartRequiresADurablePositionAndSeparatesRegistrations() throws {
        let first = try offer()
        let parent = DurableFile(url: ReadGapTestFiles.directory.appendingPathComponent(UUID().uuidString))
        try parent.write(Data("not a directory".utf8))
        phone = ReadGapPhone(registration: paired.registration,
                             history: DurableFile(url: parent.url.appendingPathComponent("missing")))
        try show(first)
        XCTAssertNil(phone.card)
        XCTAssertEqual(bells, 0)
        let old: [String: Any] = ["registration": "previous", "sequence": 5000, "measuredAt": 900]
        try phoneHistory.write(JSONSerialization.data(withJSONObject: old))
        relaunchPhone()
        try show(first)
        XCTAssertEqual(phone.card?.phase, .pending)
        XCTAssertEqual(bells, 1)
    }

    func testLeaseRenewalCannotExtendTheFrameWhileWaitingForFirstAnswer() throws {
        live.grant?.validUntil = 121
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        XCTAssertTrue(try host.maySend(first) { self.live })
        at(121)
        live.grant?.validUntil = 150
        XCTAssertNil(try receive(yes, first))
        let next = try XCTUnwrap(tick(122))
        XCTAssertEqual(next.card.phase, .blocked)
        XCTAssertNil(next.card.answer)
        XCTAssertNil(next.receipt)
    }

    func testLeaseRenewalCannotExtendFirstAcceptanceWhileWritingIt() throws {
        live.grant?.validUntil = 121
        let first = try offer()
        try show(first)
        let yes = try answer(.accept)
        var reads = 0
        let result = try host.receive(yes, from: paired.registration, for: first) {
            reads += 1
            if reads == 3 {
                self.at(121)
                self.live.grant?.validUntil = 150
            }
            return self.live
        }
        XCTAssertNil(result)
        let next = try XCTUnwrap(tick(122))
        XCTAssertEqual(next.card.phase, .blocked)
        XCTAssertNil(next.card.answer)
    }

    func testLeaseThatStartsAfterMeasurementCannotValidateTheOldFrame() throws {
        let first = try offer()
        at(121)
        live.grant?.validFrom = 121
        XCTAssertFalse(try host.maySend(first) { self.live })
        XCTAssertEqual(try tick(122)?.card.phase, .blocked)
    }

    func testLeaseWithMissingMeasurementOrFutureClockSuspendsAnExistingChoice() throws {
        let first = try offer()
        try show(first)
        _ = try answer(.accept)
        let next = try XCTUnwrap(tick(121))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(next.card)) as? [String: Any])
        for time in [nil, 122.0] as [Double?] {
            var fields = json
            fields["measuredAt"] = time
            let card = try JSONDecoder().decode(ReadGapCard.self, from: JSONSerialization.data(withJSONObject: fields))
            let poll = MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                               receipt: nil, storage: .init(notice: nil, reply: nil),
                               phoneSharing: .receive, cacheShared: true, readGap: card)
            XCTAssertNil(phone.receive(poll, registration: "paired", now: 121) { _ in XCTFail(); return true })
            XCTAssertNil(phone.card)
            XCTAssertNil(phone.outbound(registration: "paired", now: 121))
            if time == nil {
                phone = ReadGapPhone(registration: "paired")
                try show(first)
                _ = try answer(.accept)
            }
        }
    }

    func testLeaseInterruptionInsideTheLockDoesNotApplyAnOlderRevoke() throws {
        let (saved, _) = try storedAcceptance()
        try show(saved)
        let stop = try answer(.revoke)
        var reads = 0
        var hold = live
        hold.grant = nil
        XCTAssertNil(try host.receive(stop, from: paired.registration, for: saved) {
            reads += 1
            return reads == 2 ? hold : self.live
        })
        let next = try XCTUnwrap(tick(122))
        XCTAssertEqual(next.card.phase, .accepted)
        XCTAssertTrue(next.card.active)
        XCTAssertNil(next.card.revocation)
        XCTAssertNil(next.receipt)
    }

    func testColdStartAnotherRegistrationGenerationRetiresEarlierAcceptanceEvenWithoutANewOffer() throws {
        let (_, yes) = try storedAcceptance()
        let original = live
        host = newHost()
        live.grant?.phone = .init(mac: paired.mac, registration: paired.registration, generation: "replaced")
        XCTAssertNil(try tick(122))
        live = original
        try assertRetiredAfterReturn(yes)
    }

    func testColdStartAfterRemovingRegistrationBeforeTheNextSampleRetiresEarlierAcceptance() throws {
        let (_, yes) = try storedAcceptance()
        host = newHost()
        try host.pause(removing: true)
        try assertRetiredAfterReturn(yes)
    }

    func testColdStartAnotherPhoneSeenAfterATemporaryPermissionGapRetiresEarlierAcceptance() throws {
        let (_, yes) = try storedAcceptance()
        let original = live
        try host.pause()
        live.registration = "new-registration"
        live.grant?.phone = .init(mac: paired.mac, registration: "new-registration", generation: "second")
        XCTAssertNil(try tick(122))
        live = original
        try assertRetiredAfterReturn(yes)
    }

    func testColdStartRequiresAValidLocalSelectionAndDoesNotReplaceDamagedBytes() throws {
        let (saved, _) = try storedAcceptance()
        let pointer = DurableFile(url: folder.appendingPathComponent("CurrentReadGap"))
        let original = try XCTUnwrap(pointer.read())
        XCTAssertEqual(original.count, 64)
        let invalid = Data(repeating: 47, count: 64)
        try pointer.write(invalid)
        host = newHost()
        XCTAssertThrowsError(try tick(122))
        XCTAssertEqual(try pointer.read(), invalid)
        try pointer.write(original)
        host = newHost()
        let next = try XCTUnwrap(tick(123))
        XCTAssertEqual(next.card.answer, saved.card.answer)
        XCTAssertTrue(next.card.active)
    }
}
