import Foundation
import XCTest
@testable import MacLoungeKit

final class JobStateAdviceTests: XCTestCase {
    private typealias J = JobStateAdvice
    private var first: J.Frame {
        J.Frame(.init(deviceID: "M", sequence: 5, at: 110),
                children: [.init(81, start: 35, parent: 51, zombie: true)],
                parents: [.init(51, start: 10, parent: 1, tty: "tty-A", otherActiveSession: true)])
    }
    private var last: J.Frame {
        var f = first
        f.sample = .init(deviceID: "M", sequence: 6, at: 200)
        f.children?[0].firstSeen = 100
        f.children?[0].persistent = true
        return f
    }

    func testOneNotePerParentUsesObservedAgeAndDeduplicates() {
        var a = first, b = last
        let peer = J.Child(82, start: 30, parent: 51, zombie: true, firstSeen: 110, persistent: true)
        let sleeper = J.Child(83, start: 40, parent: 51, zombie: false)
        a.children?.append(contentsOf: [peer, sleeper])
        b.children?.insert(peer, at: 0)
        b.children?.append(contentsOf: [peer, sleeper])
        guard case .informParentOnly(let notes) = J.zombies(a, b, on: "M") else { return XCTFail() }
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.count, 2)
        XCTAssertEqual(notes.first?.oldestObservedPID, 81)
        XCTAssertEqual(notes.first?.firstSeen, 100)
        XCTAssertEqual(notes.first?.parent, a.parents?.first)
        XCTAssertEqual(notes.first?.sample, b.sample)
    }

    func testParentsAreNotCombinedAndInputOrderDoesNotMatter() {
        var a = first, b = last
        let peer = J.Child(82, start: 30, parent: 50, zombie: true, firstSeen: 110, persistent: true)
        let parent = J.Parent(50, start: 1, parent: 1, tty: "tty-B", otherActiveSession: false)
        a.children?.append(peer)
        a.parents?.append(parent)
        b.children?.insert(peer, at: 0)
        b.parents?.insert(parent, at: 0)
        guard case .informParentOnly(let notes) = J.zombies(a, b, on: "M") else { return XCTFail() }
        XCTAssertEqual(notes.map { $0.parent.pid }, [50, 51])
        XCTAssertEqual(notes.map(\.count), [1, 1])
    }

    func testDisappearedOrNoLongerZombieAndIncompleteListDiffer() {
        var b = last
        b.children?[0].zombie = false
        XCTAssertEqual(J.zombies(first, b, on: "M"), .noPersistentChild)
        b.children = []
        XCTAssertEqual(J.zombies(first, b, on: "M"), .noPersistentChild)
        b.children = nil
        XCTAssertEqual(J.zombies(first, b, on: "M"), .insufficientEvidence)
    }

    func testChildOrParentReuseAndReparenting() {
        var b = last
        b.children?[0].start = 120
        XCTAssertEqual(J.zombies(first, b, on: "M"), .identityChanged)
        b = last
        b.parents?[0].start = 130
        XCTAssertEqual(J.zombies(first, b, on: "M"), .identityChanged)
        b = last
        b.children?[0].parent = 1
        b.parents = []
        XCTAssertEqual(J.zombies(first, b, on: "M"), .identityChanged)
    }

    func testNoAdviceForChangedOrUnconfirmedTerminal() {
        var b = last
        b.parents = []
        XCTAssertEqual(J.zombies(first, b, on: "M"), .unconfirmedParent)
        b = last
        b.parents?[0].tty = "tty-B"
        XCTAssertEqual(J.zombies(first, b, on: "M"), .identityChanged)
        b = last
        b.parents?[0].otherActiveSession = false
        XCTAssertEqual(J.zombies(first, b, on: "M"), .identityChanged)
        b = last
        b.parents?[0].tty = nil
        XCTAssertEqual(J.zombies(first, b, on: "M"), .unconfirmedParent)
    }

    func testPersistenceAndAgeNeedEvidence() {
        var b = last
        b.children?[0].persistent = nil
        XCTAssertEqual(J.zombies(first, b, on: "M"), .insufficientEvidence)
        b.children?[0].persistent = false
        XCTAssertEqual(J.zombies(first, b, on: "M"), .notYet)
        for t: Int64? in [nil, 34, 111] {
            b = last
            b.children?[0].firstSeen = t
            XCTAssertEqual(J.zombies(first, b, on: "M"), .insufficientEvidence)
        }
    }

    func testCrossDeviceStaleAndConflictingSamplesAreHeld() {
        XCTAssertEqual(J.zombies(first, last, on: "B"), .insufficientEvidence)
        XCTAssertEqual(J.zombies(last, first, on: "M"), .insufficientEvidence)
        for stamp in [J.Sample(deviceID: "B", sequence: 6, at: 200),
                      J.Sample(deviceID: "M", sequence: 5, at: 200),
                      J.Sample(deviceID: "M", sequence: 6, at: 110)] {
            var b = last
            b.sample = stamp
            XCTAssertEqual(J.zombies(first, b, on: "M"), .insufficientEvidence)
        }
        var b = last
        b.children?.append(.init(81, start: 120, parent: 51, zombie: true))
        XCTAssertEqual(J.zombies(first, b, on: "M"), .insufficientEvidence)
    }

    private var idle: J.Runner {
        J.Runner(sample: .init(deviceID: "M", sequence: 5, at: 200), local: .runner, owned: true,
                 id: "A", started: 10, stable: true, lastJobRunnerID: "A", lastJobEnd: 99,
                 running: 0, waiting: 0, queueCurrent: true)
    }

    private func verdict(_ row: J.Runner) -> J.RunnerVerdict {
        J.runner(row, current: row, on: "M", idleFor: 100)
    }

    func testThresholdAndEqualityComeFromCaller() {
        XCTAssertEqual(verdict(idle), .askOnly)
        XCTAssertEqual(J.runner(idle, current: idle, on: "M", idleFor: nil), .unknown)
        XCTAssertEqual(J.runner(idle, current: idle, on: "M", idleFor: 101), .unknown)
        XCTAssertEqual(J.runner(idle, current: idle, on: "M", idleFor: 101, inclusive: false), .recent)
        XCTAssertEqual(J.runner(idle, current: idle, on: "M", idleFor: 101, inclusive: true), .askOnly)
        var r = idle
        r.lastJobEnd = 101
        XCTAssertEqual(verdict(r), .recent)
    }

    func testBusyQueuedOrOtherProjectAreNeverIdle() {
        var r = idle
        r.waiting = 1
        XCTAssertEqual(verdict(r), .queued)
        r.running = 1
        XCTAssertEqual(verdict(r), .busy)
        r = idle
        r.owned = false
        XCTAssertEqual(verdict(r), .excluded)
    }

    func testOnlyACompleteEmptyLocalListProvesAbsence() {
        var r = idle
        r.local = .unavailable
        XCTAssertEqual(verdict(r), .unknown)
        r.local = .noneLocal
        XCTAssertEqual(verdict(r), .noneLocal)
        r.local = .otherProcess
        XCTAssertEqual(verdict(r), .notRunner)
    }

    func testUnknownOrInconsistentEvidenceNeverAsks() {
        let changes: [(inout J.Runner) -> Void] = [
            { $0.owned = nil }, { $0.stable = false }, { $0.stable = nil }, { $0.queueCurrent = false },
            { $0.queueCurrent = nil }, { $0.running = nil }, { $0.waiting = nil }, { $0.running = -1 },
            { $0.lastJobRunnerID = "B" }, { $0.id = nil }, { $0.started = nil },
            { $0.lastJobEnd = nil }, { $0.lastJobEnd = 201 }, { $0.lastJobEnd = 9 },
        ]
        for change in changes {
            var r = idle
            change(&r)
            XCTAssertEqual(verdict(r), .unknown)
        }
    }

    func testChangedOrUnavailableCurrentReadingBlocksOldQuestion() {
        XCTAssertEqual(J.runner(idle, current: nil, on: "M", idleFor: 100), .unknown)
        XCTAssertEqual(J.runner(idle, current: idle, on: "B", idleFor: 100), .unknown)
        let changes: [(inout J.Runner) -> Void] = [
            { $0.waiting = 1 }, { $0.running = 1 }, { $0.owned = false },
            { $0.started = 11 }, { $0.lastJobEnd = 98 }, { $0.queueCurrent = false },
            { $0.sample = .init(deviceID: "M", sequence: 6, at: 201) },
        ]
        for change in changes {
            var r = idle
            change(&r)
            XCTAssertEqual(J.runner(idle, current: r, on: "M", idleFor: 100), .unknown)
        }
    }

    func testAChangedFirstObservationCannotRewriteAge() {
        var a = first
        a.children?[0].firstSeen = 110
        XCTAssertEqual(J.zombies(a, last, on: "M"), .insufficientEvidence)
    }

    func testContradictoryParentRowsAreNeverUsed() {
        var b = last
        b.parents?.append(.init(51, start: 10, parent: 1, tty: "tty-B", otherActiveSession: true))
        XCTAssertEqual(J.zombies(first, b, on: "M"), .unconfirmedParent)
        b = last
        b.parents?[0].otherActiveSession = nil
        XCTAssertEqual(J.zombies(first, b, on: "M"), .unconfirmedParent)
    }

    func testInvalidOrMissingIdentityAndTimeCannotOpenAQuestion() {
        var r = idle
        r.id = " "
        r.lastJobRunnerID = " "
        XCTAssertEqual(verdict(r), .unknown)
        r = idle
        r.lastJobEnd = .min
        XCTAssertEqual(verdict(r), .unknown)
        XCTAssertEqual(J.runner(idle, current: idle, on: "M", idleFor: -1), .unknown)
        XCTAssertEqual(J.runner(idle, current: idle, on: "M", idleFor: 0), .unknown)
    }
    private var scope: J.Scope { .init(deviceID: "M", project: "P", grant: "G") }

    private func sample(_ n: UInt64, _ time: Int64) -> J.Sample {
        .init(deviceID: "M", sequence: n, at: time)
    }

    private func frame(_ n: UInt64, _ elapsed: Int64) -> J.Frame {
        var f = last // Includes an externally asserted firstSeen and persistent=true.
        f.sample = sample(n, 110 + elapsed)
        f.children?.append(.init(82, start: 30, parent: 51, zombie: true, persistent: false))
        return f
    }

    func testParentIntervalsIgnoreAssertionsAndOnlyRearmOnRecovery() throws {
        for seconds: Int64 in [119, 120, 121] {
            var stream = J.Intervals(scope: scope)
            XCTAssertEqual(stream.parents(frame(1, 0), owned: [51], current: scope), .notYet)
            stream = try JSONDecoder().decode(J.Intervals.self, from: JSONEncoder().encode(stream))
            let answer = stream.parents(frame(2, seconds), owned: [51], current: scope)
            if seconds < 120 {
                XCTAssertEqual(answer, .notYet)
                continue
            }
            guard case let .informParentOnly(notes) = answer else { return XCTFail() }
            XCTAssertEqual(notes.count, 1)
            XCTAssertEqual(notes[0].count, 2)
            XCTAssertEqual(notes[0].firstSeen, 110)
            stream = try JSONDecoder().decode(J.Intervals.self, from: JSONEncoder().encode(stream))
            XCTAssertEqual(stream.parents(frame(2, seconds), owned: [51], current: scope), .insufficientEvidence)
            XCTAssertEqual(stream.parents(frame(3, 240), owned: [51], current: scope), .notYet)
            var gone = frame(4, 241)
            gone.children = []
            XCTAssertEqual(stream.parents(gone, owned: [51], current: scope), .noPersistentChild)
            _ = stream.parents(frame(5, 242), owned: [51], current: scope)
            guard case .informParentOnly = stream.parents(frame(6, 362), owned: [51], current: scope) else {
                return XCTFail()
            }
        }
    }

    func testParentNeedsUnbrokenHistoryAndCurrentOwnership() {
        for i in 0...7 {
            var stream = J.Intervals(scope: scope)
            _ = stream.parents(frame(1, 0), owned: [51], current: scope)
            var next = frame(i == 0 ? 3 : 2, i == 1 ? -1 : 120)
            if i == 2 { next.parents?[0].start += 1 }
            if i == 3 { next.children = nil }
            if i == 4 { next.children?[0].zombie = nil }
            let live: J.Scope? = i == 5 ? nil : i == 6 ? .init(deviceID: "M", project: "Q", grant: "G") : scope
            let answer = stream.parents(next, owned: i == 7 ? [] : [51], current: live)
            if case .informParentOnly = answer { XCTFail("unexpected \(i)") }
            if case .informParentOnly = stream.parents(frame(4, 121), owned: [51], current: scope) { XCTFail() }
        }
    }

    func testRunnerUsesConfirmedJobEndAndNewReadAtDecision() throws {
        for seconds: Int64 in [10799, 10800, 10801] {
            var stream = J.Intervals(scope: scope)
            var a = idle
            a.sample = sample(1, 99 + seconds)
            XCTAssertEqual(stream.runner(a, checked: a, current: scope), seconds < 10800 ? .recent : .askOnly)
            stream = try JSONDecoder().decode(J.Intervals.self, from: JSONEncoder().encode(stream))
            XCTAssertEqual(stream.runner(a, checked: a, current: scope), .unknown)
            a.sample = sample(2, 11000)
            XCTAssertEqual(stream.runner(a, checked: a, current: scope), seconds < 10800 ? .askOnly : .unknown)
            a.sample = sample(3, 10999)
            a.lastJobEnd = 100
            XCTAssertEqual(stream.runner(a, checked: a, current: scope), .unknown)
            a.sample = sample(4, 11100)
            XCTAssertEqual(stream.runner(a, checked: a, current: scope), .askOnly)
        }
    }

    func testRunnerUnknownIsNotIdle() {
        for i in 0...8 {
            var stream = J.Intervals(scope: scope)
            var a = idle
            a.sample = sample(1, 20000)
            if i == 0 { a.lastJobEnd = nil }
            if i == 1 { a.owned = false }
            if i == 2 { a.waiting = nil }
            if i == 3 { a.running = 1 }
            if i == 4 { a.queueCurrent = false }
            if i == 5 { a.waiting = 1 }
            var b = a
            if i == 6 { b.running = 1 }
            XCTAssertNotEqual(stream.runner(a, checked: i == 7 ? nil : b, current: i == 8 ? nil : scope), .askOnly)
        }
    }

    func testChangedQueueCannotBeReplacedWithAnEarlierSnapshot() {
        var stream = J.Intervals(scope: scope)
        var a = idle
        a.sample = sample(1, 20000)
        var busy = a
        busy.sample = sample(2, 20001)
        busy.running = 1
        XCTAssertEqual(stream.runner(a, checked: busy, current: scope), .unknown)
        XCTAssertNotEqual(stream.runner(a, checked: a, current: scope), .askOnly)
        XCTAssertNotEqual(stream.runner(busy, checked: busy, current: scope), .askOnly)
    }
}
