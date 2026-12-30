import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

final class CacheSurveyTests: XCTestCase {
    // A synthetic SwiftPM project. Only the serial desk uses these counters and
    // the clock is advanced only after settle().
    private final class Setup: @unchecked Sendable {
        let base, root: URL
        let live: PhoneCacheDesk.Live
        var time = Date(timeIntervalSince1970: 4_102_444_800)
        var reads = 0
        var busy: Bool? = false
        let disk = UUID()
        var wrongDisk = false
        var incomplete = false
        var survey: CacheSurvey!
        var desk: PhoneCacheDesk!

        init() throws {
            let path = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
            base = URL(fileURLWithPath: path).standardizedFileURL.appendingPathComponent(UUID().uuidString)
            root = base.appendingPathComponent("Example", isDirectory: true)
            let home = root.appendingPathComponent(".build")
            let config = home.appendingPathComponent("arch/debug")
            let item = config.appendingPathComponent("Example.build")
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 16384).write(to: item.appendingPathComponent("object"))
            try Data("{}".utf8).write(to: home.appendingPathComponent("workspace-state.json"))
            try Data("{}".utf8).write(to: config.appendingPathComponent("description.json"))
            var keeper = ProjectReadingKeeper(store: ProjectReadingStore(folder: base))
            keeper.use(registration: "synthetic")
            let repo: [String: Any] = ["id": "repo-7", "kind": "git", "displayName": "Example",
                "path": root.path, "gitRemoteIdentity": ["canonicalKey": "github.com/fixture/one"]]
            let rows = ProjectCatalog.parse(try JSONSerialization.data(withJSONObject: ["ok": true, "repos": [repo]]))
            keeper.update(catalog: rows)
            let id = try XCTUnwrap(rows.first?.project.id)
            XCTAssertEqual(keeper.receive(ProjectAnswer(question: try XCTUnwrap(keeper.question).id, reading: [id])), .saved)
            let binding = OrcaWorkspaces.Binding(repoId: "repo-7", projectId: "github:fixture/one", setupId: "here")
            XCTAssertTrue(keeper.confirm(project: id, registration: binding.registrationKey))
            live = .init(registration: "synthetic", folders: keeper.cacheFolders(in: rows))
            reopen()
        }

        func reopen() {
            survey = CacheSurvey(file: .init(url: base.appendingPathComponent("sequence")),
                                 windows: .init(url: base.appendingPathComponent("windows"))) { [unowned self] url in
                wrongDisk && url.lastPathComponent == "Example.build" ? UUID() : disk
            }
            var tools = PhoneCacheDesk.Tools(now: { [unowned self] in time }, activity: .init(
                openFiles: { _ in false }, working: { [unowned self] _ in
                    reads += 1
                    if incomplete { CacheScan.failed() }
                    return busy
                }), ledger: .init(url: base.appendingPathComponent("book")),
                spent: .init(url: base.appendingPathComponent("spent")), mover: { _ in
                    XCTFail("No moves"); throw CocoaError(.fileWriteUnknown)
                })
            tools.survey = survey
            desk = PhoneCacheDesk(tools: tools)
            desk.update(live)
        }

        func scan(_ size: UInt64? = 100_000) -> WorkNotice? {
            time += 900
            survey.sample(volume: disk, capacity: size)
            desk.searchIfNeeded()
            desk.settle()
            return survey.current(at: time)
        }
    }

    func testCargoMarkerFilesAreNotMissingProfileDirectories() throws {
        let f = try Setup()
        let target = f.root.appendingPathComponent("target")
        let profile = target.appendingPathComponent("debug")
        let data = profile.appendingPathComponent("incremental")
        for dir in [data, profile.appendingPathComponent(".fingerprint")] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("Signature: 8a477f597d28d172789f06886806bc55".utf8).write(to: target.appendingPathComponent("CACHEDIR.TAG"))
        try Data("{}".utf8).write(to: target.appendingPathComponent(".rustc_info.json"))
        try Data("binary".utf8).write(to: profile.appendingPathComponent("example"))
        try Data(repeating: 2, count: 8192).write(to: data.appendingPathComponent("object"))
        XCTAssertNil(f.scan())
        let note = try XCTUnwrap(f.scan())
        guard case .buildFiles(2, _, f.desk.cacheOffer?.id) = note.detail else { return XCTFail() }
        XCTAssertEqual(f.reads, 2)
    }

    func testOneClassificationAndOneQuestionAcrossRelaunch() throws {
        let f = try Setup()
        XCTAssertNil(f.scan())
        XCTAssertNotNil(f.desk.cacheOffer)
        f.reopen()
        let evidence = try XCTUnwrap(f.scan())
        guard case let .buildFiles(count, bytes, offer) = evidence.detail else { return XCTFail() }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(evidence.project, ReadableProject.id(path: f.root.path))
        XCTAssertNil(f.survey.current(at: f.time + PhoneCacheDesk.searchPause))
        XCTAssertEqual(bytes, f.desk.cacheOffer?.allocated)
        XCTAssertEqual(try XCTUnwrap(offer), f.desk.cacheOffer?.id)
        XCTAssertEqual(f.scan()?.id, evidence.id)
        XCTAssertEqual(f.reads, 3)
        f.busy = true
        XCTAssertNil(f.scan())
        XCTAssertNil(f.scan())
        f.busy = false
        XCTAssertNil(f.scan())
        XCTAssertNotEqual(try XCTUnwrap(f.scan()).id, evidence.id)
    }

    func testNoJoinAcrossMissingReadIncompleteWalkWrongVolumeUnknownWorkOrRevocation() throws {
        for kind in 0...4 {
            let f = try Setup()
            XCTAssertNil(f.scan())
            switch kind {
            case 0: XCTAssertNil(f.scan(nil))
            case 1: f.incomplete = true; XCTAssertNil(f.scan()); f.incomplete = false
            case 2: f.wrongDisk = true; XCTAssertNil(f.scan()); f.wrongDisk = false
            case 3: f.busy = nil; XCTAssertNil(f.scan()); f.busy = false
            default: f.desk.update(nil)
            }
            f.reopen()
            XCTAssertNil(f.scan(), "gap \(kind)")
            XCTAssertNotNil(f.scan(), "fresh pair \(kind)")
            f.desk.update(nil)
            XCTAssertNil(f.survey.current(at: f.time))
        }
    }
}

extension CacheSurveyTests {
    func testC7BindingExpiresEvenIfTheSameProjectIsAllowedAgain() throws {
        let f = try Setup()
        let project = try XCTUnwrap(f.live.folders.keys.first)
        let job = try XCTUnwrap(f.survey.jobScope(project: project))
        let selected = try XCTUnwrap(f.live.scope(f.root))
        let binding = CacheSurvey.Binding(device: job.deviceID, registration: "alias", grant: job.grant,
            selection: selected.revision, proposal: "p", evidence: "basis", current: 2, sequence: 4)
        XCTAssertNotNil(f.survey.liveRule(scope: selected, binding: binding, checkedAt: f.time))
        f.desk.update(nil)
        XCTAssertNil(f.survey.liveRule(scope: selected, binding: binding, checkedAt: f.time))
        f.desk.update(f.live)
        XCTAssertNil(f.survey.liveRule(scope: selected, binding: binding, checkedAt: f.time))
        XCTAssertNotEqual(f.survey.jobScope(project: project)?.grant, job.grant)
    }
}
