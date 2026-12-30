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

    func testWaitingBehindAnEarlierQuestionSurvivesAnInterruptionWithoutConsumingTheBell() throws {
        let first = try offer()
        var phone = ReadGapPhone(registration: tag, history: history)
        var seen = Set<UUID>()
        XCTAssertTrue(phone.receive(try update(first), registration: tag, now: 120))
        let hidden = try XCTUnwrap(phone.card)
        XCTAssertTrue(phone.receive(try update(XCTUnwrap(frame(121))), registration: tag, now: 121))
        XCTAssertNil(phone.announce(hidden, registration: tag, now: 121) { _ in XCTFail(); return true })
        phone.interrupt()
        XCTAssertNil(phone.announce(hidden, registration: tag, now: 122) { _ in XCTFail(); return true })
        XCTAssertNil(phone.outbound(registration: tag, now: 122))
        _ = try frame(126)
        let current = try update(XCTUnwrap(frame(127)))
        XCTAssertTrue(phone.receive(current, registration: tag, now: 127))
        let visible = try XCTUnwrap(phone.card)
        XCTAssertEqual(visible.id, first.card.id)
        XCTAssertEqual(visible.expires, first.card.expires)
        XCTAssertTrue(seen.isEmpty)
        XCTAssertNil(phone.announce(visible, registration: "new", now: 127) { _ in XCTFail(); return true })
        XCTAssertEqual(phone.announce(visible, registration: tag, now: 127) { seen.insert($0).inserted }, .bell)
        XCTAssertNil(phone.announce(visible, registration: tag, now: 127) { seen.insert($0).inserted })
        XCTAssertNil(phone.outbound(registration: tag, now: 127))
        phone = ReadGapPhone(registration: tag, history: history)
        XCTAssertFalse(phone.receive(current, registration: tag, now: 128))
        XCTAssertTrue(phone.receive(try update(XCTUnwrap(frame(128))), registration: tag, now: 128))
        let restored = try XCTUnwrap(phone.card)
        XCTAssertNil(phone.announce(restored, registration: tag, now: 128) { seen.insert($0).inserted })
        XCTAssertEqual(seen, [first.card.id])
        XCTAssertNil(phone.outbound(registration: tag, now: 128))
    }

    func testAWaitingAnnouncementCannotOutliveItsEvidenceRegistrationOrDeadline() throws {
        let first = try offer()
        var phone = ReadGapPhone(registration: tag, history: history)
        let initial = try update(first)
        XCTAssertTrue(phone.receive(initial, registration: tag, now: 120))
        let hidden = try XCTUnwrap(phone.card)
        XCTAssertNil(phone.announce(hidden, registration: tag, now: 125.01) { _ in XCTFail(); return true })
        XCTAssertFalse(phone.receive(initial, registration: "replacement", now: 125.01))
        XCTAssertNil(phone.card)
        XCTAssertNil(phone.outbound(registration: tag, now: 125.01))
        let pastDeadline = try XCTUnwrap(frame(first.card.expires))
        XCTAssertEqual(pastDeadline.card.phase, .blocked)
        XCTAssertTrue(phone.receive(try update(pastDeadline), registration: tag, now: clock.now))
        XCTAssertNil(phone.announce(hidden, registration: tag, now: clock.now) { _ in XCTFail(); return true })
        XCTAssertFalse(phone.choose(.accept, for: hidden, now: clock.now))
        XCTAssertNil(phone.outbound(registration: tag, now: clock.now))
    }

    func testUnreadableMissingForeignAndRegressingHistoryNeverStartANewChain() throws {
        var phone = ReadGapPhone(registration: tag, history: history)
        XCTAssertTrue(phone.receive(try update(offer()), registration: tag, now: 120))
        let older = try XCTUnwrap(history.read())
        XCTAssertTrue(phone.receive(try update(XCTUnwrap(frame(121))), registration: tag, now: 121))
        let valid = try XCTUnwrap(history.read())
        var foreign = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        foreign["registration"] = "another registration"
        let values: [Data?] = [Data("not a record".utf8), nil,
                               try JSONSerialization.data(withJSONObject: foreign), older]
        for (index, value) in values.enumerated() {
            if let value { try history.write(value) } else { try history.remove() }
            let packet = try update(XCTUnwrap(frame(122 + Double(index))))
            XCTAssertFalse(phone.receive(packet, registration: tag, now: clock.now))
            XCTAssertEqual(phone.historyIssue, .unverified)
            phone.interrupt()
            phone.recheckHistory()
            XCTAssertEqual(phone.historyIssue, .unverified)
            XCTAssertNil(phone.card)
            XCTAssertNil(phone.outbound(registration: tag, now: clock.now))
            XCTAssertEqual(try history.read(), value, "Do not overwrite, recreate or repair another record.")
        }
        try history.write(valid)
        phone.recheckHistory()
        XCTAssertEqual(phone.historyIssue, .waiting)
        XCTAssertNil(phone.card)
        XCTAssertTrue(phone.receive(try update(XCTUnwrap(frame(126))), registration: tag, now: 126))
        XCTAssertEqual(phone.card?.measuredAt, 126)
        XCTAssertNil(phone.historyIssue)
        XCTAssertNil(phone.outbound(registration: tag, now: 126))
    }

    #if DEBUG
    func testReadGapRevokeAfterTransientWriteFailureRequiresAnotherExplicitTap() throws {
        let first = try offer()
        var phone = ReadGapPhone(registration: tag, history: history)
        XCTAssertTrue(phone.receive(try update(first), registration: tag, now: 120))
        XCTAssertTrue(phone.choose(.accept, for: try XCTUnwrap(phone.card), now: 120))
        let answer = try XCTUnwrap(phone.outbound(registration: tag, now: 120))
        let saved = try host.receive(PhoneStatus(action: nil, readGapAnswer: answer), from: tag, for: first) { self.live }
        XCTAssertEqual(saved?.saved, true)
        XCTAssertTrue(phone.receive(try update(XCTUnwrap(frame(121))), registration: tag, now: 121))
        let active = try XCTUnwrap(phone.card)
        XCTAssertTrue(active.active)
        XCTAssertEqual(active.answer, answer.id)
        let prior = try XCTUnwrap(history.read())
        XCTAssertTrue(phone.choose(.revoke, for: active, now: 121))
        let dropped = try XCTUnwrap(phone.outbound(registration: tag, now: 121))
        let failed = try update(XCTUnwrap(frame(122)))
        phone.failNextHistoryWriteForTesting()
        XCTAssertFalse(phone.receive(failed, registration: tag, now: 122))
        XCTAssertEqual(phone.historyIssue, .unavailable)
        XCTAssertEqual(try history.read(), prior)
        XCTAssertNil(phone.card)
        XCTAssertNil(phone.outbound(registration: tag, now: 122))
        phone.interrupt()
        phone.recheckHistory()
        XCTAssertEqual(phone.historyIssue, .waiting)
        XCTAssertNil(phone.card)
        XCTAssertFalse(phone.receive(failed, registration: tag, now: 123))
        XCTAssertEqual(try history.read(), prior)
        let fresh = try update(XCTUnwrap(frame(123)))
        XCTAssertTrue(phone.receive(fresh, registration: tag, now: 123))
        XCTAssertNil(phone.historyIssue)
        XCTAssertNotEqual(try history.read(), prior)
        let recovered = try XCTUnwrap(phone.card)
        XCTAssertTrue(recovered.active)
        XCTAssertEqual(recovered.answer, answer.id)
        XCTAssertNil(phone.announce(recovered, registration: tag, now: 123) { _ in XCTFail(); return true })
        XCTAssertNil(phone.outbound(registration: tag, now: 123))
        XCTAssertFalse(phone.choose(.revoke, for: active, now: 123), "The pre-failure view cannot act.")
        XCTAssertTrue(phone.choose(.revoke, for: recovered, now: 123))
        let chosen = try XCTUnwrap(phone.outbound(registration: tag, now: 123))
        XCTAssertEqual(chosen.revoking, answer.id)
        XCTAssertNotEqual(chosen.id, dropped.id)
    }

    func testNewerDurablePositionAlsoWinsAfterAWriteFailure() throws {
        var phone = ReadGapPhone(registration: tag, history: history)
        XCTAssertTrue(phone.receive(try update(offer()), registration: tag, now: 120))
        phone.failNextHistoryWriteForTesting()
        let failed = try update(XCTUnwrap(frame(121)))
        XCTAssertFalse(phone.receive(failed, registration: tag, now: 121))
        let delayed = try update(XCTUnwrap(frame(122)))
        let ahead = try update(XCTUnwrap(frame(123)))
        var other = ReadGapPhone(registration: tag, history: history)
        XCTAssertTrue(other.receive(ahead, registration: tag, now: 123))
        let newer = try XCTUnwrap(history.read())
        XCTAssertFalse(phone.receive(delayed, registration: tag, now: 123))
        XCTAssertFalse(phone.receive(ahead, registration: tag, now: 123))
        XCTAssertEqual(try history.read(), newer)
        XCTAssertNil(phone.card)
        XCTAssertNil(phone.outbound(registration: tag, now: 123))
        XCTAssertTrue(phone.receive(try update(XCTUnwrap(frame(124))), registration: tag, now: 124))
        XCTAssertNil(phone.historyIssue)
        XCTAssertEqual(phone.card?.measuredAt, 124)
    }

    private func previousHistory(_ identifier: String, sequence: Int = 5000) throws -> Data {
        let value: [String: Any] = ["registration": identifier, "sequence": sequence, "measuredAt": 900]
        return try JSONSerialization.data(withJSONObject: value)
    }

    func testFirstWriteRecoversFromVerifiedEmptyOrSamePreviousRegistrationWithFreshAcceptance() throws {
        let first = try offer()
        var original = ReadGapPhone(registration: tag)
        XCTAssertTrue(original.receive(try update(first), registration: tag, now: 120))
        let shown = try XCTUnwrap(original.card)
        XCTAssertTrue(original.choose(.accept, for: shown, now: 120))
        let acceptance = try XCTUnwrap(original.outbound(registration: tag, now: 120))
        let receipt = try host.receive(PhoneStatus(action: nil, readGapAnswer: acceptance),
                                       from: tag, for: first) { self.live }
        XCTAssertEqual(receipt?.saved, true)
        let failed = try update(XCTUnwrap(frame(121)))
        let fresh = try update(XCTUnwrap(frame(122)))
        let newer = try update(XCTUnwrap(frame(123)))
        let starts: [Data?] = [nil, try previousHistory("former")]
        for (index, start) in starts.enumerated() {
            let file = DurableFile(url: folder.appendingPathComponent("first-save-\(index).json"))
            if let start { try file.write(start) }
            var phone = ReadGapPhone(registration: tag, history: file)
            phone.failNextHistoryWriteForTesting()
            XCTAssertFalse(phone.receive(failed, registration: tag, now: 121))
            XCTAssertEqual(phone.historyIssue, .unavailable)
            XCTAssertNil(phone.card)
            XCTAssertNil(phone.outbound(registration: tag, now: 121))
            XCTAssertEqual(try file.read(), start)
            phone.interrupt()
            if start != nil {
                phone.recheckHistory()
                XCTAssertEqual(phone.historyIssue, .waiting)
                XCTAssertNil(phone.card)
            }
            XCTAssertFalse(phone.receive(failed, registration: tag, now: 122))
            XCTAssertEqual(try file.read(), start)
            XCTAssertTrue(phone.receive(fresh, registration: tag, now: 122))
            XCTAssertNil(phone.historyIssue)
            let record = try XCTUnwrap(file.read())
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: record) as? [String: Any])
            XCTAssertEqual(fields["registration"] as? String, tag)
            XCTAssertEqual(fields["measuredAt"] as? Double, 122)
            let active = try XCTUnwrap(phone.card)
            XCTAssertTrue(active.active)
            XCTAssertEqual(active.answer, acceptance.id)
            XCTAssertNil(phone.announce(active, registration: tag, now: 122) { _ in XCTFail(); return true })
            XCTAssertNil(phone.outbound(registration: tag, now: 122))
            XCTAssertTrue(phone.choose(.revoke, for: active, now: 122))
            XCTAssertEqual(phone.outbound(registration: tag, now: 122)?.revoking, acceptance.id)
            var restarted = ReadGapPhone(registration: tag, history: file)
            XCTAssertFalse(restarted.receive(fresh, registration: tag, now: 123))
            XCTAssertNil(restarted.outbound(registration: tag, now: 123))
            // A previously committed record must never be treated as an empty first read again.
            try file.remove()
            for var receiver in [phone, restarted] {
                XCTAssertFalse(receiver.receive(newer, registration: tag, now: 123))
                XCTAssertEqual(receiver.historyIssue, .unverified)
                XCTAssertNil(receiver.card)
                XCTAssertNil(receiver.outbound(registration: tag, now: 123))
                XCTAssertNil(try file.read())
            }
        }
    }

    func testFirstWriteCannotUseMissingChangedDamagedOrUnverifiedStartingHistory() throws {
        let first = try update(offer())
        let next = try update(XCTUnwrap(frame(121)))
        let a = try previousHistory("former")
        let b = try previousHistory("different")
        let changed = try previousHistory("former", sequence: 5001)
        let damaged = Data("not an ordering record".utf8)
        let pairs: [(Data?, Data?)] = [
            (nil, a), (a, nil), (a, b), (a, changed), (a, damaged), (nil, damaged),
            (damaged, nil), (damaged, a)
        ]
        for (index, pair) in pairs.enumerated() {
            let file = DurableFile(url: folder.appendingPathComponent("changed-\(index).json"))
            if let start = pair.0 { try file.write(start) }
            var phone = ReadGapPhone(registration: tag, history: file)
            if pair.0 != damaged { phone.failNextHistoryWriteForTesting() }
            XCTAssertFalse(phone.receive(first, registration: tag, now: 120))
            XCTAssertEqual(phone.historyIssue, pair.0 == damaged ? .unverified : .unavailable)
            if let replacement = pair.1 { try file.write(replacement) } else { try file.remove() }
            phone.interrupt()
            phone.recheckHistory()
            XCTAssertEqual(phone.historyIssue, .unverified)
            XCTAssertFalse(phone.receive(next, registration: tag, now: 121))
            XCTAssertNil(phone.card)
            XCTAssertNil(phone.outbound(registration: tag, now: 121))
            XCTAssertEqual(try file.read(), pair.1)
        }
    }

    func testFirstWriteRepeatedFailuresNeverConsumeABellOrTheOriginalDeadline() throws {
        let first = try offer()
        var phone = ReadGapPhone(registration: tag, history: history)
        var seen = Set<UUID>()
        let second = try XCTUnwrap(frame(121))
        for packet in [first, second] {
            phone.failNextHistoryWriteForTesting()
            XCTAssertNil(phone.receive(try update(packet), registration: tag, now: 121) { seen.insert($0).inserted })
            XCTAssertTrue(seen.isEmpty)
            XCTAssertNil(phone.card)
            XCTAssertNil(phone.outbound(registration: tag, now: 121))
            XCTAssertNil(try history.read())
        }
        let current = try update(XCTUnwrap(frame(122)))
        XCTAssertTrue(phone.receive(current, registration: tag, now: 122))
        XCTAssertTrue(seen.isEmpty)
        let visible = try XCTUnwrap(phone.card)
        XCTAssertEqual(visible.id, first.card.id)
        XCTAssertEqual(visible.expires, first.card.expires)
        XCTAssertEqual(phone.announce(visible, registration: tag, now: 122) { seen.insert($0).inserted }, .bell)
        XCTAssertNil(phone.announce(visible, registration: tag, now: 122) { seen.insert($0).inserted })
        XCTAssertNil(phone.outbound(registration: tag, now: 122))
    }
    #endif
}
