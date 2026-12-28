import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

// Only temporary SwiftPM fixtures. The worker is serial, and each change from
// the test thread waits for settle(). No system lookups, Trash or service.
final class CacheTrialFixture: @unchecked Sendable {
    static let day: TimeInterval = 86_400
    let base: URL
    let live: PhoneCacheDesk.Live
    var keeper: ProjectReadingKeeper
    let rows: [ProjectCatalog.Entry]
    let disk = UUID()
    var now = Date(timeIntervalSince1970: 1_788_000_000.75)
    var survey: CacheSurvey!
    var host: PhoneCacheExactItem!
    var link: CacheTrialLink!
    var mode: CacheTrialLink.Enrollment? = .participating
    var holds: [CacheTrialLink.Hold] = []
    var days = 7, current = 1, sequence = 4
    var end: Int?
    var decision: String?
    var alias = "alias", registration = "alias", evidence = "basis"
    var available = true, observing = true, projection = true
    var omitDecision = false, omitEnd = false
    var wrongProject = false, wrongDevice = false, wrongEpoch = false
    var staleSequence = false, malformed = false, incomplete = false
    var alternative: PhoneCacheDesk.Live?
    var clocks: [Int] = []
    var activityChecks: [String] = []
    var kept = Set<String>()
    var excluded = Set<String>()
    var pins: [PhoneCacheDesk.Proposal] = []
    var onPin: () -> Void = {}
    var onActivity: (String) -> Void = { _ in }
    var onAccess: (CacheTrialLink.Purpose) -> Void = { _ in }
    var attemptedMoves = 0
    var failMove: Int?
    var moveDelay: TimeInterval = 0
    var entries: [String: String] = [:]
    var folder: URL { base.appendingPathComponent("local-trial") }
    var ledger: CacheLedger { .init(url: base.appendingPathComponent("book")) }
    // A legacy writer could persist zero. The protected writer must reject
    // that mutation, but a reader can still encounter the old bytes.
    func loadLegacyZeroSequence() throws {
        XCTAssertThrowsError(try ledger.update { $0.hostSequence = 0 })
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledger.url.path))
        try Data(#"{"version":1,"cleaned":[],"hostSequence":0}"#.utf8).write(to: ledger.url)
        XCTAssertEqual(try ledger.read().hostSequence, 0)
    }

    var tick: Int { Int(now.timeIntervalSince1970.rounded(.down)) }
    var id: String { live.folders.keys.sorted()[0] }

    init(_ projects: [String] = ["Sample"]) throws {
        let tmp = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        base = try XCTUnwrap(BuildCaches.realRoot(URL(fileURLWithPath: tmp)))
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        keeper = ProjectReadingKeeper(store: ProjectReadingStore(folder: base))
        keeper.use(registration: "local-phone")
        var repos: [[String: Any]] = []
        for name in projects {
            let root = base.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let key = root.lastPathComponent.lowercased()
            repos.append(["id": "repo-" + key, "kind": "git", "displayName": name,
                          "path": root.path, "gitRemoteIdentity": ["canonicalKey": "github.com/fixture/" + key]])
        }
        rows = ProjectCatalog.parse(try JSONSerialization.data(withJSONObject: ["ok": true, "repos": repos]))
        keeper.update(catalog: rows)
        XCTAssertEqual(keeper.receive(ProjectAnswer(question: try XCTUnwrap(keeper.question).id,
                                                   reading: rows.map(\.project.id))), .saved)
        for row in rows {
            let key = URL(fileURLWithPath: row.folder).lastPathComponent.lowercased()
            let binding = OrcaWorkspaces.Binding(repoId: "repo-" + key, projectId: "github:fixture/" + key,
                                                setupId: "here")
            XCTAssertTrue(keeper.confirm(project: row.project.id, registration: binding.registrationKey))
        }
        live = .init(registration: "local-phone", folders: keeper.cacheFolders(in: rows))
        XCTAssertEqual(live.folders.count, projects.count)
        open()
    }

    func add(_ age: TimeInterval, project: String = "Sample", name: String = "A.build",
             size: Int = 16_384) throws {
        let home = base.appendingPathComponent(project + "/.build")
        let config = home.appendingPathComponent("arch/debug")
        let item = config.appendingPathComponent(name)
        let object = item.appendingPathComponent("file")
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        try Data(repeating: 1, count: size).write(to: object)
        try Data("{}".utf8).write(to: home.appendingPathComponent("workspace-state.json"))
        try Data("{}".utf8).write(to: config.appendingPathComponent("description.json"))
        for path in [object, item] {
            try FileManager.default.setAttributes([.modificationDate: now - age], ofItemAtPath: path.path)
        }
        entries[item.path] = ResultBundles.describe(item).fingerprint
    }

    func activate() {
        days = 3
        current = 2
        end = tick + 604_800
    }

    func access(_ purpose: CacheTrialLink.Purpose, project: String) -> CacheTrialLink.Access? {
        onAccess(purpose)
        guard available, purpose != .observe || observing, let job = survey.jobScope(project: project) else { return nil }
        return .init(live: alternative ?? live, project: wrongProject ? "other" : project, registrationAlias: alias,
                     binding: .init(device: wrongDevice ? "other" : job.deviceID, registration: registration,
                                    grant: wrongEpoch ? "other" : job.grant, selection: live.revision,
                                    proposal: "plan", evidence: evidence, current: current, sequence: sequence))
    }

    func response(_ at: Int) -> Data? {
        clocks.append(at)
        guard projection, let job = survey.jobScope(project: id) else { return nil }
        if malformed { return Data("{}".utf8) }
        let binding: [String: Any] = ["device": job.deviceID, "registration": registration, "grant": job.grant,
                                     "selection": live.revision, "proposal": "plan", "evidence": evidence,
                                     "current": current, "sequence": staleSequence ? sequence - 1 : sequence]
        let rule: [String: Any] = ["device": job.deviceID, "key": "cache.min_idle_days",
                                   "days": days, "version": days == 3 ? 2 : 1, "at": at]
        var value: [String: Any] = ["binding": binding, "survey": rule]
        if !omitDecision { value["decision"] = decision as Any }
        if !omitEnd { value["end"] = end as Any }
        return try? JSONSerialization.data(withJSONObject: value)
    }

    func open(installed: Bool = true, hasSurvey: Bool = true) {
        survey = CacheSurvey(file: .init(url: base.appendingPathComponent("cursor")),
                             windows: .init(url: base.appendingPathComponent("windows")),
                             volume: { [unowned self] _ in disk })
        link = .init(directory: folder, enrollment: { [unowned self] _ in mode },
                     current: { [unowned self] in access($0, project: $1) },
                     project: { [unowned self] in response($0) }, held: { [unowned self] in holds.append($0) })
        let activity = CacheActivity(openFiles: { _ in false }, working: { [unowned self] root in
            activityChecks.append(root.lastPathComponent)
            onActivity(root.lastPathComponent)
            if incomplete { CacheScan.failed() }
            return false
        }, reproducible: { _ in true }, confirmedActivity: { [unowned self] in kept.contains($0.lastPathComponent) })
        var tools = PhoneCacheDesk.Tools(now: { [unowned self] in now }, activity: activity, ledger: ledger,
            spent: .init(url: base.appendingPathComponent("spent")), free: { _ in 99 },
            restoreIO: .init(probe: { [unowned self] path, expected in
                guard let found = entries[path] else { return .absent }
                return found == expected ? .matching : .different
            }, putBack: { [unowned self] row in
                entries[row.original] = entries.removeValue(forKey: row.trashed)
                return true
            }),
            mover: { [unowned self] url in
                attemptedMoves += 1
                if attemptedMoves == failMove { throw CocoaError(.fileWriteUnknown) }
                now += moveDelay
                let out = base.appendingPathComponent("virtual-\(attemptedMoves)")
                entries[out.path] = entries.removeValue(forKey: url.path)
                return out
            }, confirm: { [unowned self] in live.folders.values.contains($0.path) })
        tools.survey = hasSurvey ? survey : nil
        tools.trial = installed ? link : nil
        tools.proposed = { [unowned self] proposal in
            XCTAssertNil(host.cacheOffer)
            XCTAssertEqual((try? ledger.read())?.hostSequence, proposal.stamp.sequence)
            pins.append(proposal)
            onPin()
        }
        host = PhoneCacheExactItem(tools: tools, provider: nil, read: { _ in nil },
                                   measure: { _, _ in XCTFail(); return nil }, eligible: { [unowned self] cache in
            PhoneCacheDesk.eligible(cache) && !excluded.contains(URL(fileURLWithPath: cache.project).lastPathComponent)
        })
        host.update(live)
        survey.sample(volume: disk, capacity: 1_000_000)
    }

    @discardableResult func search() -> CacheOffer? {
        host.searchIfNeeded()
        host.settle()
        return host.cacheOffer
    }
}

final class CacheTrialLinkTests: XCTestCase {
    typealias Fixture = CacheTrialFixture

    func testOrdinaryC4QuietPeriodIsUnchangedWithOrWithoutProvider() throws {
        for installed in [false, true] {
            for age in [599.75, 600.0] {
                let f = try Fixture()
                try f.add(age)
                f.mode = .ordinary
                f.open(installed: installed)
                XCTAssertEqual(f.search() != nil, age >= 600)
                XCTAssertEqual(f.activityChecks, ["Sample"])
                XCTAssertTrue(f.holds.isEmpty)
                XCTAssertTrue(f.clocks.isEmpty)
            }
        }
    }

    func testThreeAndSevenDayBoundariesUseNewestItemAfterQuietPeriod() throws {
        for days in [3, 7] {
            for delta in [-0.25, 0, 0.25] {
                let f = try Fixture()
                if days == 3 { f.activate() }
                try f.add(8 * Fixture.day)
                try f.add(Double(days) * Fixture.day + delta, name: "B.build")
                XCTAssertEqual(f.search() != nil, delta >= 0)
                XCTAssertEqual(f.clocks, [f.tick])
                XCTAssertEqual(f.activityChecks, ["Sample"])
                XCTAssertEqual(f.pins.count, delta < 0 ? 0 : 1)
                XCTAssertTrue(f.holds.isEmpty)
            }
        }
    }

    func testNoFallbackWhenEnrollmentOrProjectionOrLiveAuthorityIsUnknown() throws {
        let faults: [(Fixture) -> Void] = [
            { $0.mode = nil }, { $0.available = false }, { $0.wrongDevice = true }, { $0.wrongEpoch = true },
            { $0.wrongProject = true }, { $0.alias = "wrong" }, { $0.projection = false },
            { $0.staleSequence = true }, { $0.malformed = true }, { $0.current = 2 },
            { $0.days = 0 }, { $0.open(hasSurvey: false) },
            { $0.alternative = .init(registration: "other", folders: $0.live.folders) },
            { $0.alternative = .init(registration: $0.live.registration, folders: $0.live.folders) },
        ]
        for (index, setup) in faults.enumerated() {
            let f = try Fixture()
            try f.add(9 * Fixture.day)
            setup(f)
            XCTAssertNil(f.search(), "case \(index)")
            XCTAssertTrue(f.activityChecks.isEmpty, "case \(index)")
            XCTAssertTrue(f.pins.isEmpty)
            XCTAssertEqual(f.holds.count, 1)
        }
    }

    func testPendingAfterEndUsesSevenDaysAndCannotImplyRollbackOrKeep() throws {
        for decision in [nil, "keep", "rollback", "bad"] as [String?] {
            let f = try Fixture()
            try f.add(4 * Fixture.day)
            f.activate()
            f.end = f.tick
            f.days = decision == "keep" ? 3 : 7
            f.current = decision == "rollback" ? 1 : 2
            f.decision = decision
            XCTAssertEqual(f.search() != nil, decision == "keep")
            XCTAssertEqual(f.holds.isEmpty, decision != "bad")
        }
    }

    func testLargestQualifiedWinsAndAllOriginalRowsReachC6AndActivityExplanation() throws {
        let f = try Fixture(["First", "Kept", "Last"])
        try f.add(7 * Fixture.day, project: "First", size: 16_384)
        try f.add(2 * Fixture.day, project: "First", name: "index", size: 131_072)
        try f.add(9 * Fixture.day, project: "Last", size: 32_768)
        try f.add(1 * Fixture.day, project: "Kept", size: 262_144)
        f.kept.insert("Kept")
        for _ in 1...2 {
            let card = try XCTUnwrap(f.search())
            XCTAssertEqual(card.project, "Last")
            XCTAssertEqual(card.keptByActivity, ["Kept"])
            XCTAssertEqual(f.pins.last?.offer, card.id)
            XCTAssertEqual(f.pins.last?.target, card.target)
            XCTAssertEqual(f.pins.last?.cache.allocated, card.allocated)
            f.now += PhoneCacheDesk.searchPause
        }
        XCTAssertEqual(f.clocks.count, 2)
        XCTAssertEqual(f.pins.count, 2)
        XCTAssertEqual(f.activityChecks, ["First", "Kept", "Last", "First", "Kept", "Last"])
        let notice = try XCTUnwrap(f.survey.current(at: f.now - PhoneCacheDesk.searchPause))
        guard case .buildFiles(2, _, nil) = notice.detail else { return XCTFail("expected all rows from First") }
    }

    func testIncompleteOrChangedWhileSearchingCannotPinOrPublishAnEarlierWinner() throws {
        let faults: [(Fixture) -> Void] = [
            { $0.incomplete = true }, { $0.available = false }, { $0.mode = .ordinary },
            { $0.sequence += 1 }, { $0.current = 1 }, { $0.now += 600 }, { $0.now -= 1 },
            { $0.host.update(nil) }, { $0.now += 1 },
        ]
        for (index, fault) in faults.enumerated() {
            let f = try Fixture(["First", "Last"])
            f.activate()
            f.end = f.tick + 1
            try f.add(5 * Fixture.day, project: "First", size: 65_536)
            try f.add(5 * Fixture.day, project: "Last")
            f.onActivity = { [unowned f] in if $0 == "Last" { fault(f) } }
            XCTAssertNil(f.search(), "case \(index)")
            XCTAssertTrue(f.pins.isEmpty)
            XCTAssertEqual(f.holds.count, 1)
        }
    }

    func testC5PinCanInvalidateALookWithoutPublishingAnOfferOrOverlappingC6() throws {
        let f = try Fixture()
        try f.add(9 * Fixture.day)
        f.onPin = { [unowned f] in f.sequence += 1 }
        XCTAssertNil(f.search())
        f.now += PhoneCacheDesk.searchPause
        XCTAssertNil(f.search())
        XCTAssertEqual(f.pins.count, 2)
        XCTAssertEqual(f.holds.count, 2)
        let notice = try XCTUnwrap(f.survey.current(at: f.now))
        guard case .buildFiles(1, _, nil) = notice.detail else { return XCTFail("no card was published") }
    }
}
