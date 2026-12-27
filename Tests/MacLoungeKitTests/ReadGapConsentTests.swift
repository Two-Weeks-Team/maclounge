import Foundation
import XCTest
@testable import MacLoungeKit

// Foundation's default temporary directory can differ from the runner's TMPDIR on macOS.
enum ReadGapTestFiles {
    static let directory: URL = {
        if let path = ProcessInfo.processInfo.environment["TMPDIR"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }()
}

final class ReadGapConsentTests: XCTestCase {
    typealias Gap = ReadGapConsent
    let file = DurableFile(url: ReadGapTestFiles.directory.appendingPathComponent(UUID().uuidString))
    var store: Gap { Gap(file: file) }
    let phone = Gap.Phone(mac: "A", registration: "P", generation: "g")
    var context: Gap.Context {
        Gap.Context(mac: "A", volume: "vA", agent: "curious-A", agentMac: "A",
                    canRead: true, canPropose: true, phone: phone, alreadyListed: false,
                    requiredFailures: 3, now: 3, samples: (10...13).map {
            Gap.Sample(mac: "A", volume: "vA", sequence: $0, measuredAt: Double($0 - 10),
                       result: $0 == 10 ? .bytes(80_000_000_000) : .failed)
        })
    }

    func testOnlyCompleteEvidenceRingsOnceAndDoesNotAdd() throws {
        var c = context
        c.samples.removeLast()
        XCTAssertNil(try store.update(.discover(expires: 15)) { c })
        XCTAssertNil(try file.read())
        let first = try XCTUnwrap(store.update(.discover(expires: 15)) { self.context })
        XCTAssertEqual(first.bell, .bell)
        XCTAssertEqual(first.proposal.finding.samples.map(\.sequence), [11, 12, 13])
        XCTAssertEqual(first.phase, .pending)
        XCTAssertFalse(first.active)
        let repeatView = try XCTUnwrap(store.update(.discover(expires: 99)) { self.context })
        XCTAssertNil(repeatView.bell)
        XCTAssertEqual(repeatView.proposal, first.proposal)
        XCTAssertFalse(repeatView.active)
    }

    private func pending() throws -> Gap.Proposal {
        try XCTUnwrap(store.update(.discover(expires: 15)) { self.context }).proposal
    }

    private func reply(_ proposal: Gap.Proposal, _ choice: Gap.Choice = .accept,
                       id: UUID = UUID()) -> Gap.Event {
        .answer(proposal, choice, id: id, explicit: true, sender: phone)
    }

    func testUnpairCancelsPendingEvenIfAnOldSnapshotReappears() throws {
        let p = try pending()
        var c = context
        c.phone = nil
        XCTAssertNil(try store.update(.check) { c })
        XCTAssertEqual(try store.update(reply(p)) { self.context }?.phase, .blocked)
    }

    func testChangesOfScopeCannotReadOrDecideAnotherMacsQuestion() throws {
        let p = try pending()
        var other = context
        other.mac = "B"
        other.phone = Gap.Phone(mac: "B", registration: "P", generation: "g")
        XCTAssertNil(try store.update(reply(p)) { other })
        XCTAssertEqual(try store.update(.check) { self.context }?.phase, .pending)
        other = context
        other.phone = Gap.Phone(mac: "A", registration: "P", generation: "next")
        XCTAssertNil(try store.update(reply(p)) { other })
    }

    func testNoDiscoveryWithoutAuthorizedEvidence() throws {
        let edits: [(inout Gap.Context) -> Void] = [
            { $0.canRead = false }, { $0.canPropose = false }, { $0.agentMac = "B" },
            { $0.agent = "" }, { $0.alreadyListed = true }, { $0.requiredFailures = 0 },
            { $0.requiredFailures = .max }, { $0.volume = "B" }, { $0.phone = nil },
            { $0.samples.swapAt(1, 2) }, { $0.samples.append($0.samples[3]) },
            { $0.samples[2] = Gap.Sample(mac: "A", volume: "vA", sequence: 12, measuredAt: 2, result: .unknown) },
            { $0.samples[2] = Gap.Sample(mac: "A", volume: "vA", sequence: 12, measuredAt: 1, result: .failed) },
            { $0.now = 2 }, { $0.now = .nan }
        ]
        for edit in edits {
            var c = context
            edit(&c)
            XCTAssertNil(try store.update(.discover(expires: 15)) { c })
        }
        XCTAssertNil(try file.read())
    }

    func testPendingProofAndProposerRecheckedButNewerSamplesAreAllowed() throws {
        let p = try pending()
        var c = context
        c.samples.append(.init(mac: "A", volume: "vA", sequence: 14, measuredAt: 4, result: .bytes(0)))
        c.now = 4
        XCTAssertEqual(try store.update(.check) { c }?.phase, .pending)
        c.agent = "other"
        XCTAssertEqual(try store.update(reply(p)) { c }?.phase, .blocked)
        XCTAssertEqual(try store.update(reply(p)) { self.context }?.phase, .blocked)
    }

    func testInvalidatedSampleBlocksDecision() throws {
        let p = try pending()
        var c = context
        c.samples.remove(at: 2)
        XCTAssertEqual(try store.update(reply(p)) { c }?.phase, .blocked)
        XCTAssertNil(try store.update(.check) { self.context }?.answer)
    }

    func testExpirationAtExactDeadlineDoesNotSlideOrReopen() throws {
        let p = try pending()
        var c = context
        c.now = p.expires.nextDown
        XCTAssertEqual(try store.update(.discover(expires: 100)) { c }?.proposal.expires, 15)
        c.now = p.expires
        XCTAssertEqual(try store.update(reply(p)) { c }?.phase, .blocked)
        XCTAssertEqual(try store.update(.check) { self.context }?.phase, .blocked)
    }

    func testRejectAndWithdrawAreTerminal() throws {
        let p = try pending()
        let id = UUID()
        XCTAssertEqual(try store.update(reply(p, .reject, id: id)) { self.context }?.phase, .rejected)
        XCTAssertEqual(try store.update(reply(p)) { self.context }?.answer, id)
        XCTAssertNil(try store.update(.discover(expires: 30)) { self.context }?.bell)
        let second = Gap(file: DurableFile(url: file.url.appendingPathExtension("other")))
        let q = try XCTUnwrap(second.update(.discover(expires: 15)) { self.context }).proposal
        XCTAssertEqual(try second.update(.withdraw(p.id)) { self.context }?.phase, .pending)
        XCTAssertEqual(try second.update(.withdraw(q.id)) { self.context }?.phase, .withdrawn)
        XCTAssertEqual(try second.update(reply(q)) { self.context }?.phase, .withdrawn)
    }

    func testLostAckRetryAndRevocationAcrossFreshHandles() throws {
        let p = try pending()
        let id = UUID(), reversal = UUID()
        _ = try store.update(reply(p, id: id)) { self.context }
        let replay = try XCTUnwrap(store.update(reply(p)) { self.context })
        XCTAssertEqual(replay.answer, id)
        XCTAssertTrue(replay.active)
        XCTAssertNil(replay.bell)
        XCTAssertNil(replay.detection)
        var later = context
        later.now = 20
        later.canRead = false
        XCTAssertFalse(try XCTUnwrap(store.update(.check) { later }).active)
        let revoked = try XCTUnwrap(store.update(reply(p, .revoke, id: reversal)) { later })
        XCTAssertEqual(revoked.revocation, reversal)
        XCTAssertFalse(revoked.active)
        XCTAssertEqual(try store.update(reply(p, id: id)) { self.context }?.phase, .revoked)
    }

    func testParallelRepliesCommitOneDecision() throws {
        let p = try pending()
        let ids = [UUID(), UUID()]
        let results = NSLock()
        var receipts = [UUID]()
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            let state = try? store.update(reply(p, id: ids[i])) { self.context }
            results.lock()
            defer { results.unlock() }
            if let id = state?.answer { receipts.append(id) }
        }
        XCTAssertEqual(receipts.count, 2)
        let saved = try XCTUnwrap(store.update(.check) { self.context }?.answer)
        XCTAssertTrue(ids.contains(saved))
        XCTAssertEqual(Set(receipts), [saved])
    }

    func testInjectedPolicyAndAcceptedVolumeLimitLaterDetections() throws {
        var c = context
        c.requiredFailures = 2
        c.samples.removeLast()
        let p = try XCTUnwrap(store.update(.discover(expires: 40)) { c }).proposal
        XCTAssertEqual(p.finding.samples.map(\.sequence), [11, 12])
        XCTAssertEqual(try store.update(reply(p)) { c }?.phase, .accepted)
        c.now = 100
        for volume in ["vA", "vB"] {
            c.volume = volume
            c.samples = (20...21).map {
                Gap.Sample(mac: "A", volume: volume, sequence: $0, measuredAt: Double($0), result: .failed)
            }
            let view = try XCTUnwrap(store.update(.check) { c })
            XCTAssertEqual(view.detection != nil, volume == "vA")
            c.requiredFailures = 1
            XCTAssertNil(try store.update(.check) { c }?.detection)
            c.requiredFailures = 2
        }
    }

    func testCorruptRecordIsNotReplacedAndWriteFailureThrows() throws {
        let bad = Data("incomplete".utf8)
        try file.write(bad)
        XCTAssertThrowsError(try store.update(.discover(expires: 15)) { self.context })
        XCTAssertEqual(try file.read(), bad)
        let readOnly = Gap(file: DurableFile(url: file.url.appendingPathComponent("child")))
        XCTAssertThrowsError(try readOnly.update(.discover(expires: 15)) { self.context })
    }

    func testNoOtherSignalOrAdditionalScope() throws {
        for (name, extras) in [("other", []), ("free_read_gap", ["newPermission"])] {
            let claim = Gap.Claim(signal: name, references: [11, 12, 13], extras: extras)
            XCTAssertNil(try store.update(.discover(expires: 15, claim: claim)) { self.context })
        }
        let stale = Gap.Claim(signal: "free_read_gap", references: [10, 11, 12], extras: [])
        XCTAssertNil(try store.update(.discover(expires: 15, claim: stale)) { self.context })
        XCTAssertNil(try file.read())
    }

    func testWrongSenderEditedContentAndImplicitAnswersLeaveOfferOpen() throws {
        let p = try pending()
        let edited = Gap.Proposal(id: p.id, revision: p.revision, phone: phone, finding: p.finding,
                                  created: p.created, expires: 99)
        let q = Gap.Phone(mac: "A", registration: "Q", generation: "g")
        let invalid: [Gap.Event] = [
            reply(edited), .answer(p, .accept, id: UUID(), explicit: true, sender: nil),
            .answer(p, .accept, id: UUID(), explicit: false, sender: phone),
            .answer(p, .accept, id: UUID(), explicit: true, sender: q)
        ]
        let prior = try file.read()
        for event in invalid {
            XCTAssertEqual(try store.update(event) { self.context }?.phase, .pending)
            XCTAssertEqual(try file.read(), prior)
        }
        XCTAssertEqual(try store.update(reply(p)) { self.context }?.phase, .accepted)
    }

    func testIncompleteAcceptedRecordCannotEnableDetection() throws {
        let p = try pending()
        _ = try store.update(reply(p)) { self.context }
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(file.read())) as? [String: Any])
        saved.removeValue(forKey: "answer")
        let partial = try JSONSerialization.data(withJSONObject: saved)
        try file.write(partial)
        XCTAssertThrowsError(try store.update(.check) { self.context })
        XCTAssertEqual(try file.read(), partial)
    }

    func testTwoMacsSameSequenceHaveIndependentFindingsAndDecisions() throws {
        let p = try pending()
        var b = context
        b.mac = "B"
        b.agent = "curious-B"
        b.agentMac = "B"
        b.phone = Gap.Phone(mac: "B", registration: "P", generation: "g")
        b.samples = b.samples.map {
            .init(mac: "B", volume: $0.volume, sequence: $0.sequence, measuredAt: $0.measuredAt, result: $0.result)
        }
        let second = Gap(file: DurableFile(url: file.url.appendingPathExtension("B")))
        let v = try XCTUnwrap(second.update(.discover(expires: 15)) { b })
        XCTAssertEqual(v.bell, .bell)
        XCTAssertEqual(v.proposal.finding.agent, "curious-B")
        XCTAssertNotEqual(p.id, v.proposal.id)
        XCTAssertEqual(try second.update(reply(p)) { b }?.phase, .pending)
        XCTAssertEqual(try store.update(reply(p)) { self.context }?.phase, .accepted)
        XCTAssertEqual(try second.update(.check) { b }?.phase, .pending)
    }
}
