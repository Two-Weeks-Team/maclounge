import Foundation
import XCTest
@testable import MacFreeSpace

final class CacheStampCommitTests: XCTestCase {
    // Only bytes survive reopening. Inject the error after the actual ledger callback and encoding.
    private final class Store: CacheRecordUpdating {
        enum Failure: Error { case write }
        var bytes: Data
        var fail = false
        var loseReply = false
        var callbacks = 0
        var attempted: Int?

        init(_ bytes: Data = Data(#"{"version":1,"cleaned":[]}"#.utf8)) { self.bytes = bytes }

        func read() throws -> CacheRecord {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(CacheRecord.self, from: bytes)
        }

        func update(_ body: (inout CacheRecord) throws -> Void) throws {
            var record = try read()
            try body(&record)
            callbacks += 1
            attempted = record.hostSequence
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let next = try encoder.encode(record)
            if fail { throw Failure.write }
            bytes = next
            if loseReply { throw Failure.write }
        }
    }

    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    func testPostCallbackFailureNeverPublishesASequence() throws {
        let store = Store()
        let first = try XCTUnwrap(store.stampProposal(at: now))
        let before = store.bytes
        store.fail = true
        let lost = store.stampProposal(at: now + 1)
        XCTAssertEqual(store.callbacks, 2)
        XCTAssertEqual(store.attempted, 2)
        XCTAssertNil(lost)
        XCTAssertEqual(store.bytes, before)
        let reopened = Store(store.bytes)
        XCTAssertEqual(try reopened.read().hostSequence, 1)
        let next = try XCTUnwrap(reopened.stampProposal(at: now + 2))
        XCTAssertGreaterThan(next.sequence, first.sequence)
        XCTAssertNotEqual(next.sequence, lost?.sequence)
        XCTAssertEqual(try Store(reopened.bytes).read().hostSequence, next.sequence)
        print("committed", first.sequence, "attempt", store.attempted as Any, "failed return", lost as Any, "next committed", next.sequence)
    }

    func testNonpositiveSequenceIsNotANewLedger() throws {
        for counter in [0, -1, Int.min] {
            let store = Store()
            try store.update { $0.hostSequence = counter }
            XCTAssertNil(store.stampProposal(at: now))
            XCTAssertEqual(try store.read().hostSequence, counter)
        }
    }

    func testLostReplyDoesNotPublishOrRecycleTheStoredNumber() throws {
        let store = Store()
        store.loseReply = true
        XCTAssertNil(store.stampProposal(at: now))
        XCTAssertEqual(try store.read().hostSequence, 1)
        XCTAssertEqual(Store(store.bytes).stampProposal(at: now + 1)?.sequence, 2)
    }

    func testLastNumberIsUsedOnlyOnce() throws {
        let store = Store()
        try store.update { $0.hostSequence = Int.max - 1 }
        XCTAssertEqual(store.stampProposal(at: now)?.sequence, Int.max)
        let reopened = Store(store.bytes)
        XCTAssertNil(reopened.stampProposal(at: now))
        XCTAssertEqual(reopened.bytes, store.bytes)
    }

    func testCounterMissingOrBehindExistingHistoryDoesNotRestartOrder() throws {
        let store = Store()
        for last in [nil, 1] as [Int?] {
            try store.update {
                $0.hostSequence = last
                $0.hostStamps = ["prior": .init(restored: [0: .init(at: now, sequence: 2)])]
            }
            let before = store.bytes
            XCTAssertNil(store.stampProposal(at: now + 1))
            XCTAssertEqual(store.bytes, before)
        }
    }

    private let id = UUID()
    // Serialized v1 receipt only. The synthetic root is never opened or authorized.
    private func legacy() throws -> Store {
        let row = ["original": "a", "trashed": "b", "fingerprint": "f"]
        let receipt: [String: Any] = ["cache": "demo", "planned": ["a"], "moved": [row],
                                      "allocated": 1, "regenerated": false, "at": 0]
        let saved: [String: Any] = [
            "id": id.uuidString, "target": "T", "approve": true, "outcome": ["moved": ["_0": receipt]],
            "scope": ["registration": "P", "root": "file:///synthetic", "revision": 7],
            "root": ["path": "/synthetic", "device": 1, "inode": 2]
        ]
        let result = try JSONSerialization.data(withJSONObject: saved)
        return Store(try JSONSerialization.data(withJSONObject: [
            "version": 1, "cleaned": [], "phoneResults": [id.uuidString: result.base64EncodedString()]
        ] as [String: Any]))
    }

    private func times(_ store: Store) throws -> CacheHostTimes {
        try XCTUnwrap(store.read().hostTimes(offer: id, target: "T", revision: 7, registration: "P"))
    }

    private typealias Progress = CacheRecord.ReturnProgress
    private let claim = Progress(generation: 1, inFlight: [0])
    private let done = Progress(generation: 1, finished: [0])

    private func commit(_ store: Store, _ old: Progress, _ next: Progress, at: Date? = nil) throws {
        let source = try XCTUnwrap(PhoneCacheOffer.returnSource(in: store.read(), id: id, target: "T",
                                                               revision: 7, registration: "P"))
        try store.commitChoice(offer: id, target: "T", source: source, replacing: old, with: next,
                               restored: at.map { [0: $0] } ?? [:])
    }

    func testFailedProposalStaysUnknownThroughMoveNewProposalAndRepeatedReads() throws {
        let store = try legacy()
        store.fail = true
        let failed = store.stampProposal(at: now)
        XCTAssertNil(failed)
        store.fail = false
        try store.update { $0.recordMoveTime(offer: id, proposed: failed, finished: now + 5) }
        let next = try XCTUnwrap(store.stampProposal(at: now + 6))
        let reopened = Store(store.bytes)
        for _ in 0..<2 {
            let result = try times(reopened)
            XCTAssertNil(result.proposed)
            XCTAssertEqual(result.moved, .init(at: now + 5, sequence: 1))
            XCTAssertEqual(next.sequence, 2)
        }
        XCTAssertEqual(reopened.bytes, store.bytes)
        XCTAssertNil(try reopened.read().hostTimes(offer: id, target: "T", revision: 7, registration: "other"))
    }

    func testNormalMoveAndReturnKeepTheirOwnTimesEvenIfClockRollsBack() throws {
        for offset in [5.0, 0.0, -5.0] {
            let store = try legacy()
            let proposed = try XCTUnwrap(store.stampProposal(at: now))
            try store.update { $0.recordMoveTime(offer: id, proposed: proposed, finished: now + offset) }
            try commit(store, .init(), claim)
            try commit(store, claim, done, at: now + 12)
            let reopened = Store(store.bytes)
            XCTAssertEqual(try times(reopened), .init(proposed: .init(at: now, sequence: 1),
                moved: .init(at: now + offset, sequence: 2), restored: [0: .init(at: now + 12, sequence: 3)]))
            XCTAssertThrowsError(try commit(reopened, .init(), claim))
            XCTAssertEqual(reopened.bytes, store.bytes)
        }
    }

    func testLostCounterBetweenOfferAndMoveCannotReuseOfferSequence() throws {
        let store = try legacy()
        let proposed = try XCTUnwrap(store.stampProposal(at: now))
        try store.update {
            $0.hostSequence = nil
            $0.recordMoveTime(offer: id, proposed: proposed, finished: now + 1)
        }
        let reopened = Store(store.bytes)
        XCTAssertEqual(try times(reopened), .init(proposed: proposed))
        XCTAssertNil(reopened.stampProposal(at: now + 2))
    }

    func testMissingClockEvidenceDoesNotConsumeASequence() throws {
        let store = Store()
        XCTAssertNil(store.stampProposal(at: Date(timeIntervalSince1970: .infinity)))
        XCTAssertNil(try store.read().hostSequence)
        XCTAssertEqual(store.stampProposal(at: now)?.sequence, 1)
    }

    func testLegacyReceiptNeverBackfillsEarlierTimes() throws {
        let store = try legacy()
        XCTAssertEqual(try times(store), .init())
        try commit(store, .init(), claim)
        try commit(store, claim, done, at: now)
        XCTAssertEqual(try times(Store(store.bytes)), .init(restored: [0: .init(at: now, sequence: 1)]))
    }

    func testNoRoomForStampsStillCommitsFinishedProgress() throws {
        let store = try legacy()
        try store.update { $0.hostSequence = Int.max - 1 }
        let last = try XCTUnwrap(store.stampProposal(at: now))
        try store.update { $0.recordMoveTime(offer: id, proposed: last, finished: now + 1) }
        try commit(store, .init(), claim)
        try commit(store, claim, done, at: now + 2)
        let reopened = Store(store.bytes)
        XCTAssertEqual(try times(reopened), .init(proposed: last))
        XCTAssertEqual(try reopened.read().phoneReturns?[id.uuidString], done)
        XCTAssertThrowsError(try commit(reopened, .init(), claim))
        XCTAssertEqual(try reopened.read().hostSequence, Int.max)
    }

    func testFailedFinishKeepsClaimSoSameRequestCannotRunAgain() throws {
        let store = try legacy()
        var effects = 0
        func begin(_ ledger: Store) throws {
            try commit(ledger, .init(), claim)
            effects += 1
        }
        try begin(store)
        store.fail = true
        XCTAssertThrowsError(try commit(store, claim, done, at: now))
        XCTAssertEqual(store.attempted, 1)
        let reopened = Store(store.bytes)
        XCTAssertEqual(try reopened.read().phoneReturns?[id.uuidString], claim)
        XCTAssertThrowsError(try begin(reopened))
        XCTAssertEqual(effects, 1)
        XCTAssertEqual(try times(reopened), .init())
        XCTAssertNil(try reopened.read().hostSequence)
    }
}
