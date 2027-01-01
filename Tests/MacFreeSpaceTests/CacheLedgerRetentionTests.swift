import Foundation
import XCTest
@testable import MacFreeSpace

final class CacheLedgerRetentionTests: XCTestCase {
    private var root: URL!
    private var ledger: CacheLedger { .init(url: root.appendingPathComponent("BuildCaches.json")) }
    private let now = Date(timeIntervalSince1970: 1_894_665_600)

    override func setUpWithError() throws {
        let temp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        root = temp.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func assertRetained(_ original: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        try original.write(to: ledger.url)
        XCTAssertThrowsError(try ledger.read(), file: file, line: line)
        XCTAssertThrowsError(try ledger.update { _ in XCTFail("Unexpected writer", file: file, line: line) },
                             file: file, line: line)
        XCTAssertNil(ledger.stampProposal(at: now), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: ledger.url), original, file: file, line: line)
    }

    func testOrdinaryV1StaysReadableAndIsNotUpgraded() throws {
        let empty = try ledger.read()
        XCTAssertEqual(empty.version, 1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        try ledger.update { $0.cleaned.append(.init(folder: "Test", allocated: 42, at: now)) }
        let first = try Data(contentsOf: ledger.url)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: first) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["version", "cleaned"])
        try ledger.update { _ in }
        XCTAssertEqual(try Data(contentsOf: ledger.url), first)
        XCTAssertEqual(try ledger.read().countedOnce, 42)
    }

    func testExtendedV1IsReadOnlyUntilTheFirstSuccessfulWrite() throws {
        let original = Data(#"{"version":1,"cleaned":[],"hostSequence":8}"#.utf8)
        try original.write(to: ledger.url)
        XCTAssertEqual(try ledger.read().hostSequence, 8)
        XCTAssertEqual(try Data(contentsOf: ledger.url), original)
        XCTAssertThrowsError(try ledger.update { _ in throw CacheLedger.Unreadable() })
        XCTAssertEqual(try Data(contentsOf: ledger.url), original)
        try ledger.update { _ in }
        XCTAssertEqual(try ledger.read().version, 3)
        XCTAssertEqual(ledger.stampProposal(at: now)?.sequence, 9)
        XCTAssertEqual(try ledger.read().hostSequence, 9)
    }

    func testAProposalAloneNeedsProtection() throws {
        XCTAssertEqual(ledger.stampProposal(at: now)?.sequence, 1)
        XCTAssertEqual(try ledger.read().version, 3)
        XCTAssertEqual(ledger.stampProposal(at: now)?.sequence, 2)
        XCTAssertEqual(try ledger.read().hostSequence, 2)
    }

    func testAReceiptCannotMakeAnInvalidCounterValid() throws {
        for counter in [0, -1] {
            let record: [String: Any] = [
                "version": 3, "cleaned": [], "protectedFields": ["phoneResults", "hostSequence"],
                "phoneResults": ["key": "AQ=="], "hostSequence": counter
            ]
            try assertRetained(JSONSerialization.data(withJSONObject: record))
        }
    }

    func testAVersionNumberAloneCannotMakeAnUnsupportedLedgerValid() throws {
        for raw in [
            #"{"version":2,"cleaned":[]}"#,
            #"{"version":2,"cleaned":[],"hostSequence":1}"#,
            #"{"version":3,"cleaned":[]}"#,
            #"{"version":3,"cleaned":[],"hostSequence":1}"#,
            #"{"version":3,"cleaned":[],"protectedFields":[]}"#,
            #"{"version":2,"cleaned":[],"protectedFields":["hostSequence"],"hostSequence":7}"#,
            #"{"version":3,"cleaned":[],"protectedFields":["hostSequence"],"hostSequence":0}"#,
            #"{"version":3,"cleaned":[],"protectedFields":["phoneResults"],"phoneResults":{}}"#,
            #"{"version":3,"cleaned":[],"protectedFields":["phoneResults"],"phoneResults":{"key":""}}"#,
            #"{"version":3,"cleaned":[],"protectedFields":["phoneReturns"],"phoneReturns":{}}"#,
            #"{"version":3,"cleaned":[],"protectedFields":["hostStamps"],"hostStamps":{}}"#,
            #"{"version":3,"cleaned":[],"protectedFields":["hostSequence"]}"#,
            #"{"version":3,"cleaned":[],"protectedFields":["hostSequence","phoneResults"],"hostSequence":1}"#,
            #"{"version":4,"cleaned":[],"protectedFields":["hostSequence"],"hostSequence":1}"#
        ] { try assertRetained(Data(raw.utf8)) }
    }

    func testMissingMalformedAndUnrecognizedFieldsCannotBeDropped() throws {
        for raw in [
            "", "{", "{}", #"{"version":1}"#, #"{"cleaned":[]}"#,
            #"{"version":1,"cleaned":[],"phoneResults":{"key":"!"}}"#,
            #"{"version":1,"cleaned":[],"hostSequence":null}"#,
            #"{"version":1,"cleaned":[],"future":{"value":2}}"#,
            #"{"version":1,"cleaned":[{"folder":"U","allocated":1,"at":"2030-01-15T00:00:00Z","extra":7}]}"#,
            #"{"version":1,"cleaned":[],"hostStamps":{"x":{"restored":{"0":{"at":"2030-01-15T00:00:00Z","sequence":1,"future":1}}}}}"#,
            #"{"version":1,"cleaned":[],"phoneReturns":{"x":{"generation":1,"inFlight":[],"finished":[],"unknown":true}}}"#,
            #"{"version":1,"cleaned":[],"phoneReturns":{"x":{"generation":1,"inFlight":[],"finished":[1,1]}}}"#
        ] { try assertRetained(Data(raw.utf8)) }
    }

    func testLostLedgerAtItsExistingLockIsNotAnEmptyFirstRun() throws {
        XCTAssertNotNil(ledger.stampProposal(at: now))
        let copy = root.appendingPathComponent("preserved.json")
        try FileManager.default.moveItem(at: ledger.url, to: copy)
        XCTAssertThrowsError(try ledger.read())
        XCTAssertNil(ledger.stampProposal(at: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledger.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
    }

    private func checkFirstRetry(file: StaticString = #filePath, line: UInt = #line) throws {
        let fm = FileManager.default
        let lock = ledger.url.path + ".lock"
        let original = try XCTUnwrap(fm.attributesOfItem(atPath: lock)[.systemFileNumber] as? NSNumber)
        XCTAssertFalse(fm.fileExists(atPath: ledger.url.path), file: file, line: line)
        XCTAssertEqual(try ledger.read(), CacheRecord(), file: file, line: line)
        XCTAssertFalse(fm.fileExists(atPath: ledger.url.path), file: file, line: line)
        XCTAssertEqual(ledger.stampProposal(at: now)?.sequence, 1, file: file, line: line)
        guard fm.fileExists(atPath: ledger.url.path) else { return }
        XCTAssertEqual(try ledger.read().hostSequence, 1, file: file, line: line)
        XCTAssertEqual(try fm.attributesOfItem(atPath: lock)[.systemFileNumber] as? NSNumber, original)
        try fm.moveItem(at: ledger.url, to: root.appendingPathComponent("copy"))
        XCTAssertThrowsError(try ledger.read(), file: file, line: line)
        XCTAssertNil(ledger.stampProposal(at: now), file: file, line: line)
        XCTAssertFalse(fm.fileExists(atPath: ledger.url.path), file: file, line: line)
    }

    func testFirstDeclinedUpdateCanRetryButDoesNotCommitItsCounter() throws {
        enum Hold: Error { case wait }
        XCTAssertThrowsError(try ledger.update { record in
            XCTAssertEqual(record.nextStamp(at: now)?.sequence, 1)
            throw Hold.wait
        }) { XCTAssertTrue($0 is Hold) }
        try checkFirstRetry()
    }

    func testFailedFirstAtomicSaveCanRetryWithoutRemovingTheLock() throws {
        let fm = FileManager.default
        var entered = false
        do {
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            XCTAssertThrowsError(try ledger.update { record in
                XCTAssertEqual(record.nextStamp(at: now)?.sequence, 1)
                try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
                XCTAssertFalse(fm.isWritableFile(atPath: root.path))
                entered = true
            })
        }
        XCTAssertTrue(entered)
        try checkFirstRetry()
    }

    func testAWaitingWriterRetriesAfterTheFirstDeclineOnTheSameLock() throws {
        let store = ledger, issued = now
        let started = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        XCTAssertThrowsError(try store.update { record in
            XCTAssertEqual(record.nextStamp(at: issued)?.sequence, 1)
            DispatchQueue.global().async {
                defer { done.signal() }
                started.signal()
                XCTAssertEqual(store.stampProposal(at: issued)?.sequence, 1)
            }
            XCTAssertEqual(started.wait(timeout: .now() + 3), .success)
            XCTAssertEqual(done.wait(timeout: .now() + 0.1), .timedOut)
            throw CacheLedger.Unreadable()
        })
        XCTAssertEqual(done.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(try store.read().hostSequence, 1)
        XCTAssertEqual(store.stampProposal(at: now)?.sequence, 2)
    }

    func testAnUnrecognizedOrLegacyLockCannotProveAFirstFailure() throws {
        let lock = URL(fileURLWithPath: ledger.url.path + ".lock")
        for bytes in [Data(), Data("unknown".utf8)] {
            try bytes.write(to: lock)
            XCTAssertThrowsError(try ledger.read())
            XCTAssertNil(ledger.stampProposal(at: now))
            XCTAssertEqual(try Data(contentsOf: lock), bytes)
            XCTAssertFalse(FileManager.default.fileExists(atPath: ledger.url.path))
        }
    }

    func testFailedAtomicSaveKeepsThePreviousCounter() throws {
        XCTAssertNotNil(ledger.stampProposal(at: now))
        let original = try Data(contentsOf: ledger.url)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        XCTAssertFalse(fm.isWritableFile(atPath: root.path))
        XCTAssertNil(ledger.stampProposal(at: now))
        XCTAssertEqual(try Data(contentsOf: ledger.url), original)
        XCTAssertEqual(try ledger.read().hostSequence, 1)
    }

    func testSetsAndTwoUnorderedDecisionsSurviveReencoding() throws {
        let id = UUID().uuidString
        let decisions = [UUID().uuidString, UUID().uuidString]
        var pairs: [Any] = []
        for (index, decision) in decisions.enumerated() {
            let row: [String: Any] = [
                "decision": decision, "operation": UUID().uuidString, "offer": id, "index": index,
                "volume": "fixture", "decidedAt": 1_894_665_600.125, "state": "cancelled"
            ]
            pairs += [decision, row]
        }
        let progress: [String: Any] = ["generation": 4, "inFlight": [4, 3], "finished": [2, 1],
                                       "secondChoices": pairs]
        let file: [String: Any] = ["version": 1, "cleaned": [], "phoneReturns": [id: progress]]
        try JSONSerialization.data(withJSONObject: file).write(to: ledger.url)
        let before = try XCTUnwrap(try ledger.read().phoneReturns?[id])
        for _ in 0..<3 { try ledger.update { _ in } }
        let reopened = try ledger.read()
        XCTAssertEqual(reopened.version, 3)
        XCTAssertEqual(reopened.phoneReturns?[id], before)
        XCTAssertEqual(before.secondChoices?.count, 2)
    }
}
