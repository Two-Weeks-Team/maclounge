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
}
