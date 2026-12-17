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
        SimulatorDevice(udid: udid, name: "Sim \(udid) mlj-test", runtime: "com.apple.CoreSimulator.SimRuntime.iOS-18-5",
                        deviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation", state: state,
                        isAvailable: available, dataBytes: bytes, dataPath: set + "/" + udid + "/data",
                        lastBootedAt: booted.map { now.addingTimeInterval(-$0) })
    }

    private let here = URL(fileURLWithPath: "/tmp/set")

    private func owner(_ udid: String, job: String = "maclounge-ui", set: String? = "/tmp/set",
                       tag: String? = "mlj-test") -> SimulatorOwner {
        SimulatorOwner(udid: udid, job: job, createdAt: now.addingTimeInterval(-5 * 86_400), set: set, tag: tag)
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
        let result = Simulators.classify(devices, set: here, owners: owners, failures: failures, runningJobs: ["live"], now: now)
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
        let closed = owner("A", job: "closed")
        let active = owner("A", job: "active")
        for owners in [[closed, active], [active, closed]] {
            XCTAssertEqual(Simulators.classify([d], set: here, owners: owners, failures: [], runningJobs: ["active"], now: now)[0].status,
                           .keep([.ownerAmbiguous, .ownerJobRunning]))
            XCTAssertEqual(Simulators.classify([d], set: here, owners: owners, failures: [], runningJobs: [], now: now)[0].status,
                           .keep([.ownerAmbiguous]))
        }
        XCTAssertEqual(Simulators.classify([d], set: here, owners: [closed, closed], failures: [], runningJobs: [], now: now)[0].status,
                       .ready)
    }

    /// A device a job made a second ago is recent, whatever old boot time it carries; a boot time that does not
    /// read keeps it, and is not the same as never booted.
    func testRecencyIsTheLaterOfBootAndMakingAndAnUnreadableBootKeeps() throws {
        let fresh = SimulatorOwner(udid: "A", job: "j", createdAt: now.addingTimeInterval(-1), set: "/tmp/set", tag: "mlj-test")
        XCTAssertEqual(Simulators.classify([device("A", booted: 30 * 86_400)], set: here, owners: [fresh], failures: [],
                                           runningJobs: [], now: now)[0].status, .keep([.recentlyUsed]))
        let json = """
        {"devices":{"r":[
          {"udid":"B","name":"B mlj-test","state":"Shutdown","isAvailable":true,"dataPathSize":1,"dataPath":"/tmp/set/B/data","lastBootedAt":"not a date"},
          {"udid":"C","name":"C mlj-test","state":"Shutdown","isAvailable":true,"dataPathSize":1,"dataPath":"/tmp/set/C/data"}]}}
        """
        let parsed = try Simulators.parse(Data(json.utf8))
        XCTAssertEqual(parsed.map(\.bootTimeUnreadable), [true, false])
        let rows = Simulators.classify(parsed, set: here, owners: [owner("B"), owner("C")], failures: [], runningJobs: [],
                                       now: now)
        XCTAssertEqual(rows[0].status, .keep([.bootTimeUnreadable]), "an old making time does not stand in for it")
        XCTAssertEqual(rows[1].status, .ready, "never booted, made five days ago")
    }

    /// A job uses again only a device it is proven to have made, of the same runtime and type, shut down, available,
    /// not evidence and claimed by no other running job; the oldest one, so one stays in use.
    func testAJobReusesOnlyItsOwnIdleDeviceOfTheSameKind() {
        func d(_ id: String, _ name: String, runtime: String = "R18", type: String = "T", state: String = "Shutdown",
               available: Bool = true) -> SimulatorDevice {
            SimulatorDevice(udid: id, name: name, runtime: runtime, deviceType: type, state: state, isAvailable: available,
                            dataBytes: 1, dataPath: "/tmp/set/\(id)/data", lastBootedAt: nil)
        }
        func own(_ id: String, job: String = "ml · ui", tag: String = "mlj-a", at: TimeInterval = 0) -> SimulatorOwner {
            SimulatorOwner(udid: id, job: job, createdAt: now.addingTimeInterval(at), set: "/tmp/set", tag: tag)
        }
        var record = SimulatorRecord()
        record.owners = [own("OLD", at: -100), own("NEW", at: -10), own("BOOT"), own("FAIL"), own("OTHER", job: "other"),
                         own("NOTAG"), own("R26"), own("TWO"), own("TWO", job: "other")]
        record.failures = ["FAIL"]
        let devices = [d("NEW", "UI mlj-a"), d("OLD", "UI mlj-a"), d("BOOT", "UI mlj-a", state: "Booted"),
                       d("FAIL", "UI mlj-a"), d("OTHER", "UI mlj-a"), d("NOTAG", "UI"), d("R26", "UI mlj-a", runtime: "R26"),
                       d("TWO", "UI mlj-a"), d("STRAY", "UI mlj-a")]
        let me = record.begin("ml · ui", pid: 1, set: here, now: now)
        func pick(_ r: SimulatorRecord = record, runtime: String = "R18") -> String? {
            Simulators.reusable(devices, set: here, record: r, job: "ml · ui", runtime: runtime, deviceType: "T",
                                excludingRun: me, alive: { _ in true })?.udid
        }
        XCTAssertEqual(pick(), "OLD", "its own running run does not keep it from its own devices")
        XCTAssertEqual(pick(runtime: "R26"), "R26")
        XCTAssertNil(pick(runtime: "R99"))
        var busy = record
        _ = busy.begin("ml · ui", pid: 2, set: here, now: now)
        XCTAssertNil(pick(busy), "another run of the same job is using its devices")
    }

    /// A device used again by a run that fails, or that stops without ending, is kept as evidence: not handed out
    /// again, not offered for removal; a retry gets a new one.
    func testADeviceUsedAgainByAFailedOrBrokenOffRunIsKept() {
        let set = URL(fileURLWithPath: "/synthetic/A")
        var r = SimulatorRecord()
        let first = r.begin("QA", pid: 1, set: set, now: now)
        let d = SimulatorDevice(udid: "S", name: "Synthetic " + r.tag(of: first)!, runtime: "rt", deviceType: "ty",
                                state: "Shutdown", isAvailable: true, dataBytes: 100, dataPath: nil, lastBootedAt: nil)
        r.end(first, before: [], after: [d], exitCode: 0, now: now.addingTimeInterval(10), alive: { _ in true })
        func pick(_ record: SimulatorRecord, _ run: UUID, alive: @escaping (Int32) -> Bool = { _ in true }) -> String? {
            Simulators.reusable([d], set: set, record: record, job: "QA", runtime: "rt", deviceType: "ty", excludingRun: run,
                                alive: alive)?.udid
        }
        func offered(_ record: SimulatorRecord, alive: @escaping (Int32) -> Bool) -> SimulatorCandidate.Status {
            Simulators.classify([d], set: set, owners: record.owners, failures: record.evidence(alive: alive),
                                runningJobs: record.runningJobs(alive: alive), now: now.addingTimeInterval(3 * 86_400))[0].status
        }
        // Fails on the device it was handed.
        var failed = r
        let second = failed.begin("QA", pid: 2, set: set, now: now.addingTimeInterval(20))
        XCTAssertEqual(pick(failed, second), "S")
        XCTAssertTrue(failed.use(second, udid: "S"))
        failed.end(second, before: ["S"], after: [d], exitCode: 65, now: now.addingTimeInterval(30), alive: { _ in true })
        XCTAssertEqual(failed.failures, ["S"])
        let retry = failed.begin("QA", pid: 3, set: set, now: now.addingTimeInterval(40))
        XCTAssertNil(pick(failed, retry), "the retry gets a new device; the failed one is left as it was")
        XCTAssertEqual(offered(failed, alive: { _ in false }), .keep([.failureEvidence]))
        // Stops without ending, its process gone.
        var broken = r
        let third = broken.begin("QA", pid: 4, set: set, now: now.addingTimeInterval(20))
        broken.use(third, udid: "S")
        let next = broken.begin("QA", pid: 5, set: set, now: now.addingTimeInterval(40))
        XCTAssertNil(pick(broken, next, alive: { $0 == 5 }))
        XCTAssertEqual(offered(broken, alive: { _ in false }), .keep([.failureEvidence]))
        // Passes: the device can be used again.
        var passed = r
        let fourth = passed.begin("QA", pid: 6, set: set, now: now.addingTimeInterval(20))
        passed.use(fourth, udid: "S")
        passed.end(fourth, before: ["S"], after: [d], exitCode: 0, now: now.addingTimeInterval(30), alive: { _ in true })
        XCTAssertEqual(pick(passed, passed.begin("QA", pid: 7, set: set, now: now.addingTimeInterval(40))), "S")
    }

    func testUnavailableOrUnmeasuredDevicesNeedALookFirst() {
        let result = Simulators.classify([device("A", available: false), device("B", bytes: nil)], set: here,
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
        XCTAssertEqual(guidance.recreate, ["xcrun", "simctl", "--set", "/tmp/set", "create", "Sim A mlj-test", d.deviceType!, d.runtime])
        let user = SimulatorCleanup.userSet
        let mine = device("A", set: user.path)
        let own = try SimulatorCleanup.prepare(SimulatorApproval(device: mine, set: user, now: now), set: user,
                                               list: { [mine] }, owners: [owner("A", set: user.standardizedFileURL.path)],
                                               failures: [], runningJobs: [],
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
        XCTAssertEqual(attempt([d], at: now.addingTimeInterval(600)), .expired, "the tenth minute is already past it")
        XCTAssertTrue(approval.valid(at: now.addingTimeInterval(599)))
        XCTAssertFalse(approval.valid(at: now.addingTimeInterval(600)), "the window closes its command at this moment")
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

    private func named(_ udid: String, _ name: String, set: String = "/tmp/set") -> SimulatorDevice {
        SimulatorDevice(udid: udid, name: name, runtime: "r", deviceType: "t", state: "Shutdown", isAvailable: true,
                        dataBytes: 100, dataPath: set + "/" + udid + "/data", lastBootedAt: nil)
    }

    /// Only a device with the run's tag in its name, in the run's set, is the run's; what appears without it may be
    /// Xcode's own. A failed run keeps everything that appeared.
    func testARunCreditsOnlyTheDevicesCarryingItsTag() throws {
        var record = SimulatorRecord()
        let a = record.begin("maclounge · xcodebuild", pid: 1, set: here, now: now)
        let tag = try XCTUnwrap(record.tag(of: a))
        let got = record.end(a, before: ["OLD"], after: [named("OLD", "old"), named("NEW", "UI \(tag)"),
                                                         named("XC", "Clone 1 of iPhone")],
                             exitCode: 0, now: now.addingTimeInterval(60), alive: { _ in false })
        XCTAssertEqual(got.credited, ["NEW"])
        XCTAssertEqual(got.uncredited, ["XC"], "a device without the tag is not the job's")
        XCTAssertEqual(record.owners.map(\.udid), ["NEW"])
        let b = record.begin("maclounge · xcodebuild", pid: 2, set: here, now: now.addingTimeInterval(100))
        let btag = try XCTUnwrap(record.tag(of: b))
        XCTAssertNotEqual(tag, btag)
        record.end(b, before: ["OLD", "NEW", "XC"], after: [named("BAD", "UI \(btag)"), named("XC2", "Clone")],
                   exitCode: 65, now: now.addingTimeInterval(160), alive: { _ in false })
        XCTAssertEqual(Set(record.failures), ["BAD", "XC2"], "a failed run keeps everything that appeared")
        _ = record.begin("dead", pid: 5, set: here, now: now.addingTimeInterval(300))
        XCTAssertEqual(record.runningJobs(alive: { _ in false }), [], "a run whose process died is not running")
    }

    /// Two runs in the same second, ending in either order: a device with no tag is no one's, also after a round
    /// trip through the file, which now keeps fractions.
    func testRunsInTheSameSecondCreditNothingUntagged() throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for (firstEnd, secondEnd, failed) in [(0.5, 0.6, true), (0.6, 0.5, false), (1.5, 1.6, true)] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("sims-" + UUID().uuidString + ".json")
            defer { try? FileManager.default.removeItem(at: url) }
            let ledger = SimulatorLedger(url: url)
            let d = named("A", "Synthetic")
            let a = try ledger.update { $0.begin("first", pid: 10, set: here, now: base.addingTimeInterval(0.1)) }
            let b = try ledger.update { $0.begin("second", pid: 11, set: here, now: base.addingTimeInterval(0.2)) }
            let ra = try ledger.update { $0.end(a, before: [], after: [d], exitCode: failed ? 65 : 0,
                                                 now: base.addingTimeInterval(firstEnd), alive: { _ in true }) }
            let rb = try ledger.update { $0.end(b, before: [], after: [d], exitCode: 0,
                                                 now: base.addingTimeInterval(secondEnd), alive: { _ in true }) }
            XCTAssertEqual(ra.credited + rb.credited, [])
            let r = try ledger.read()
            XCTAssertEqual(r.runs.first { $0.id == a }?.startedAt.timeIntervalSince1970 ?? 0,
                           base.addingTimeInterval(0.1).timeIntervalSince1970, accuracy: 0.001, "fractions survive the file")
            let status = Simulators.classify([d], set: here, owners: r.owners, failures: Set(r.failures), runningJobs: [],
                                             now: base.addingTimeInterval(172_800))[0].status
            XCTAssertNotEqual(status, .ready)
        }
    }

    /// A record kept to the second, from before sets and tags, still reads, and proves nothing.
    func testAnOlderRecordReadsAndProvesNothing() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sims-" + UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"{"version":1,"failures":[],"runs":[{"id":"\#(UUID().uuidString)","job":"second","pid":11,"startedAt":"2027-01-15T08:00:00Z","endedAt":"2027-01-15T08:00:00Z"}],"owners":[{"udid":"A","job":"second","createdAt":"2027-01-15T08:00:00Z"}]}"#
        try Data(old.utf8).write(to: url)
        let r = try SimulatorLedger(url: url).read()
        XCTAssertEqual(r.owners.count, 1)
        XCTAssertEqual(Simulators.classify([named("A", "Synthetic")], set: here, owners: r.owners, failures: [],
                                           runningJobs: [], now: now)[0].status, .keep([.ownerUnproven]))
    }

    /// The same id in two sets is two devices: a record from one set says nothing about the other.
    func testARecordProvesADeviceOnlyInItsOwnSet() {
        let proof = owner("A", job: "j", set: "/tmp/set")
        XCTAssertEqual(Simulators.classify([named("A", "UI mlj-test")], set: here, owners: [proof], failures: [],
                                           runningJobs: [], now: now)[0].status, .ready)
        XCTAssertEqual(Simulators.classify([named("A", "UI mlj-test", set: "/tmp/other")], set: URL(fileURLWithPath: "/tmp/other"),
                                           owners: [proof], failures: [], runningJobs: [], now: now)[0].status,
                       .keep([.unknownOwner]))
        XCTAssertEqual(Simulators.classify([named("A", "renamed")], set: here, owners: [proof], failures: [],
                                           runningJobs: [], now: now)[0].status, .keep([.ownerUnproven]),
                       "a device that no longer carries the tag is not proven")
    }

    /// What the window shows and copies reads back, through a shell, as exactly the words it was made of; only
    /// printf runs.
    func testCommandsReadBackAsTheirOwnWords() throws {
        let words = ["xcrun", "simctl", "--set", "/tmp/My Sets/it's \"here\"", "create", "Ann's iPhone $HOME `x` *",
                     "com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation", "", "a\\b", "줄\n바꿈"]
        let line = SimulatorCleanup.shellLine(words)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "printf '%s\\0' " + line]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var back = String(decoding: data, as: UTF8.self).components(separatedBy: "\0")
        back.removeLast()
        XCTAssertEqual(back, words)
        XCTAssertEqual(SimulatorCleanup.shellLine(["xcrun", "simctl", "delete", "AB-12"]), "xcrun simctl delete AB-12")
    }

    func testTheRecordFileIsNeverWrittenOverWhenUnreadable() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sims-" + UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let ledger = SimulatorLedger(url: url)
        try ledger.update { _ = $0.begin("a", pid: 1, set: here, now: now) }
        XCTAssertEqual(try ledger.read().runs.count, 1)
        try Data("{\"version\": 9}".utf8).write(to: url)
        XCTAssertThrowsError(try ledger.update { _ = $0.begin("b", pid: 2, set: here, now: now) })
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
        let owned = Self.simctl(set, ["create", "ML Owned mlj-e2e", "iPhone SE (3rd generation)"])
        let stray = Self.simctl(set, ["create", "ML Stray", "iPhone SE (3rd generation)"])
        let devices = try SimulatorCleanup.listSet(set)
        XCTAssertEqual(Set(devices.map(\.udid)), [owned, stray])
        let later = Date().addingTimeInterval(2 * 86_400)
        let owners = [SimulatorOwner(udid: owned, job: "maclounge-ui", createdAt: Date(),
                                     set: set.standardizedFileURL.path, tag: "mlj-e2e")]
        let result = Simulators.classify(devices, set: set, owners: owners, failures: [], runningJobs: [], now: later)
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
