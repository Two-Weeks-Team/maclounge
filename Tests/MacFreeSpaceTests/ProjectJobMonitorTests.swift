import Foundation
import XCTest
import MacLoungeKit
@testable import MacFreeSpace

final class ProjectJobMonitorTests: XCTestCase {
    let scope = JobStateAdvice.Scope(deviceID: "test", project: "fixture", grant: "epoch")
    let key = StorageJobKey(project: "fixture", tool: "test", path: "/synthetic")
    let file = DurableFile(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))

    private func snapshot(_ birth: Int64) -> ProjectJobs {
        ProjectJobs(info: { pid in
            .init(pid: pid, ppid: pid - 1, birth: pid == 52 ? birth : Int64(pid) * 1_000_000,
                  zombie: pid == 52, terminal: "tty", otherSession: true, isJob: pid == 50)
        }, children: { [$0 + 1] })
    }

    func testParentIdentityAcrossPollsAndRestart() throws {
        var jobs = StorageJobs()
        _ = jobs.start(key, free: 99, pid: 50, date: Date(timeIntervalSince1970: 60))
        func sample(_ t: Int64, birth: Int64 = 52_000_001) -> WorkNotice? {
            let monitor = ProjectJobMonitor(file: file, inventory: nil, processes: snapshot(birth))
            return monitor.notice(scope: scope, path: key.path, at: t, jobs: jobs, current: { scope }, reread: { jobs })
        }
        for t in stride(from: Int64(100), to: 220, by: 5) { XCTAssertNil(sample(t)) }
        XCTAssertNil(sample(219))
        let note = try XCTUnwrap(sample(220))
        XCTAssertEqual(note.detail, .parent(children: 1, since: 100))
        XCTAssertEqual(sample(221), note)
        XCTAssertNil(sample(222, birth: 52_000_002))
        XCTAssertNil(sample(223))
        XCTAssertNil(sample(350))
    }

    func testIdleQuestionNeedsCurrentZeroCountsAndOneSpecificFinish() throws {
        var jobs = StorageJobs()
        let id = jobs.start(key, free: 10, date: Date(timeIntervalSince1970: 100))
        jobs.end(id, free: 3, date: Date(timeIntervalSince1970: 200))
        func poll(_ t: Int64, wait: Int? = 0, changed: Bool = false, revoke: Bool = false, path: String = "/synthetic") -> WorkNotice? {
            var read = 0
            let host = ProjectJobMonitor(file: file, inventory: { _ in
                read += 1
                return .runner(id: "local", started: 10, project: "fixture", last: id,
                               running: 0, waiting: changed && read == 2 ? 1 : wait)
            }, processes: snapshot(0))
            return host.notice(scope: scope, path: path, at: t, jobs: jobs,
                               current: { revoke && read > 0 ? nil : self.scope }, reread: { jobs })
        }
        XCTAssertNil(poll(10999))
        let note = try XCTUnwrap(poll(11000))
        XCTAssertEqual(note.detail, .runner)
        XCTAssertEqual(poll(11001), note)
        XCTAssertNil(poll(11002, changed: true))
        XCTAssertNil(poll(11003, wait: nil))
        XCTAssertNil(poll(11004, wait: 1))
        XCTAssertNil(poll(11005, revoke: true))
        XCTAssertNil(poll(11006, path: "/other"))
    }

    private func pair(_ file: DurableFile) -> ProjectJobMonitor {
        let processes = ProjectJobs(info: { pid in
            .init(pid: pid, ppid: pid - 1, birth: Int64(pid) * 1_000_000,
                  zombie: pid % 10 == 2, terminal: "tty", otherSession: true, isJob: pid % 10 == 0)
        }, children: { [$0 + 1] })
        return ProjectJobMonitor(file: file, inventory: nil, processes: processes)
    }

    private func ledger(_ projects: [String]) -> StorageJobs {
        var jobs = StorageJobs()
        for project in projects {
            let key = StorageJobKey(project: project, tool: "test", path: "/" + project)
            _ = jobs.start(key, free: 99, pid: project == "A" ? 50 : 60, date: Date(timeIntervalSince1970: 80))
        }
        return jobs
    }

    func testSecondProjectKeepsObservingBehindTheFirstNotice() throws {
        for order in [["A", "B"], ["B", "A"]] {
            let folders = Dictionary(uniqueKeysWithValues: order.map { ($0, "/" + $0) })
            let store = DurableFile(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            var monitor = pair(store)
            var reads = 0
            func sample(_ at: Int64, _ projects: [String]) -> WorkNotice? {
                let jobs = ledger(projects)
                reads = 0
                return monitor.notice(folders: folders, at: at, jobs: jobs,
                    current: { .init(deviceID: "test", project: $0, grant: "epoch") },
                    reread: { reads += 1; return jobs })
            }
            for t in stride(from: Int64(100), to: 220, by: 5) { XCTAssertNil(sample(t, ["A"])) }
            let a = try XCTUnwrap(sample(220, ["A"]))
            XCTAssertEqual(a.project, "A")
            for t in stride(from: Int64(225), through: 345, by: 5) {
                if t == 300 { monitor = pair(store) }
                XCTAssertEqual(sample(t, order), a)
            }
            XCTAssertEqual(reads, 1)
            let b = sample(346, ["B"])
            XCTAssertEqual(b?.project, "B")
            XCTAssertEqual(b?.detail, .parent(children: 1, since: 225))
            XCTAssertNotEqual(b?.id, a.id)
            monitor = pair(store)
            XCTAssertEqual(sample(347, ["B"]), b)
        }
    }

    func testBackgroundProjectNeedsItsOwnUnbrokenCurrentScope() throws {
        enum Break: CaseIterable { case gap, missing, paused, registration, device, revokedDuringRead }
        for reason in Break.allCases {
            let store = DurableFile(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            var monitor = pair(store)
            func sample(_ at: Int64, _ projects: [String]) -> WorkNotice? {
                let jobs = ledger(projects)
                let split = at >= 215
                let device = reason == .device && split ? "other" : "test"
                let epoch = reason == .registration && split ? "replacement" : "epoch"
                var withdrawn = false
                let folders = reason == .paused && at == 215 ? ["A": "/A"] : ["A": "/A", "B": "/B"]
                return monitor.notice(folders: folders, at: at, jobs: jobs, current: { project in
                    if project == "B", withdrawn { return nil }
                    return .init(deviceID: device, project: project, grant: epoch)
                }, reread: {
                    if at == 215 {
                        if reason == .revokedDuringRead { withdrawn = true }
                        if reason == .missing { return nil }
                    }
                    return jobs
                })
            }
            for t in stride(from: Int64(100), through: 210, by: 5) {
                XCTAssertNil(sample(t, ["A", "B"]))
            }
            if reason != .gap { XCTAssertNil(sample(215, ["A", "B"])) }
            monitor = pair(store)
            let start: Int64 = reason == .registration || reason == .device ? 215 : 220
            for t in stride(from: Int64(220), to: start + 120, by: 5) {
                XCTAssertNil(sample(t, ["B"]), "\(reason) at \(t)")
            }
            XCTAssertNil(sample(start + 119, ["B"]))
            let note = try XCTUnwrap(sample(start + 120, ["B"]))
            XCTAssertEqual(note.project, "B")
            XCTAssertEqual(note.detail, .parent(children: 1, since: start))
        }
    }

    func testRunnerWaitsForFreshCountsEvenAfterHigherPriorityProjectEnds() throws {
        var jobs = StorageJobs()
        let b = StorageJobKey(project: "B", tool: "test", path: "/B")
        let id = jobs.start(b, free: 9, date: Date(timeIntervalSince1970: 100))
        jobs.end(id, free: 4, date: Date(timeIntervalSince1970: 200))
        var reads = [String: Int]()
        var waiting: Int? = 0
        let monitor = ProjectJobMonitor(file: file, inventory: { scope in
            reads[scope.project, default: 0] += 1
            guard scope.project == "B" else { return .unavailable }
            return .runner(id: "runner", started: 10, project: "B", last: id, running: 0,
                           waiting: reads["B"] == 2 ? waiting : 0)
        }, processes: snapshot(52_000_001))
        func sample(_ at: Int64) -> WorkNotice? {
            reads = [:]
            var total = 0
            let note = monitor.notice(folders: ["B": "/B", "A": "/A"], at: at, jobs: nil,
                current: { .init(deviceID: "test", project: $0, grant: "epoch") },
                reread: { total += 1; return jobs })
            XCTAssertEqual(total, 2)
            XCTAssertEqual(reads, ["A": 2, "B": 2])
            return note
        }
        let a = jobs.start(.init(project: "A", tool: "test", path: "/A"), free: 9, pid: 50,
                           date: Date(timeIntervalSince1970: 300))
        for t in stride(from: Int64(10_880), to: 11_000, by: 5) { XCTAssertNil(sample(t)) }
        XCTAssertEqual(sample(11_000)?.project, "A")
        jobs.end(a, free: 4, date: Date(timeIntervalSince1970: 11_001))
        waiting = 1
        XCTAssertNil(sample(11_001))
        waiting = nil
        XCTAssertNil(sample(11_002))
        waiting = 0
        let note = try XCTUnwrap(sample(11_003))
        XCTAssertEqual(note.project, "B")
        XCTAssertEqual(note.detail, .runner)
        XCTAssertEqual(sample(11_004), note)
    }
}
