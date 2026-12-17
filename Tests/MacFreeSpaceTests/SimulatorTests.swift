import Foundation
import XCTest
@testable import MacFreeSpace

private extension Result {
    var failureValue: Failure? {
        if case let .failure(f) = self { return f }
        return nil
    }
}

final class SimulatorTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private func device(_ udid: String, state: String = "Shutdown", bytes: Int64? = 1_000, booted: TimeInterval? = 3 * 86_400,
                        available: Bool = true, set: String = "/tmp/set") -> SimulatorDevice {
        SimulatorDevice(udid: udid, name: "Sim \(udid)", runtime: "com.apple.CoreSimulator.SimRuntime.iOS-18-5",
                        deviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation", state: state,
                        isAvailable: available, dataBytes: bytes, dataPath: set + "/" + udid + "/data",
                        lastBootedAt: booted.map { now.addingTimeInterval(-$0) })
    }

    private func owner(_ udid: String, job: String = "maclounge-ui") -> SimulatorOwner {
        SimulatorOwner(udid: udid, job: job, createdAt: now.addingTimeInterval(-5 * 86_400))
    }

    func testParsesWhatSimctlReports() throws {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-5":[{"dataPath":"/s/A/data","dataPathSize":18337792,
        "udid":"A","isAvailable":true,"deviceTypeIdentifier":"t","state":"Shutdown","name":"One",
        "lastBootedAt":"2026-12-16T03:00:00Z"}],"com.apple.CoreSimulator.SimRuntime.iOS-18-5":[]}}
        """
        let devices = try Simulators.parse(Data(json.utf8))
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices[0].dataBytes, 18_337_792)
        XCTAssertEqual(devices[0].runtime, "com.apple.CoreSimulator.SimRuntime.iOS-26-5")
        XCTAssertNotNil(devices[0].lastBootedAt)
        XCTAssertThrowsError(try Simulators.parse(Data("{}".utf8)))
    }

    /// The recorded case: 10 passed, 6 failed and 1 running. Only the idle passed ones a job recorded are ready.
    func testRunningFailedUnrecordedAndRecentDevicesAreKept() {
        var devices = (0..<10).map { device("P\($0)") }
        devices += (0..<6).map { device("F\($0)") }
        devices.append(device("R", state: "Booted", booted: 60))
        devices.append(device("U"))
        devices.append(device("N", booted: 3_600))
        devices.append(device("J"))
        let owners = devices.filter { $0.udid != "U" }.map { owner($0.udid, job: $0.udid == "J" ? "live" : "maclounge-ui") }
        let failures = Set((0..<6).map { "F\($0)" })
        let result = Simulators.classify(devices, owners: owners, failures: failures, runningJobs: ["live"], now: now)
        let status = Dictionary(uniqueKeysWithValues: result.map { ($0.device.udid, $0.status) })
        XCTAssertEqual(result.filter { $0.status == .ready }.count, 10)
        XCTAssertEqual(status["F0"], .keep([.failureEvidence]))
        XCTAssertEqual(status["R"], .keep([.running, .recentlyUsed]))
        XCTAssertEqual(status["U"], .keep([.unknownOwner]))
        XCTAssertEqual(status["N"], .keep([.recentlyUsed]))
        XCTAssertEqual(status["J"], .keep([.ownerJobRunning]))
    }

    /// Two jobs claiming one device is no owner, in either order; one job recorded twice still owns it, and any
    /// claiming job that is running keeps it.
    func testConflictingOrRunningClaimsKeepTheDevice() {
        let d = device("A")
        let closed = SimulatorOwner(udid: "A", job: "closed", createdAt: now.addingTimeInterval(-9 * 86_400))
        let active = SimulatorOwner(udid: "A", job: "active", createdAt: now.addingTimeInterval(-8 * 86_400))
        for owners in [[closed, active], [active, closed]] {
            XCTAssertEqual(Simulators.classify([d], owners: owners, failures: [], runningJobs: ["active"], now: now)[0].status,
                           .keep([.ownerAmbiguous, .ownerJobRunning]))
            XCTAssertEqual(Simulators.classify([d], owners: owners, failures: [], runningJobs: [], now: now)[0].status,
                           .keep([.ownerAmbiguous]))
        }
        XCTAssertEqual(Simulators.classify([d], owners: [closed, closed], failures: [], runningJobs: [], now: now)[0].status,
                       .ready)
    }

    func testUnavailableOrUnmeasuredDevicesNeedALookFirst() {
        let result = Simulators.classify([device("A", available: false), device("B", bytes: nil)],
                                         owners: [owner("A"), owner("B")], failures: [], runningJobs: [], now: now)
        XCTAssertEqual(result.map(\.status), [.review([.unavailable]), .review([.sizeUnknown])])
    }

    /// New devices and growth of the ones already there are two numbers, never one.
    func testGrowthKeepsNewDevicesApartFromGrowth() {
        let before = [device("A", bytes: 1_000), device("B", bytes: 5_000), device("C")]
        let after = [device("A", bytes: 4_000), device("B", bytes: 2_000), device("D", bytes: 7_000), device("E", bytes: nil)]
        let g = Simulators.growth(before: before, after: after)
        XCTAssertEqual(g.newDevices.map(\.udid), ["D", "E"])
        XCTAssertEqual(g.newBytes, 7_000)
        XCTAssertEqual(g.grownBytes, 3_000, "a device that shrank does not cancel growth elsewhere")
        XCTAssertEqual(g.goneDevices, ["C"])
    }

    func testAnApprovedDeviceIsCheckedAgainAndOnlyGuidedNeverRemovedByTheProduct() throws {
        let set = URL(fileURLWithPath: "/tmp/set")
        let d = device("A", set: set.path)
        let approval = SimulatorApproval(device: d, set: set, now: now)
        let guidance = try SimulatorCleanup.prepare(approval, set: set, list: { [d] },
                                                    owners: [owner("A")], failures: [], runningJobs: [], now: now,
                                                    free: { _ in 100 }).get()
        XCTAssertEqual(guidance.remove, ["xcrun", "simctl", "--set", "/tmp/set", "delete", "A"])
        XCTAssertEqual(guidance.recreate, ["xcrun", "simctl", "--set", "/tmp/set", "create", "Sim A", d.deviceType!, d.runtime])
        let user = SimulatorCleanup.userSet
        let mine = device("A", set: user.path)
        let own = try SimulatorCleanup.prepare(SimulatorApproval(device: mine, set: user, now: now), set: user,
                                               list: { [mine] }, owners: [owner("A")], failures: [], runningJobs: [],
                                               now: now, free: { _ in nil }).get()
        XCTAssertEqual(own.remove, ["xcrun", "simctl", "delete", "A"], "only the person's own set goes without --set")
        XCTAssertNil(SimulatorCleanup.verify(guidance, list: { [] }, set: user, now: now, free: { _ in 9_999 }),
                     "a receipt is measured only in the set the guidance was for")
        let still = SimulatorCleanup.verify(guidance, list: { [d] }, set: set, now: now, free: { _ in 100 })
        XCTAssertEqual(still?.gone, false, "nothing was run, so nothing changed")
        let after = SimulatorCleanup.verify(guidance, list: { [] }, set: set, now: now, free: { _ in 1_100 })
        XCTAssertEqual(after?.gone, true)
        XCTAssertEqual(after?.measuredChange, 1_000)
    }

    func testAnythingChangedSinceApprovalHoldsTheDevice() {
        let set = URL(fileURLWithPath: "/tmp/set")
        let d = device("A", set: set.path)
        let approval = SimulatorApproval(device: d, set: set, now: now)
        func attempt(_ list: [SimulatorDevice], owners: [SimulatorOwner]? = nil, at: Date? = nil, in other: URL? = nil,
                     running: Set<String> = [], failures: Set<String> = []) -> SimulatorCleanup.Held? {
            let r = SimulatorCleanup.prepare(approval, set: other ?? set, list: { list },
                                             owners: owners ?? [owner("A")], failures: failures, runningJobs: running,
                                             now: at ?? now, free: { _ in 0 })
            if case let .failure(why) = r { return why }
            return nil
        }
        XCTAssertEqual(attempt([d], at: now.addingTimeInterval(601)), .expired)
        XCTAssertEqual(attempt([]), .gone)
        XCTAssertEqual(attempt([device("A", bytes: 2_000, set: set.path)]), .changed)
        XCTAssertEqual(attempt([device("A", state: "Booted", set: set.path)]), .changed)
        XCTAssertEqual(attempt([device("A", set: "/elsewhere")]), .changed, "another data path is another device")
        XCTAssertEqual(attempt([d], owners: []), .notReady([.unknownOwner]))
        XCTAssertEqual(attempt([d], running: ["maclounge-ui"]), .notReady([.ownerJobRunning]))
        XCTAssertEqual(attempt([d], failures: ["A"]), .notReady([.failureEvidence]))
        XCTAssertEqual(attempt([d], in: URL(fileURLWithPath: "/tmp/other")), .wrongSet)
        XCTAssertNil(attempt([d]))
    }

    func testARunCreditsOnlyWhatAppearedWhileNoOtherJobRan() throws {
        var record = SimulatorRecord()
        let t0 = now
        let a = record.begin("maclounge · xcodebuild", pid: 1, now: t0)
        let got = record.end(a, before: ["OLD"], after: [device("OLD"), device("NEW")], exitCode: 0,
                             now: t0.addingTimeInterval(60), alive: { _ in false })
        XCTAssertEqual(got.credited, ["NEW"])
        XCTAssertEqual(record.owners.map(\.udid), ["NEW"])
        // A failed run leaves its devices as evidence.
        let b = record.begin("maclounge · xcodebuild", pid: 2, now: t0.addingTimeInterval(100))
        record.end(b, before: ["OLD", "NEW"], after: [device("OLD"), device("NEW"), device("BAD")], exitCode: 65,
                   now: t0.addingTimeInterval(160), alive: { _ in false })
        XCTAssertEqual(record.failures, ["BAD"])
        // Two runs at once: what appeared is credited to neither.
        let c = record.begin("one", pid: 3, now: t0.addingTimeInterval(200))
        let d = record.begin("two", pid: 4, now: t0.addingTimeInterval(210))
        XCTAssertEqual(record.runningJobs(alive: { $0 == 3 || $0 == 4 }), ["one", "two"])
        let mixed = record.end(c, before: ["OLD", "NEW", "BAD"], after: [device("X")], exitCode: 0,
                               now: t0.addingTimeInterval(260), alive: { _ in true })
        XCTAssertEqual(mixed.uncredited, ["X"])
        record.end(d, before: [], after: [device("X")], exitCode: 0, now: t0.addingTimeInterval(270), alive: { _ in false })
        XCTAssertFalse(record.owners.contains { $0.udid == "X" }, "the other run overlapped this one too")
        // A run whose process died without ending does not count as running.
        _ = record.begin("dead", pid: 5, now: t0.addingTimeInterval(300))
        XCTAssertEqual(record.runningJobs(alive: { _ in false }), [])
    }

    func testTheRecordFileIsNeverWrittenOverWhenUnreadable() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sims-" + UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let ledger = SimulatorLedger(url: url)
        try ledger.update { _ = $0.begin("a", pid: 1, now: now) }
        XCTAssertEqual(try ledger.read().runs.count, 1)
        try Data("{\"version\": 9}".utf8).write(to: url)
        XCTAssertThrowsError(try ledger.update { _ = $0.begin("b", pid: 2, now: now) })
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{\"version\": 9}")
    }

    /// Real simctl on a device set of its own: never the user's simulators. Runs only when asked, since it needs an
    /// installed iOS runtime.
    func testRealSimctlSetIsInspectedGuidedAndMeasured() throws {
        guard ProcessInfo.processInfo.environment["MACLOUNGE_SIMCTL_SET_TEST"] == "1" else {
            throw XCTSkip("set MACLOUNGE_SIMCTL_SET_TEST=1 to run against a synthetic simctl device set")
        }
        let set = FileManager.default.temporaryDirectory.appendingPathComponent("simset-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        defer {
            for d in (try? SimulatorCleanup.listSet(set)) ?? [] { Self.simctl(set, ["delete", d.udid]) }
            try? FileManager.default.removeItem(at: set)
        }
        let owned = Self.simctl(set, ["create", "ML Owned", "iPhone SE (3rd generation)"])
        let stray = Self.simctl(set, ["create", "ML Stray", "iPhone SE (3rd generation)"])
        let devices = try SimulatorCleanup.listSet(set)
        XCTAssertEqual(Set(devices.map(\.udid)), [owned, stray])
        let later = Date().addingTimeInterval(2 * 86_400)
        let owners = [SimulatorOwner(udid: owned, job: "maclounge-ui", createdAt: Date())]
        let result = Simulators.classify(devices, owners: owners, failures: [], runningJobs: [], now: later)
        XCTAssertEqual(result.first { $0.device.udid == owned }?.status, .ready)
        XCTAssertEqual(result.first { $0.device.udid == stray }?.status, .keep([.unknownOwner]))
        let approval = SimulatorApproval(device: devices.first { $0.udid == owned }!, set: set, now: later)
        let guidance = try SimulatorCleanup.prepare(approval, set: set,
                                                    list: { try SimulatorCleanup.listSet(set) }, owners: owners,
                                                    failures: [], runningJobs: [], now: later,
                                                    free: SimulatorCleanup.freeBytes).get()
        XCTAssertEqual(try SimulatorCleanup.listSet(set).count, 2, "preparing changes nothing")
        // The person runs the command they were shown.
        Self.simctl(set, Array(guidance.remove.dropFirst(4)))
        let receipt = try XCTUnwrap(SimulatorCleanup.verify(guidance, list: { try SimulatorCleanup.listSet(set) },
                                                            set: set, now: later, free: SimulatorCleanup.freeBytes))
        XCTAssertTrue(receipt.gone)
        XCTAssertNotNil(receipt.measuredChange)
        XCTAssertTrue(try SimulatorCleanup.listSet(set).contains { $0.udid == stray }, "the unrecorded device stays")
        // The same approval cannot be used again.
        XCTAssertEqual(SimulatorCleanup.prepare(approval, set: set,
                                                list: { try SimulatorCleanup.listSet(set) }, owners: owners,
                                                failures: [], runningJobs: [], now: later,
                                                free: SimulatorCleanup.freeBytes).failureValue, .gone)
        print("S01 receipt", receipt.gone, receipt.freeBefore ?? -1, receipt.freeAfter ?? -1, guidance.remove.joined(separator: " "))
    }

    @discardableResult
    private static func simctl(_ set: URL, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["simctl", "--set", set.path] + args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try? p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
