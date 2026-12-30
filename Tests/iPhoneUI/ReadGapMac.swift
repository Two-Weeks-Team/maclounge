import Foundation
import MacLoungeKit
import XCTest

/// The mock owns a private ledger inside the UI-test runner. No production registration or capacity API is used.
/// One writer at a time. The test changes the inputs only after withDashboardUpdates has drained its timer.
final class ReadGapMac {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let disk = UUID()
    private let tag: String
    private var clock: ReadGapHost.Time
    private let remaining: TimeInterval
    private(set) var latest: ReadGapHost.Frame?
    var failed = true
    var receipt: SharingReceipt?
    private let revision = UUID()
    var selection: ProjectQuestion?
    var team: LoungeCard?
    var cache: CacheOffer?
    var darkAppearance = false
    var storage: MacStorage? = .init(notice: nil, reply: nil)
    private lazy var host = ReadGapHost(folder: folder, clock: { [unowned self] in self.clock })
    private lazy var live = ReadGapHost.Live(
        registration: tag, diskShared: true, sharing: .receive,
        grant: .init(phone: .init(mac: "demo", registration: tag, generation: UUID().uuidString),
                     epoch: UUID().uuidString, volume: disk, agent: "fixture", agentMac: "demo",
                     canRead: true, canPropose: true, alreadyListed: false, validFrom: clock.now - 1,
                     validUntil: clock.now + 3600))

    init(key: Data, remaining: TimeInterval = 900) {
        tag = VisitRegistration.tag(for: key)
        self.remaining = remaining
        clock = .init(now: 0, uptime: 1)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func sample(after seconds: TimeInterval, failed: Bool) throws -> ReadGapHost.Frame? {
        clock = .init(now: clock.now + seconds, uptime: clock.uptime + seconds)
        let reading = DiskReading.read(volume: { self.disk.uuidString }, capacity: {
            if failed { throw CocoaError(.fileReadUnknown) }
            return [.systemFreeSize: NSNumber(value: 0)]
        })
        latest = try host.observe(reading, at: clock, connected: true) { self.live }
        return latest
    }

    private func offer(at time: TimeInterval) throws -> ReadGapHost.Frame {
        clock = .init(now: time - 120, uptime: 1)
        for index in 0..<24 {
            XCTAssertNil(try sample(after: index == 0 ? 0 : 5, failed: true))
        }
        let frame = try XCTUnwrap(sample(after: 5, failed: true))
        XCTAssertEqual(frame.card.phase, .pending)
        XCTAssertEqual(frame.card.failures, 25)
        XCTAssertFalse(frame.card.active)
        return frame
    }

    /// Advance the fixture's samples, not the phone clock. Repeating the first frame past five seconds is stale.
    func update() throws -> MacPoll {
        let now = Date().timeIntervalSince1970
        if latest == nil { _ = try offer(at: now - (900 - remaining)) }
        while clock.now + 5 < now { _ = try sample(after: 5, failed: failed) }
        if clock.now < now { _ = try sample(after: now - clock.now, failed: failed) }
        // The refresh can run on the timer queue. Propagate errors back to the test thread.
        guard let frame = latest, try host.maySend(frame, current: { self.live }) else {
            throw CocoaError(.fileReadUnknown)
        }
        return poll(frame, receipt: receipt ?? frame.receipt, storage: storage, team: team)
    }

    func save(_ status: PhoneStatus) throws {
        let frame = try XCTUnwrap(latest)
        let receipt = try XCTUnwrap(host.receive(status, from: tag, for: frame) { self.live })
        XCTAssertTrue(receipt.saved)
        XCTAssertEqual(receipt.id, status.readGapAnswer?.id)
        self.receipt = nil
    }

    /// A separate synthetic receiver for a saved acceptance the app did not itself submit.
    func saveFromAnotherReceiver() throws {
        let first = try XCTUnwrap(latest)
        let history = DurableFile(url: folder.appendingPathComponent("fixture-history.json"))
        var phone = ReadGapPhone(registration: tag, history: history)
        phone.receive(poll(first), registration: tag, now: clock.now) { _ in true }
        let shown = try XCTUnwrap(phone.card)
        XCTAssertTrue(phone.choose(.accept, for: shown, now: clock.now))
        let answer = try XCTUnwrap(phone.outbound(registration: tag, now: clock.now))
        try save(PhoneStatus(action: nil, readGapAnswer: answer))
    }

    /// A restored acceptance, a successful zero-byte reading, then a separate episode.
    func restoreRecurrence() throws {
        _ = try offer(at: Date().timeIntervalSince1970 - 135)
        try saveFromAnotherReceiver()
        _ = try sample(after: 5, failed: true)
        XCTAssertNil(latest?.card.detectedFailures)
        _ = try sample(after: 5, failed: false)
        for _ in 0..<25 { _ = try sample(after: 5, failed: true) }
        XCTAssertEqual(latest?.card.detectedFailures, 25)
    }

    func pause() {
        live.grant?.canRead = false
    }

    func poll(_ frame: ReadGapHost.Frame?, receipt: SharingReceipt? = nil, sharing: PhoneSharing = .receive,
              shared: Bool = true, storage: MacStorage? = .init(notice: nil, reply: nil),
              team: LoungeCard? = nil) -> MacPoll {
        let request = MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                receipt: nil, storage: storage, loungeCard: team, darkAppearance: darkAppearance,
                phoneSharing: sharing, sharingRevision: selection == nil ? nil : revision,
                projectQuestion: selection, cacheOffer: cache,
                cacheShared: shared && selection?.reading.isEmpty != true,
                readGap: frame?.card, readGapReceipt: receipt)
        // Preserve the legacy and fault-injection polls, including failed receipts.
        guard shared, receipt == frame?.receipt else { return request }
        return request.withReadGap(frame).fittingRoom()
    }
}
