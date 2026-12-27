import Foundation
import MacLoungeKit
import XCTest

/// Exercise the persisted receiver with genuine, ordered host frames and a separate set of seen IDs.
final class ReadGapPhoneTests: XCTestCase {
    private let tag = "phone-fixture"
    private let volume = UUID()
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var history: DurableFile { DurableFile(url: folder.appendingPathComponent("ReadGapHistory.json")) }
    private var clock = ReadGapHost.Time(now: 0, uptime: 0)
    private lazy var host = ReadGapHost(folder: folder, clock: { [unowned self] in self.clock })
    private lazy var live = ReadGapHost.Live(
        registration: tag, diskShared: true, sharing: .receive,
        grant: .init(phone: .init(mac: "fixture", registration: tag, generation: "first"),
                     epoch: "watch", volume: volume, agent: "tester", agentMac: "fixture",
                     canRead: true, canPropose: true, alreadyListed: false, validFrom: 0, validUntil: 2000))

    override func tearDownWithError() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try super.tearDownWithError()
    }

    private func frame(_ second: TimeInterval) throws -> ReadGapHost.Frame? {
        clock = .init(now: second, uptime: second)
        let disk = DiskReading.read(volume: { self.volume.uuidString }, capacity: { throw CocoaError(.fileReadUnknown) })
        return try host.observe(disk, at: clock, connected: true) { self.live }
    }

    private func offer() throws -> ReadGapHost.Frame {
        for second in stride(from: 0, through: 115, by: 5) { XCTAssertNil(try frame(Double(second))) }
        let first = try XCTUnwrap(frame(120))
        XCTAssertEqual(first.card.measuredAt, 120)
        XCTAssertEqual(first.card.phase, .pending)
        return first
    }

    private func update(_ frame: ReadGapHost.Frame) throws -> MacPoll {
        let poll = MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                           receipt: nil, storage: .init(notice: nil, reply: nil),
                           phoneSharing: .receive, cacheShared: true, readGap: frame.card, readGapReceipt: frame.receipt)
        return try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(poll))
    }

    func testLostCreationRingsOnFirstArrivalOnlyAndSeenWriteFailureStaysQuiet() throws {
        let lost = try offer()
        let arrived = try XCTUnwrap(frame(121))
        XCTAssertEqual(arrived.card.id, lost.card.id)
        var seen = Set<UUID>()
        var phone = ReadGapPhone(registration: tag, history: history)
        let received = try update(arrived)
        XCTAssertEqual(phone.receive(received, registration: tag, now: 121) { seen.insert($0).inserted }, .bell)
        XCTAssertNil(phone.outbound(registration: tag, now: 121))
        phone.interrupt()
        let refreshed = try update(XCTUnwrap(frame(122)))
        XCTAssertNil(phone.receive(refreshed, registration: tag, now: 122) { seen.insert($0).inserted })
        XCTAssertEqual(seen, [lost.card.id])
        XCTAssertEqual(phone.card?.id, lost.card.id)
        XCTAssertNil(phone.outbound(registration: tag, now: 122))
        // A separate first receiver can persist ordering even if it cannot mark a bell as seen.
        let otherHistory = DurableFile(url: folder.appendingPathComponent("other-history.json"))
        var quiet = ReadGapPhone(registration: tag, history: otherHistory)
        XCTAssertNil(quiet.receive(received, registration: tag, now: 121) { _ in false })
        XCTAssertNil(quiet.receive(refreshed, registration: tag, now: 122) { _ in XCTFail(); return true })
        XCTAssertEqual(quiet.card?.phase, .pending)
        XCTAssertNil(quiet.outbound(registration: tag, now: 122))
    }

    func testHistoryCannotRestoreATapOrAcceptAnOlderFrame() throws {
        let first = try update(offer())
        var phone = ReadGapPhone(registration: tag, history: history)
        var marks = Set<UUID>()
        XCTAssertEqual(phone.receive(first, registration: tag, now: 120) { marks.insert($0).inserted }, .bell)
        let shown = try XCTUnwrap(phone.card)
        XCTAssertFalse(phone.choose(nil, for: shown, now: 120))
        XCTAssertTrue(phone.choose(.accept, for: shown, now: 121))
        XCTAssertNil(phone.outbound(registration: "another phone", now: 121))
        XCTAssertNil(phone.outbound(registration: tag, now: 121))
        phone = ReadGapPhone(registration: tag, history: history)
        XCTAssertNil(phone.receive(first, registration: tag, now: 121) { _ in XCTFail(); return true })
        XCTAssertNil(phone.card)
        let next = try update(XCTUnwrap(frame(122)))
        XCTAssertNil(phone.receive(next, registration: tag, now: 122) { marks.insert($0).inserted })
        XCTAssertEqual(phone.card?.id, shown.id)
        XCTAssertNil(phone.outbound(registration: tag, now: 122))
        XCTAssertNil(phone.receive(first, registration: tag, now: 123) { _ in XCTFail(); return true })
        XCTAssertEqual(phone.card?.measuredAt, 122)
        XCTAssertFalse(phone.choose(.accept, for: shown, now: 126), "The original displayed sample has aged out.")
        let fresh = try XCTUnwrap(phone.card)
        XCTAssertTrue(phone.choose(.reject, for: fresh, now: 126))
        XCTAssertNil(phone.outbound(registration: tag, now: 127.01))
        XCTAssertEqual(marks.count, 1)
    }

    func testHistoryWriteFailureSuppressesCardBellAndReply() throws {
        let first = try update(offer())
        // A valid filename whose longer atomic draft would exceed the volume's filename limit.
        let failing = DurableFile(url: folder.appendingPathComponent(String(repeating: "x", count: 230)))
        XCTAssertNil(try failing.read())
        var phone = ReadGapPhone(registration: tag, history: failing)
        XCTAssertNil(phone.receive(first, registration: tag, now: 120) { _ in XCTFail(); return true })
        XCTAssertNil(phone.card)
        XCTAssertNil(phone.outbound(registration: tag, now: 120))
        XCTAssertNil(phone.receive(try update(XCTUnwrap(frame(121))), registration: tag, now: 121) { _ in
            XCTFail()
            return true
        })
        XCTAssertNil(phone.card)
    }

    func testRestoredPausedAcceptanceCanBeRevokedAfterTheOfferExpires() throws {
        let first = try offer()
        var phone = ReadGapPhone(registration: tag, history: history)
        phone.receive(try update(first), registration: tag, now: 120) { _ in true }
        let offered = try XCTUnwrap(phone.card)
        XCTAssertTrue(phone.choose(.accept, for: offered, now: 120))
        let answer = try XCTUnwrap(phone.outbound(registration: tag, now: 120))
        let receipt = try host.receive(PhoneStatus(action: nil, readGapAnswer: answer),
                                       from: tag, for: first) { self.live }
        XCTAssertEqual(receipt?.saved, true)
        live.grant?.canRead = false
        let paused = try XCTUnwrap(frame(first.card.expires + 1))
        phone = ReadGapPhone(registration: tag, history: history)
        XCTAssertNil(phone.receive(try update(paused), registration: tag, now: clock.now) { _ in XCTFail(); return true })
        let saved = try XCTUnwrap(phone.card)
        XCTAssertEqual(saved.phase, .accepted)
        XCTAssertFalse(saved.active)
        XCTAssertNil(saved.detectedFailures)
        XCTAssertNil(phone.outbound(registration: tag, now: clock.now))
        XCTAssertTrue(phone.choose(.revoke, for: saved, now: clock.now))
        let revocation = try XCTUnwrap(phone.outbound(registration: tag, now: clock.now))
        XCTAssertEqual(revocation.revoking, answer.id)
        XCTAssertNotEqual(revocation.id, answer.id)
        phone.interrupt()
        XCTAssertNil(phone.outbound(registration: tag, now: clock.now))
    }
}
