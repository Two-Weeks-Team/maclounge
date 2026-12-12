import XCTest
@testable import MacFreeSpace

final class InspectorTests: XCTestCase {
    private func makeFolder() throws -> URL {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("disk test 한글 \(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try fm.removeItem(at: root) }
        return root
    }

    @MainActor
    func testEnglishDefaultAndExplicitLanguageChoice() throws {
        let name = "DiskSpaceTests-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = Inspector(preferences: preferences)
        XCTAssertFalse(model.korean)
        model.korean = true
        XCTAssertTrue(Inspector(preferences: preferences).korean)
        model.korean = false
        XCTAssertFalse(Inspector(preferences: preferences).korean)
    }

    @MainActor
    func testPackagedSampleIsSeparateFromLiveInspection() throws {
        let model = Inspector()
        model.showExample()
        XCTAssertNotNil(model.report)
        XCTAssertTrue(model.fixture)
        XCTAssertNil(model.folder)
        model.target(try makeFolder())
        XCTAssertNil(model.report)
        XCTAssertFalse(model.fixture)
        XCTAssertEqual(model.contentInspection, .off)
        XCTAssertFalse(model.inspectDeveloper)
    }

    @MainActor
    private func scan(_ model: Inspector) async throws -> Report {
        model.scan()
        for _ in 0..<500 where model.running {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        defer { model.cancel() }
        return try XCTUnwrap(model.report, model.error ?? "No inspection result")
    }

    @MainActor
    func testLiveInspectionIncludesOnlyRequestedAnalyses() async throws {
        let folder = try makeFolder()
        let data = Data(repeating: 65, count: 64 * 1024)
        for name in ["one.md", "two.md", "old.log"] {
            let file = folder.appendingPathComponent(name)
            try data.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: file.path)
        }
        let model = Inspector()
        model.target(folder)
        let basic = try await scan(model)
        XCTAssertEqual(basic.files, 3)
        XCTAssertNil(basic.duplicates)
        XCTAssertNil(basic.archive)
        XCTAssertNil(basic.developer)
        model.contentInspection = .duplicates
        XCTAssertNil(model.report)
        model.inspectDeveloper = true
        let compared = try await scan(model)
        XCTAssertEqual(compared.duplicates?.extraCopies, 2)
        XCTAssertEqual(compared.duplicates?.reclaimable, 0)
        XCTAssertNotNil(compared.developer)
        let files = try XCTUnwrap(model.copies(at: 0))
        XCTAssertEqual(Set(files.map(\.lastPathComponent)), ["one.md", "two.md", "old.log"])
        let saved = try XCTUnwrap(model.liveData)
        XCTAssertEqual(try Report.read(saved).duplicates?.extraCopies, 2)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("one.md"))
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains(folder.lastPathComponent))
        for mode in [ContentInspection.documents, .logs] {
            model.contentInspection = mode
            XCTAssertNil(model.liveData)
            XCTAssertNil(model.copies(at: 0))
            let report = try await scan(model)
            XCTAssertNil(report.duplicates)
            XCTAssertEqual(report.archive?.eligibleToReplace, false)
            XCTAssertEqual(report.archive?.measurements["files"], mode == .logs ? 1 : 2)
            XCTAssertEqual(report.projectedFree, report.free)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 3)
        for name in ["one.md", "two.md", "old.log"] {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), data)
        }
    }

    @MainActor
    func testMissingRuntimeStillAllowsSample() throws {
        let model = Inspector(runtimePaths: [])
        model.target(try makeFolder())
        model.scan()
        XCTAssertTrue(model.error?.contains("Python 3.14") == true)
        XCTAssertFalse(model.running)
        model.showExample()
        XCTAssertNotNil(model.report)
        XCTAssertNil(model.liveData)
        XCTAssertNil(model.copies(at: 0))
    }

    func testReviewCannotMoveUnconfirmedOrChangedFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let keep = root.appendingPathComponent("keep.txt")
        let other = root.appendingPathComponent("copy.txt")
        let bytes = Data("inspection".utf8)
        for item in [keep, other] { try bytes.write(to: item) }
        let pair = try DuplicatePair.inspect(keeper: keep, discard: other, root: root)
        func move(_ url: URL) -> URL { XCTFail("Unexpected Trash operation"); return url }
        XCTAssertThrowsError(try pair.moveToTrash(confirmed: false, mover: move))
        try Data("different".utf8).write(to: other)
        XCTAssertThrowsError(try pair.moveToTrash(confirmed: true, mover: move))
        XCTAssertEqual(try Data(contentsOf: keep), bytes)
        XCTAssertEqual(try Data(contentsOf: other), Data("different".utf8))
    }

    @MainActor
    func testCancellationCannotReplaceNewSelection() async throws {
        let model = Inspector()
        model.target(try makeFolder())
        model.scan()
        XCTAssertTrue(model.running)
        model.cancel()
        XCTAssertFalse(model.running)
        XCTAssertNil(model.report)
        model.showExample()
        let generation = model.generation
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(model.fixture)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.generation, generation)
        XCTAssertNotNil(model.report)
    }

    func testUsageCheckRejectsOpenFilesAndAmbiguousWarnings() {
        let warning = """
        lsof: WARNING: can't stat() apfs file system /private/var/run/com.apple.security.cryptexd/mnt/iOS_23A343
              Output information may be incomplete.
              assuming "dev=1000029" from mount table

        """
        func clear(_ text: String, volume: dev_t = 0x1000005) -> Bool {
            BuildCopy.noOpenFiles(Data(text.utf8), volume: volume)
        }
        XCTAssertTrue(clear(""))
        XCTAssertTrue(clear(warning + warning))
        XCTAssertFalse(clear(warning, volume: 0x1000029))
        XCTAssertFalse(clear(warning + "p3456\n"))
        XCTAssertFalse(clear("permission denied\n"))
        XCTAssertFalse(clear(warning.replacingOccurrences(of: "cryptexd", with: "other")))
    }
}
