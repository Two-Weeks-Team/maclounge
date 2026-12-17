import Foundation
import XCTest
@testable import MacFreeSpace

/// Test-run bundles in a made-up folder. Results are read through a stand-in reader, recordings are a few bytes, and
/// the Trash is a folder of the test's own: no real file, device or Trash is touched.
final class ResultBundleTests: XCTestCase {
    private var root: URL!
    private var folder: URL!
    private var shelf: URL!
    private let later = Date().addingTimeInterval(3_600)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("results-" + UUID().uuidString)
        folder = root.appendingPathComponent("runs")
        shelf = root.appendingPathComponent("trash")
        for d in [folder!, shelf!] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// A made-up result: the reader below takes its outcome from a file inside it.
    private func run(_ name: String, _ outcome: String, finished: Double, tests: String = "Dash/testA", video: Bool = true,
                     log: Bool = true) throws {
        let result = folder.appendingPathComponent(name + ".xcresult")
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
        try Data("\(outcome)|\(tests)|\(finished)".utf8).write(to: result.appendingPathComponent("Info.plist"))
        try Data(repeating: 7, count: 40_000).write(to: result.appendingPathComponent("database.sqlite3"))
        if video { try Data(repeating: 1, count: 90_000).write(to: folder.appendingPathComponent(name + ".mov")) }
        if log { try Data("run \(name)".utf8).write(to: folder.appendingPathComponent(name + ".log")) }
    }

    private let read: ResultBundles.Reader = { url in
        guard let text = try? String(contentsOf: url.appendingPathComponent("Info.plist"), encoding: .utf8) else {
            return (.unknown, nil, nil)
        }
        let p = text.split(separator: "|").map(String.init)
        let outcome: ResultBundle.Outcome = p[0] == "Passed" ? .passed : p[0] == "Failed" ? .failed : .unknown
        return (outcome, p[1] + " @ iPhone 16 18.5", Date(timeIntervalSince1970: Double(p[2])!))
    }

    private func mover() -> ResultCleanup.Mover {
        { [shelf] url in
            let to = shelf!.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
    }

    private func candidates() throws -> [String: ResultCandidate.Status] {
        let bundles = try ResultBundles.scan(folder, read: read)
        return Dictionary(uniqueKeysWithValues: ResultBundles.classify(bundles, in: folder, now: later, alive: { _ in false })
            .map { ($0.bundle.id, $0.status) })
    }

    func testOnlyOlderPassingRunsNoOneReliesOnAreOffered() throws {
        try run("pass-1", "Passed", finished: 100)
        try run("pass-2", "Passed", finished: 200)
        try run("pass-3", "Passed", finished: 300)
        try run("fail-1", "Failed", finished: 150)
        try run("odd", "Garbled", finished: 160)
        try Data(repeating: 1, count: 10).write(to: folder.appendingPathComponent("lonely.mov"))
        try run("other-test", "Passed", finished: 50, tests: "Dash/testB")
        try run("cited", "Passed", finished: 120)
        try Data("Evidence: see cited.mov and the run log.".utf8).write(to: folder.appendingPathComponent("EVIDENCE.md"))
        try run("live", "Passed", finished: 130)
        try Data("4242".utf8).write(to: folder.appendingPathComponent("live.recpid"))
        let s = try candidates()
        XCTAssertEqual(s["pass-1"], .ready)
        XCTAssertEqual(s["pass-2"], .ready)
        XCTAssertEqual(s["pass-3"], .keep([.representative]), "the newest pass of a test on a device stays")
        XCTAssertEqual(s["other-test"], .keep([.representative]), "the only pass of another test is its record")
        XCTAssertEqual(s["fail-1"], .keep([.failed]))
        XCTAssertEqual(s["odd"], .keep([.outcomeUnknown]))
        XCTAssertEqual(s["lonely"], .keep([.outcomeUnknown]), "a recording without a result is undetermined")
        XCTAssertEqual(s["cited"], .keep([.referenced]))
        XCTAssertEqual(s["live"], .ready, "a recording whose process has ended no longer holds it")
        let running = ResultBundles.classify(try ResultBundles.scan(folder, read: read), in: folder, now: later,
                                             alive: { $0 == 4242 }).first { $0.bundle.id == "live" }!
        XCTAssertEqual(running.status, .keep([.running]))
        // A bundle just written stays until it has been quiet for ten minutes.
        let now = ResultBundles.classify(try ResultBundles.scan(folder, read: read), in: folder, now: Date(), alive: { _ in false })
        XCTAssertTrue(now.allSatisfy { $0.status != .ready })
    }

    func testAHardLinkedFileIsNotCountedAsThisBundlesSpace() throws {
        try run("pass-1", "Passed", finished: 100)
        try run("pass-2", "Passed", finished: 200)
        try FileManager.default.linkItem(at: folder.appendingPathComponent("pass-1.mov"),
                                         to: root.appendingPathComponent("elsewhere.mov"))
        XCTAssertEqual(try candidates()["pass-1"], .keep([.shared]))
    }

    func testAnApprovedBundleIsCheckedAgainMovedWholeAndRestored() throws {
        try run("pass-1", "Passed", finished: 100)
        try run("pass-2", "Passed", finished: 200)
        let bundle = try XCTUnwrap(try ResultBundles.scan(folder, read: read).first { $0.id == "pass-1" })
        let approval = ResultApproval(bundle, folder: folder, now: later)
        var free: Int64 = 1_000
        let receipt = try ResultCleanup.run(approval, folder: folder, now: later, read: read, alive: { _ in false },
                                            free: { _ in free }, mover: mover()).get()
        free += 0
        XCTAssertEqual(Set(receipt.moved.map { URL(fileURLWithPath: $0.original).lastPathComponent }),
                       ["pass-1.xcresult", "pass-1.mov", "pass-1.log"])
        XCTAssertGreaterThan(receipt.allocated, 100_000)
        XCTAssertEqual(receipt.measuredChange, 0, "in the Trash nothing is freed yet, and the receipt says so")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("pass-1.mov").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("pass-2.mov").path))
        // The same approval does nothing more.
        XCTAssertEqual(ResultCleanup.run(approval, folder: folder, now: later, read: read, alive: { _ in false },
                                         mover: mover()).failureValue, .gone)
        XCTAssertEqual(ResultCleanup.restore(receipt.moved), [])
        XCTAssertEqual(try ResultBundles.scan(folder, read: read).first { $0.id == "pass-1" }?.fingerprint, bundle.fingerprint,
                       "restored as it was")
    }

    func testAnythingChangedSinceApprovalHoldsAndAPartialMoveIsUndone() throws {
        try run("pass-1", "Passed", finished: 100)
        try run("pass-2", "Passed", finished: 200)
        let bundle = try XCTUnwrap(try ResultBundles.scan(folder, read: read).first { $0.id == "pass-1" })
        let approval = ResultApproval(bundle, folder: folder, now: later)
        func attempt(at: Date? = nil, in other: URL? = nil, mover: ResultCleanup.Mover? = nil) -> ResultCleanup.Held? {
            ResultCleanup.run(approval, folder: other ?? folder, now: at ?? later, read: read, alive: { _ in false },
                              mover: mover ?? self.mover()).failureValue
        }
        XCTAssertEqual(attempt(at: later.addingTimeInterval(600)), .expired)
        XCTAssertEqual(attempt(in: shelf), .wrongFolder)
        // A file that grew, a reference written since, a new failing state: each holds it.
        let log = folder.appendingPathComponent("pass-1.log")
        try Data("run pass-1, more".utf8).write(to: log)
        XCTAssertEqual(attempt(), .changed)
        let fresh = ResultApproval(try XCTUnwrap(try ResultBundles.scan(folder, read: read).first { $0.id == "pass-1" }),
                                   folder: folder, now: later)
        try Data("submitted: pass-1.xcresult".utf8).write(to: folder.appendingPathComponent("SUBMISSION.md"))
        XCTAssertEqual(ResultCleanup.run(fresh, folder: folder, now: later, read: read, alive: { _ in false },
                                         mover: mover()).failureValue, .notReady([.referenced]))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("SUBMISSION.md"))
        // The third file fails to move: the two that went come back.
        var count = 0
        let flaky: ResultCleanup.Mover = { [shelf] url in
            count += 1
            if count == 3 { throw ResultCleanup.Held.moveFailed }
            let to = shelf!.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
        XCTAssertEqual(ResultCleanup.run(fresh, folder: folder, now: later, read: read, alive: { _ in false },
                                         mover: flaky).failureValue, .moveFailed)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("pass-1") }),
                       ["pass-1.xcresult", "pass-1.mov", "pass-1.log"], "all or none")
    }

    /// The real xcresulttool on copies of results this project's own UI runs made, one passed and one failed.
    func testRealResultsReadAsPassedAndFailed() throws {
        guard let source = ProcessInfo.processInfo.environment["MACLOUNGE_RESULT_SAMPLES"] else {
            throw XCTSkip("set MACLOUNGE_RESULT_SAMPLES to a folder with passed.xcresult and failed.xcresult copies")
        }
        let passed = ResultBundles.xcresult(URL(fileURLWithPath: source).appendingPathComponent("passed.xcresult"))
        let failed = ResultBundles.xcresult(URL(fileURLWithPath: source).appendingPathComponent("failed.xcresult"))
        XCTAssertEqual(passed.0, .passed)
        XCTAssertEqual(failed.0, .failed)
        XCTAssertEqual(passed.1, failed.1, "the same test on the same device")
        XCTAssertTrue(passed.1?.contains("@ iPhone 16 18.5") == true, passed.1 ?? "")
        XCTAssertEqual(ResultBundles.xcresult(URL(fileURLWithPath: source).appendingPathComponent("missing.xcresult")).0, .unknown)
        // The whole path with the real reader, in a copy, with the Trash a folder of this test's own.
        let fm = FileManager.default
        for (from, to) in [("passed", "run-a"), ("passed", "run-b"), ("failed", "run-fail")] {
            try fm.copyItem(at: URL(fileURLWithPath: source).appendingPathComponent(from + ".xcresult"),
                            to: folder.appendingPathComponent(to + ".xcresult"))
            try Data(repeating: 3, count: 50_000).write(to: folder.appendingPathComponent(to + ".mov"))
        }
        let rows = ResultBundles.classify(try ResultBundles.scan(folder), in: folder, now: later, alive: { _ in false })
        let ready = rows.filter { $0.status == .ready }.map(\.bundle.id)
        XCTAssertEqual(ready.count, 1, "of two passes of the same test on the same device, one stays: \(rows)")
        XCTAssertEqual(rows.first { $0.bundle.id == "run-fail" }?.status, .keep([.failed]))
        let bundle = try XCTUnwrap(rows.first { $0.status == .ready }?.bundle)
        let receipt = try ResultCleanup.run(ResultApproval(bundle, folder: folder, now: later), folder: folder, now: later,
                                            alive: { _ in false }, mover: mover()).get()
        XCTAssertEqual(receipt.moved.count, 2)
        XCTAssertEqual(ResultCleanup.restore(receipt.moved), [])
        XCTAssertEqual(try ResultBundles.scan(folder).first { $0.id == bundle.id }?.fingerprint, bundle.fingerprint)
    }
}

private extension Result {
    var failureValue: Failure? {
        if case let .failure(f) = self { return f }
        return nil
    }
}
