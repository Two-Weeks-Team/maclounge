import Foundation
import XCTest
@testable import MacLoungeKit

final class DiskReadingTests: XCTestCase {
    typealias Gap = ReadGapConsent
    private let a = "11111111-1111-4111-8111-111111111111"
    private let b = "22222222-2222-4222-8222-222222222222"
    private var history = ReadGapSamples()
    private let phone = Gap.Phone(mac: "M", registration: "P", generation: "G")
    private func failed(_ id: String?) -> DiskReading {
        DiskReading.read(volume: { id }, capacity: { throw CocoaError(.fileReadUnknown) })
    }

    private func context(_ i: UInt64, _ reading: DiskReading, volume: String? = nil,
                         allowed: Bool = true, at: Double? = nil, pending: Gap.Proposal? = nil,
                         generation: String = "G", device: String = "M") -> Gap.Context {
        let current = Gap.Context(mac: device, volume: volume ?? a, agent: "agent", agentMac: device,
                                  canRead: allowed, canPropose: true,
                                  phone: Gap.Phone(mac: device, registration: "P", generation: generation),
                                  alreadyListed: false, requiredFailures: 3, now: Double(i), samples: [])
        return history.record(reading, sequence: i, measuredAt: at ?? Double(i),
                              current: current, pending: pending)
    }

    func testMissingIdentityOrCapacityNeverInventsEvidence() {
        for id in [nil, "", "home", "not-a-uuid"] as [String?] {
            let reading = failed(id)
            XCTAssertNil(reading.volumeID)
            XCTAssertTrue(context(1, reading).samples.isEmpty)
        }
        let unknown = DiskReading.read(volume: { a }, capacity: { [:] })
        XCTAssertEqual(unknown.result, .unknown)
        XCTAssertNil(DiskReading.notCollected.result)
        XCTAssertEqual(failed(a).result, .failed)
        XCTAssertEqual(DiskReading.read(volume: { a }, capacity: { [.systemFreeSize: 0] }).result, .bytes(0))
    }
    func testIdentityErrorIsNotCapacityErrorAndCancellationIsNotFailure() {
        let bytes = DiskReading.read(volume: { throw CocoaError(.fileReadUnknown) },
                                     capacity: { [.systemFreeSize: 42] })
        XCTAssertNil(bytes.volumeID)
        XCTAssertEqual(bytes.free, 42)
        XCTAssertNil(bytes.total)
        XCTAssertNil(DiskReading.read(volume: { a }, capacity: { throw CancellationError() }).result)
        XCTAssertNil(DiskReading.read(volume: { a }, capacity: { throw CocoaError(.userCancelled) }).result)
        XCTAssertEqual(DiskReading.read(volume: { a }, capacity: { [.systemFreeSize: -1] }).result, .unknown)
        XCTAssertNil(failed("00000000-0000-0000-0000-000000000000").volumeID)
    }

    func testRecoveryUnknownSkippedAndUnboundBreakTheRun() {
        for interruption in [DiskReading.notCollected, failed(nil), failed(b),
                             DiskReading.read(volume: { a }, capacity: { [:] }),
                             DiskReading.read(volume: { a }, capacity: { [.systemFreeSize: 0] }),
                             DiskReading.read(volume: { a }, capacity: { [.systemFreeSize: 42] })] {
            history = ReadGapSamples()
            XCTAssertEqual(context(1, failed(a)).samples.count, 1)
            XCTAssertEqual(context(2, failed(a)).samples.count, 2)
            XCTAssertTrue(context(3, interruption).samples.isEmpty)
            XCTAssertEqual(context(4, failed(a)).samples.map(\.sequence), [4])
        }
    }

    func testChangingMacRegistrationOrVolumeStartsFresh() {
        XCTAssertEqual(context(1, failed(a)).samples.count, 1)
        XCTAssertEqual(context(2, failed(b), volume: b).samples.map(\.sequence), [2])
        XCTAssertEqual(context(3, failed(a)).samples.map(\.sequence), [3])
        XCTAssertEqual(context(4, failed(a), device: "other").samples.map(\.sequence), [4])
        XCTAssertEqual(context(5, failed(a)).samples.map(\.sequence), [5])
        XCTAssertEqual(context(6, failed(a), generation: "next").samples.map(\.sequence), [6])
    }

    func testUnobservedSlotsReverseDuplicateAndInvalidTime() {
        _ = context(1, failed(a))
        XCTAssertEqual(context(3, failed(a)).samples.map(\.sequence), [3])
        XCTAssertTrue(context(3, failed(a)).samples.isEmpty)
        XCTAssertTrue(context(2, failed(a)).samples.isEmpty)
        XCTAssertEqual(context(4, failed(a)).samples.map(\.sequence), [4])
        XCTAssertTrue(context(5, failed(a), at: 4).samples.isEmpty)
        XCTAssertTrue(context(6, failed(a), at: 7).samples.isEmpty)
        XCTAssertTrue(context(7, failed(a), at: .nan).samples.isEmpty)
        XCTAssertEqual(context(8, failed(a)).samples.map(\.sequence), [8])
    }

    func testResumeCannotReplayTheFailuresThatPrecededRevocation() {
        _ = context(1, failed(a))
        _ = context(2, failed(a))
        XCTAssertTrue(context(3, .notCollected, allowed: false).samples.isEmpty)
        XCTAssertTrue(context(1, failed(a)).samples.isEmpty)
        XCTAssertTrue(context(2, failed(a)).samples.isEmpty)
        XCTAssertTrue(context(3, failed(a)).samples.isEmpty)
        XCTAssertEqual(context(4, failed(a)).samples.map(\.sequence), [4])
        XCTAssertEqual(context(5, failed(a)).samples.map(\.sequence), [4, 5])
        XCTAssertEqual(context(6, failed(a)).samples.map(\.sequence), [4, 5, 6])
    }

    func testConsentLostBetweenSamplesDoesNotNeedAnExtraRead() {
        _ = context(1, failed(a))
        _ = context(2, failed(a))
        history.invalidate()
        XCTAssertEqual(context(3, failed(a)).samples.map(\.sequence), [3])
        XCTAssertTrue(context(4, failed(a), allowed: false).samples.isEmpty)
        XCTAssertEqual(context(5, failed(a)).samples.map(\.sequence), [5])
    }

    func testOneBellOnlyWithEvidenceAndNoActivationOrLateAcceptance() throws {
        let folder = ReadGapTestFiles.directory
        let file = DurableFile(url: folder.appendingPathComponent(UUID().uuidString))
        let gate = Gap(file: file)
        for i: UInt64 in 1...5 {
            let c = context(i, i == 3 ? .notCollected : failed(a))
            XCTAssertNil(try gate.update(.discover(expires: 20)) { c })
        }
        let first = try XCTUnwrap(gate.update(.discover(expires: 20)) { context(6, failed(a)) })
        XCTAssertEqual(first.proposal.finding.samples.map(\.sequence), [4, 5, 6])
        XCTAssertEqual(first.bell, .bell)
        XCTAssertEqual(first.phase, .pending)
        XCTAssertFalse(first.active)
        let another = context(7, failed(a), pending: first.proposal)
        let next = try XCTUnwrap(gate.update(.discover(expires: 20)) { another })
        XCTAssertEqual(next.proposal, first.proposal)
        XCTAssertEqual(next.phase, .pending)
        XCTAssertNil(next.bell)
        XCTAssertFalse(next.active)
        let revoked = context(8, .notCollected, allowed: false, pending: first.proposal)
        XCTAssertEqual(try gate.update(.check) { revoked }?.phase, .blocked)
        let resumed = context(9, failed(a))
        let old = Gap.Event.answer(first.proposal, .accept, id: UUID(), explicit: true, sender: phone)
        let view = try XCTUnwrap(gate.update(old) { resumed })
        XCTAssertFalse(view.active)
        XCTAssertNil(view.answer)
        XCTAssertNil(view.bell)
    }

    func testOneCapacityReadPerTickFeedsBothPolicies() throws {
        var pressure = StoragePressure(), watch = StorageWatch()
        var reads = 0, identities = 0, quiet = 0, questions = 0
        for (index, gb) in [30, 30, 10, 10].enumerated() {
            let disk = DiskReading.read(volume: { identities += 1; return a }, capacity: {
                reads += 1
                return [.systemSize: 100_000_000_000, .systemFreeSize: gb * 1_000_000_000]
            })
            let t = Double(index)
            let sample = StorageSample(volume: try XCTUnwrap(disk.volumeID).uuidString, total: disk.total, free: disk.free,
                                       now: t, date: Date(timeIntervalSince1970: t))
            let change = pressure.observeDisk(sample, watch: &watch)
            if change.investigate { quiet += 1; XCTAssertEqual(index, 0) }
            if case let .raised(alert) = change.pressure {
                questions += 1
                XCTAssertEqual(index, 2)
                XCTAssertEqual(alert.stage, .caution)
            }
            XCTAssertTrue(context(UInt64(index), disk).samples.isEmpty)
        }
        XCTAssertEqual(quiet, 1)
        XCTAssertEqual(questions, 1)
        XCTAssertEqual(identities, 4)
        XCTAssertEqual(reads, 4)
    }
    private func gate() -> Gap {
        let file = DurableFile(url: ReadGapTestFiles.directory.appendingPathComponent(UUID().uuidString))
        return Gap(file: file, comparingIntervals: true)
    }

    private func tick(_ sequence: UInt64, _ time: Double, _ reading: DiskReading? = nil,
                      pending: Gap.Proposal? = nil, read: Bool = true) -> Gap.Context {
        let c = Gap.Context(mac: "M", volume: a, agent: "A", agentMac: "M", canRead: read,
                            canPropose: true, phone: phone, alreadyListed: false, requiredFailures: 3,
                            now: time, samples: [])
        return history.record(reading ?? failed(a), sequence: sequence, measuredAt: time,
                              current: c, pending: pending)
    }

    func testComparisonCountSpanAndExpiryAreIndependent() throws {
        for span: Double in [119, 120, 121] {
            let ledger = gate()
            history = ReadGapSamples(comparingIntervals: true)
            let one = tick(1, 0)
            let two = tick(2, 60)
            let three = tick(3, span)
            for c in [one, two, three] {
                let view = try ledger.update(.discover(expires: 5000)) { c }
                if c.now < 120 { XCTAssertNil(view); continue }
                let v = try XCTUnwrap(view)
                XCTAssertEqual(v.bell, .bell)
                XCTAssertEqual(v.proposal.expires, span + 900)
                XCTAssertFalse(v.active)
                for dt: Double in [899, 900, 901] {
                    let now = tick(UInt64(dt - 895), span + dt, pending: v.proposal)
                    let reply = try XCTUnwrap(ledger.update(.discover(expires: 5000)) { now })
                    XCTAssertEqual(reply.phase, dt < 900 ? .pending : .blocked)
                    XCTAssertFalse(reply.active)
                    XCTAssertNil(reply.bell)
                }
            }
        }
    }

    func testComparisonPreservesFirstFastFailureAndDoesNotRepeatAcrossRestart() throws {
        let file = DurableFile(url: ReadGapTestFiles.directory.appendingPathComponent(UUID().uuidString))
        func reopen() -> Gap { Gap(file: file, comparingIntervals: true) }
        history = ReadGapSamples(comparingIntervals: true)
        for i: UInt64 in 1...4 {
            let c = tick(i, Double(i - 1) * 30)
            XCTAssertNil(try reopen().update(.discover(expires: 2000)) { c })
        }
        history = try JSONDecoder().decode(ReadGapSamples.self, from: JSONEncoder().encode(history))
        let c = tick(5, 120)
        let v = try XCTUnwrap(reopen().update(.discover(expires: 2000)) { c })
        XCTAssertEqual(v.proposal.finding.samples.map(\.sequence), [1, 2, 3, 4, 5])
        XCTAssertEqual(v.card.failures, 5)
        XCTAssertFalse(v.active)
        for sample in [tick(5, 120, pending: v.proposal), tick(6, 130, pending: v.proposal)] {
            let next = try XCTUnwrap(reopen().update(.discover(expires: 3000)) { sample })
            XCTAssertEqual(next.phase, .pending)
            XCTAssertNil(next.bell)
        }
        let accept = Gap.Event.answer(v.proposal, .accept, id: UUID(), explicit: true, sender: phone)
        let now = tick(7, 140, pending: v.proposal)
        XCTAssertEqual(try reopen().update(accept) { now }?.active, true)
        let revoke = Gap.Event.answer(v.proposal, .revoke, id: UUID(), explicit: true, sender: phone)
        XCTAssertEqual(try reopen().update(revoke) { now }?.active, false)
        XCTAssertNil(try reopen().update(.discover(expires: 3000)) { now }?.bell)
    }

    func testComparisonInvalidatesOnEveryBreakAndCannotReviveByReply() throws {
        for i in 0...7 {
            let ledger = gate()
            history = ReadGapSamples(comparingIntervals: true)
            _ = tick(1, 0)
            _ = tick(2, 60)
            let c = tick(3, 120)
            let p = try XCTUnwrap(ledger.update(.discover(expires: 500)) { c }?.proposal)
            let inputs: [DiskReading] = [.notCollected, failed(b), failed(nil),
                .read(volume: { a }, capacity: { [:] }),
                .read(volume: { a }, capacity: { [.systemFreeSize: 0] }), failed(a), failed(a), failed(a)]
            let after = tick(i == 5 ? 5 : 4, i == 6 ? 119 : 121, inputs[i], pending: p, read: i != 7)
            let late = Gap.Event.answer(p, .accept, id: UUID(), explicit: true, sender: phone)
            XCTAssertEqual(try ledger.update(late) { after }?.phase, .blocked)
            XCTAssertEqual(try ledger.update(late) { c }?.active, false)
            XCTAssertNil(try ledger.update(.discover(expires: 500)) { c }?.bell)
        }
    }

    func testComparisonRequiresThreeAndHoldsStaleOrShortEvidence() throws {
        history = ReadGapSamples(comparingIntervals: true)
        _ = tick(1, 0)
        var c = tick(2, 120)
        c.requiredFailures = 2
        let ledger = gate()
        XCTAssertNil(try ledger.update(.discover(expires: 1000)) { c })
        c = tick(3, 121)
        c.now += 900
        XCTAssertNil(try ledger.update(.discover(expires: 2000)) { c })
    }
    func testComparisonCannotFallBackToCountOnlyOrRingAfterRejection() throws {
        history = ReadGapSamples(comparingIntervals: true)
        let f = DurableFile(url: ReadGapTestFiles.directory.appendingPathComponent(UUID().uuidString))
        _ = tick(1, 0)
        _ = tick(2, 1)
        let fast = tick(3, 2)
        XCTAssertNil(try Gap(file: f).update(.discover(expires: 300)) { fast })
        let ledger = Gap(file: f, comparingIntervals: true)
        let c = tick(4, 120)
        let view = try XCTUnwrap(ledger.update(.discover(expires: 300)) { c })
        XCTAssertEqual(view.bell, .bell)
        let p = view.proposal
        XCTAssertEqual(p.expires, 300)
        let event = Gap.Event.answer(p, .reject, id: UUID(), explicit: true, sender: phone)
        XCTAssertEqual(try ledger.update(event) { c }?.phase, .rejected)
        let replay = try ledger.update(.discover(expires: 500)) { c }
        XCTAssertEqual(replay?.phase, .rejected)
        XCTAssertNil(replay?.bell)
        XCTAssertEqual(replay?.active, false)
    }
}
