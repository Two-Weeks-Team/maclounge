import Foundation
import XCTest
@testable import MacLoungeKit

final class JobStateSourceTests: XCTestCase {
    private typealias J = JobStateAdvice
    private typealias S = JobStateSource
    private let scope = J.Scope(deviceID: "M", project: "P", grant: "g")

    private func sample(_ seq: UInt64 = 1, _ now: Int64 = 11000, ended: Double = 200) -> S.Reading {
        var jobs = StorageJobs()
        let id = jobs.start(.init(project: "P", tool: "build"), free: 10, date: Date(timeIntervalSince1970: 100))
        jobs.end(id, free: 0, date: Date(timeIntervalSince1970: ended))
        return S.Reading(scope: scope, read: 2 * seq,
                         frame: .init(.init(deviceID: "M", sequence: seq, at: now), children: [], parents: []),
                         ownedStarts: [:], jobs: jobs,
                         local: .runner(id: "rA", started: 50, project: "P", last: id, running: 0, waiting: 0))
    }

    private func checked(_ x: S.Reading) -> S.Reading {
        var next = x
        next.read += 1
        return next
    }

    private func result(_ x: S.Reading, _ update: ((inout S.Reading) -> Void)? = nil) -> S.Advice {
        var source = S(scope: scope)
        var fresh = checked(x)
        update?(&fresh)
        return source.advice(x, current: { self.scope }, recheck: { fresh })
    }

    func testStaleReadAndNewQueueOrRunningBlockEvenOnReplay() {
        let x = sample()
        for changed in [x, nil, changedCounts(x, 0, 1), changedCounts(x, 1, 0), changedCounts(x, nil, 0)] {
            var source = S(scope: scope)
            XCTAssertEqual(source.advice(x, current: { scope }, recheck: { changed }), .quiet(.unknown))
            XCTAssertEqual(source.advice(x, current: { scope }, recheck: { checked(x) }), .quiet(.unknown))
        }
        XCTAssertEqual(result(changedCounts(x, 0, 1)), .quiet(.queued))
        XCTAssertEqual(result(changedCounts(x, 1, 0)), .quiet(.busy))
        XCTAssertEqual(result(x) { fresh in
            fresh.jobs?.start(.init(project: "P", tool: "build"), free: 1, date: Date(timeIntervalSince1970: 10999))
        }, .quiet(.unknown))
    }

    private func changedCounts(_ x: S.Reading, _ running: Int?, _ waiting: Int?) -> S.Reading {
        var copy = checked(x)
        copy.local = .runner(id: "rA", started: 50, project: "P", last: x.jobs?.done.first?.id,
                             running: running, waiting: waiting)
        return copy
    }

    func testThreeHoursFromActualEndNotBytesOrProcessStart() {
        XCTAssertEqual(result(sample(1, 10999)), .quiet(.recent))
        XCTAssertEqual(result(sample()), .askRunner(id: "rA", endedAt: 200))
        XCTAssertEqual(result(sample(1, 11001)), .askRunner(id: "rA", endedAt: 200))
        XCTAssertEqual(result(sample(ended: 200.1)), .quiet(.recent))
        XCTAssertEqual(result(sample(ended: 99)), .quiet(.unknown))
        XCTAssertEqual(result(sample(ended: 11001)), .quiet(.unknown))
    }

    func testIncompleteAndNegativeAreNotZeros() {
        let x = sample()
        for row in [changedCounts(x, 0, nil), changedCounts(x, nil, 0), changedCounts(x, -1, 0),
                    changedCounts(x, 0, -1)] {
            XCTAssertEqual(result(row), .quiet(.unknown))
        }
        var row = x
        row.local = .unavailable
        XCTAssertEqual(result(row), .quiet(.unknown))
        row.local = .noneLocal
        XCTAssertEqual(result(row), .quiet(.noneLocal))
        row.local = .otherProcess
        XCTAssertEqual(result(row), .quiet(.notRunner))
    }

    func testLastJobRequiresExactBindingAndFreshLedger() throws {
        var row = sample()
        let job = row.jobs!.done[0].id
        for id in [nil, UUID()] {
            row.local = .runner(id: "rA", started: 50, project: "P", last: id, running: 0, waiting: 0)
            XCTAssertEqual(result(row), .quiet(.unknown))
        }
        row.local = .runner(id: "rA", started: 50, project: "Q", last: job, running: 0, waiting: 0)
        XCTAssertEqual(result(row), .quiet(.excluded))
        row.local = .runner(id: "rA", started: 101, project: "P", last: job, running: 0, waiting: 0)
        XCTAssertEqual(result(row), .quiet(.unknown))
        row = sample()
        let wire = try JSONEncoder().encode(row.jobs!)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: wire) as? [String: Any])
        let done = try XCTUnwrap(rows["done"] as? [[String: Any]])
        var missing = done[0]
        missing["endedAt"] = nil
        for replacement in [done + done, [missing]] {
            var altered = rows
            altered["done"] = replacement
            row.jobs = try JSONDecoder().decode(StorageJobs.self, from: JSONSerialization.data(withJSONObject: altered))
            XCTAssertEqual(result(row), .quiet(.unknown))
        }
        row.jobs = nil
        XCTAssertEqual(result(row), .quiet(.unknown))
        row.jobs = StorageJobs()
        XCTAssertEqual(result(row), .quiet(.unknown))
    }

    func testConflictingAndNewerRowsCannotSupportIdle() {
        var x = sample()
        let another = x.jobs!.start(.init(project: "P", tool: "other"), free: 1,
                                     date: Date(timeIntervalSince1970: 201))
        XCTAssertEqual(result(x), .quiet(.unknown))
        x.jobs!.end(another, free: 0, date: Date(timeIntervalSince1970: 202))
        XCTAssertEqual(result(x), .quiet(.unknown))
        let y = sample()
        XCTAssertEqual(result(y) { $0 = self.checked(self.sample()) }, .quiet(.unknown)) // same end, new UUID
        XCTAssertEqual(result(y) {
            $0.local = .runner(id: "rB", started: 50, project: "P", last: y.jobs!.done[0].id, running: 0, waiting: 0)
        }, .quiet(.unknown))
        var abandoned = sample()
        abandoned.jobs?.start(.init(project: "P", tool: "x"), free: 0, pid: 44, date: Date(timeIntervalSince1970: 300))
        abandoned.jobs?.prune(alive: { _ in false })
        XCTAssertEqual(result(abandoned), .quiet(.unknown))
    }

    func testScopeMustStillBeCurrentEvenAfterReading() {
        let x = sample()
        for wrong in [nil, J.Scope(deviceID: "N", project: "P", grant: "g"),
                      J.Scope(deviceID: "M", project: "Q", grant: "g"),
                      J.Scope(deviceID: "M", project: "P", grant: "new")] {
            var source = S(scope: scope)
            var current: J.Scope? = scope
            XCTAssertEqual(source.advice(x, current: { current }, recheck: {
                current = wrong
                return checked(x)
            }), .quiet(.unknown))
            XCTAssertEqual(source.advice(x, current: { scope }, recheck: { checked(x) }), .quiet(.unknown))
            var other = S(scope: scope)
            XCTAssertEqual(other.advice(x, current: { wrong }, recheck: {
                XCTFail("No read outside scope")
                return nil
            }), .quiet(.unknown))
        }
        XCTAssertEqual(result(x) { $0.scope = .init(deviceID: "M", project: "P", grant: "new") }, .quiet(.unknown))
        XCTAssertEqual(result(x) { $0.frame.sample = .init(deviceID: "N", sequence: 1, at: 11000) }, .quiet(.unknown))
    }

    private func frame(_ seq: UInt64, _ at: Int64) -> S.Reading {
        var x = sample(seq, at)
        x.frame.children = [.init(81, start: 35, parent: 51, zombie: true, firstSeen: 35, persistent: true),
                            .init(82, start: 30, parent: 51, zombie: true),
                            .init(83, start: 40, parent: 51, zombie: false)]
        x.frame.parents = [.init(51, start: 10, parent: 1, tty: "tty-A", otherActiveSession: true)]
        x.ownedStarts = [81: 35, 82: 30, 51: 10]
        x.local = .unavailable
        return x
    }

    private func feed(_ source: inout S, _ x: S.Reading) -> S.Advice {
        source.advice(x, current: { scope }, recheck: { checked(x) })
    }

    func testTwoChildrenOneNoteOnlyAfter120Seconds() throws {
        for end: Int64 in [229, 230, 231] {
            var source = S(scope: scope)
            XCTAssertEqual(feed(&source, frame(1, 110)), .quiet(.unknown))
            let outcome = feed(&source, frame(2, end))
            if end == 229 {
                XCTAssertEqual(outcome, .quiet(.unknown))
            } else {
                guard case let .parents(notes) = outcome else { return XCTFail("No note") }
                XCTAssertEqual(notes.count, 1)
                XCTAssertEqual(notes.first?.parent.pid, 51)
                XCTAssertEqual(notes.first?.count, 2)
                XCTAssertEqual(notes.first?.firstSeen, 110)
                source = try JSONDecoder().decode(S.self, from: JSONEncoder().encode(source))
                XCTAssertEqual(feed(&source, frame(3, 360)), .quiet(.unknown))
            }
        }
    }

    func testMissingOwnershipChangedIdentityAndBrokenContinuity() {
        let changes: [(inout S.Reading) -> Void] = [
            { $0.ownedStarts?[51] = 11 }, { $0.ownedStarts?[81] = nil }, { $0.ownedStarts = nil },
            { $0.frame.parents = nil }, { $0.frame.children = nil },
            { $0.frame.parents?[0].start = 11; $0.ownedStarts?[51] = 11 },
            { $0.frame.sample = .init(deviceID: "M", sequence: 3, at: 230) }
        ]
        for change in changes {
            var source = S(scope: scope)
            _ = feed(&source, frame(1, 110))
            var x = frame(2, 230)
            change(&x)
            XCTAssertEqual(feed(&source, x), .quiet(.unknown))
        }
        var source = S(scope: scope)
        _ = feed(&source, frame(1, 110))
        let x = frame(2, 230)
        var y = checked(x)
        y.frame.children = []
        XCTAssertEqual(source.advice(x, current: { scope }, recheck: { y }), .quiet(.unknown))
        XCTAssertEqual(feed(&source, frame(3, 240)), .quiet(.unknown))
    }

    func testParentNoticeDoesNotConsumeRunnerQuestionAndRestartDoesNotRepeat() throws {
        var source = S(scope: scope)
        _ = feed(&source, frame(1, 10880))
        var both = frame(2, 11000)
        both.local = .runner(id: "rA", started: 50, project: "P", last: both.jobs!.done[0].id, running: 0, waiting: 0)
        guard case .parents = feed(&source, both) else { return XCTFail("Expected one parent notice") }
        both.frame.sample = .init(deviceID: "M", sequence: 3, at: 11001)
        both.read = 6
        XCTAssertEqual(feed(&source, both), .askRunner(id: "rA", endedAt: 200))
        source = try JSONDecoder().decode(S.self, from: JSONEncoder().encode(source))
        both.frame.sample = .init(deviceID: "M", sequence: 4, at: 11002)
        both.read = 8
        XCTAssertEqual(feed(&source, both), .quiet(.unknown))
        XCTAssertEqual(feed(&source, sample(5, 11003, ended: 203)), .askRunner(id: "rA", endedAt: 203))
    }

    func testInvalidGrantAndRepeatedPollNeverRequestAnotherRead() {
        let blank = J.Scope(deviceID: "M", project: "P", grant: "")
        var invalid = S(scope: blank)
        var x = sample()
        x.scope = blank
        XCTAssertEqual(invalid.advice(x, current: { blank }, recheck: {
            XCTFail("Missing permission")
            return nil
        }), .quiet(.unknown))

        var source = S(scope: scope)
        var old = frame(1, 110)
        _ = feed(&source, old)
        old.read = 4
        XCTAssertEqual(source.advice(old, current: { scope }, recheck: {
            XCTFail("Repeated observation")
            return nil
        }), .quiet(.unknown))
        guard case .parents = feed(&source, frame(2, 230)) else { return XCTFail("Lost valid continuity") }
    }

    func testWrongProjectInLedgerAndWrongClockDoNotProveIdle() throws {
        var x = sample()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try encoder.encode(x.jobs!)
        x.jobs = try decoder.decode(StorageJobs.self, from: data)
        XCTAssertEqual(result(x), .askRunner(id: "rA", endedAt: 200))
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""project":"P""#, with: #""project":"Q""#)
        x.jobs = try decoder.decode(StorageJobs.self, from: Data(text.utf8))
        XCTAssertEqual(result(x), .quiet(.unknown))
        var source = S(scope: scope)
        _ = feed(&source, frame(1, 110))
        XCTAssertEqual(feed(&source, frame(2, 109)), .quiet(.unknown))
        XCTAssertEqual(feed(&source, frame(3, 240)), .quiet(.unknown))
    }

    func testClockCorrectionCannotHideBehindWholeSecondRounding() throws {
        let x = sample(1, 11001, ended: 200.1)
        let data = try JSONEncoder().encode(x.jobs!)
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var done = try XCTUnwrap(rows["done"] as? [[String: Any]])
        done[0]["endedAt"] = Date(timeIntervalSince1970: 200.9).timeIntervalSinceReferenceDate
        rows["done"] = done
        let edited = try JSONDecoder().decode(StorageJobs.self, from: JSONSerialization.data(withJSONObject: rows))
        XCTAssertEqual(result(x) { $0.jobs = edited }, .quiet(.unknown))
    }
}
