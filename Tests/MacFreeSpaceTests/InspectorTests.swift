import XCTest
import CryptoKit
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
    func testEstimateScopeAndFileCountsFollowLanguageAndMode() throws {
        let name = "DiskSpaceTests-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let model = Inspector(preferences: preferences)
        let view = ContentView(model: model)
        XCTAssertNil(view.estimateScope)
        XCTAssertEqual(view.fileCount(0), "0 files")
        XCTAssertEqual(view.fileCount(1), "1 file")
        XCTAssertEqual(view.fileCount(2), "2 files")
        for korean in [false, true] {
            model.korean = korean
            model.contentInspection = .documents
            let docs = try XCTUnwrap(view.estimateScope)
            for token in ["30", "16\u{00A0}MiB", ".git", korean ? "보호" : "protected", ".md", ".rst", ".py", ".js", ".jsx", ".ts", ".tsx", ".css",
                          korean ? "하위 폴더" : "subfolders"] {
                XCTAssertTrue(docs.contains(token), token)
            }
            XCTAssertFalse(docs.contains(".log"))
            model.contentInspection = .logs
            let logs = try XCTUnwrap(view.estimateScope)
            for token in ["90", "16\u{00A0}MiB", ".git", korean ? "보호" : "protected", ".log", korean ? "바로 아래" : "directly in"] {
                XCTAssertTrue(logs.contains(token), token)
            }
            XCTAssertFalse(logs.contains(".md"))
            model.contentInspection = .duplicates
            XCTAssertNil(view.estimateScope)
        }
        XCTAssertEqual(view.fileCount(1), "파일 1개")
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
    func testInternalPresetSkipsMediaCachesButCountsOtherCaches() throws {
        let home = try makeFolder()
        let directories = ["com.apple.Music", "com.apple.iTunesCloud", "com.apple.itunescloudd",
                           "com.apple.AMPLibraryAgent", "com.apple.AppleMediaServicesUI", "com.apple.TV",
                           "com.apple.iTunes", "com.apple.itunes.swinfo", "com.apple.AMPDevicesAgent",
                           "com.apple.applemediaservices", "com.apple.dt.Xcode", "org.example.Music"]
        for name in directories {
            let folder = home.appendingPathComponent("Library/Caches").appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: folder.appendingPathComponent("sample"))
        }
        let runtime = try XCTUnwrap(Inspector.runtimes.compactMap(InspectionRuntime.init).first)
        let engine = try XCTUnwrap(Inspector().engine)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: runtime.path)
        task.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        task.arguments = ["-I", "-S", "-B", "-c", """
            import sys
            sys.path.insert(0, sys.argv[1])
            from pathlib import Path
            import disk_audit
            root = Path(sys.argv[2])
            assert root == Path.home()
            assert disk_audit.is_media_cache("/private/var/folders/ab/account/C", "com.apple.Music")
            assert disk_audit.is_media_cache("/System/Volumes/Data/private/var/folders/ab/account/C", "com.apple.tv")
            assert not disk_audit.is_media_cache("/private/var/folders/ab/account/T", "com.apple.Music")
            assert not disk_audit.is_media_cache("/private/var/folders/ab/account/C", "com.apple.dt.Xcode")
            assert disk_audit.scan(root)["totals"]["files"] == 12
            disk_audit.PROGRESS_INTERVAL = 1
            updates = []
            result = disk_audit.scan(root, skip_private=True, progress=updates.append)
            assert updates == [1, 2], updates
            assert result["totals"]["files"] == 2, result["totals"]
            assert result["skipped"] == {"privateFolder": 10}, result["skipped"]
            def disconnected(count):
                raise BrokenPipeError(32, "Progress reader closed")
            retried = disk_audit.scan(root, skip_private=True, progress=disconnected)
            assert retried["totals"] == result["totals"]
            assert retried["skipped"] == result["skipped"], retried["skipped"]
            """, engine.path, home.path]
        try task.run()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
    }

    @MainActor
    func testContentScanRejectsAReplacementAtTheSamePath() async throws {
        let root = try makeFolder()
        let selected = root.appendingPathComponent("chosen", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: selected, withIntermediateDirectories: false)
        let model = Inspector()
        model.target(selected)
        model.contentInspection = .duplicates
        try fm.moveItem(at: selected, to: root.appendingPathComponent("previous"))
        try fm.createDirectory(at: selected, withIntermediateDirectories: false)
        model.scan()
        for _ in 0..<500 where model.running { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(model.running)
        XCTAssertNotNil(model.error)
        XCTAssertNil(model.report)
        XCTAssertNil(model.liveData)
        model.target(selected)
        model.contentInspection = .duplicates
        let report = try await scan(model)
        XCTAssertEqual(report.files, 0)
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
            XCTAssertTrue(report.incomplete)
            XCTAssertEqual(report.analysisSkipped, mode == .logs ? 2 : 1)
            XCTAssertEqual(report.projectedFree, report.free)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 3)
        for name in ["one.md", "two.md", "old.log"] {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), data)
        }
    }

    @MainActor
    func testOnlyLocallyManagedRuntimesAreProbed() throws {
        let runtime = try XCTUnwrap(Inspector.runtimes.compactMap(InspectionRuntime.init).first)
        XCTAssertEqual(InspectionRuntime(runtime.path), runtime)
        XCTAssertTrue(InspectionRuntime.managed(owner: getuid(), group: 80, mode: 0o775))
        XCTAssertTrue(InspectionRuntime.managed(owner: 0, group: 0, mode: 0o755))
        XCTAssertFalse(InspectionRuntime.managed(owner: getuid() + 1, group: 80, mode: 0o755))
        XCTAssertFalse(InspectionRuntime.managed(owner: getuid(), group: 20, mode: 0o775))
        XCTAssertFalse(InspectionRuntime.managed(owner: getuid(), group: 80, mode: 0o777))
        let root = try makeFolder()
        let fake = root.appendingPathComponent("python3.14")
        try Data("#!/bin/sh\nexit 0".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        XCTAssertNil(InspectionRuntime(fake.path))
    }

    @MainActor
    func testIncompatibleInterpreterFallsBackBeforeReadingFolder() async throws {
        let model = Inspector(runtimePaths: ["/usr/bin/false"] + Inspector.runtimes)
        model.target(try makeFolder())
        let report = try await scan(model)
        XCTAssertEqual(report.files, 0)
    }

    @MainActor
    func testMissingRuntimeStillAllowsSample() throws {
        let model = Inspector(runtimePaths: [])
        model.target(try makeFolder())
        model.scan()
        XCTAssertEqual(model.error, model.t("실시간 검사에는 Python 3.14가 필요합니다.", "Live inspections need Python 3.14."))
        XCTAssertTrue(model.needsPythonSetup)
        XCTAssertFalse(model.running)
        model.showExample()
        XCTAssertFalse(model.needsPythonSetup)
        XCTAssertNil(model.error)
        XCTAssertNotNil(model.report)
        XCTAssertNil(model.liveData)
        XCTAssertNil(model.copies(at: 0))
    }

    @MainActor
    func testSetupRetriesSameComparisonAfterPythonBecomesAvailable() async throws {
        let name = "DiskSpaceTests-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        let candidate = try makeFolder().appendingPathComponent("python3.14")
        let model = Inspector(runtimePaths: [candidate.path], preferences: prefs)
        let folder = try makeFolder()
        for file in ["a.txt", "b.txt"] {
            try Data("identical text".utf8).write(to: folder.appendingPathComponent(file))
        }
        model.target(folder)
        model.contentInspection = .duplicates
        model.scan()
        XCTAssertTrue(model.needsPythonSetup)
        XCTAssertTrue(model.error?.contains("Python 3.14") == true)
        let english = model.error
        model.korean = true
        XCTAssertNotEqual(english, model.error)
        XCTAssertEqual(model.folder, folder)
        XCTAssertNil(model.liveData)
        let runtime = try XCTUnwrap(Inspector.runtimes.compactMap(InspectionRuntime.init).first)
        try FileManager.default.createSymbolicLink(atPath: candidate.path, withDestinationPath: runtime.path)
        let result = try await scan(model)
        XCTAssertEqual(result.duplicates?.extraCopies, 1)
        XCTAssertFalse(model.needsPythonSetup)
        XCTAssertNil(model.error)
    }

    @MainActor
    func testExecutableOutsideTrustedLocationsOffersSetupUntilChangingFolders() async throws {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: "/usr/bin/false"))
        let model = Inspector(runtimePaths: ["/usr/bin/false"])
        model.target(try makeFolder())
        model.scan()
        for _ in 0..<100 where model.running { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertFalse(model.running)
        XCTAssertTrue(model.needsPythonSetup)
        XCTAssertTrue(model.error?.contains(model.korean ? "권한" : "permissions") == true)
        XCTAssertNil(model.report)
        model.target(try makeFolder())
        XCTAssertFalse(model.needsPythonSetup)
        XCTAssertNil(model.error)
    }

    @MainActor
    func testBrokenEngineDoesNotSuggestInstallingPython() throws {
        let runtime = try XCTUnwrap(Inspector.runtimes.compactMap(InspectionRuntime.init).first)
        let engine = try XCTUnwrap(Inspector().engine)
        let folder = try makeFolder()
        for (module, arguments, expected) in [("developer_audit", ["--developer"], 25),
                                              ("duplicates", ["--duplicates"], 25),
                                              ("archive_review", ["--archive", "logs"], 25),
                                              ("compression", ["--archive", "logs"], 22)] {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: runtime.path)
            task.environment = ["PATH": "/usr/bin:/bin"]
            task.arguments = ["-I", "-S", "-B", "-c", """
                import sys
                sys.path.insert(0, sys.argv.pop(1))
                blocked = sys.argv.pop(1)
                if blocked == "archive_review":
                    # Reach the bundled module import even on a Python build without zstd.
                    # The blocked import must exit before any compression is attempted.
                    import types
                    sys.modules["compression"] = types.SimpleNamespace(zstd=object())
                sys.modules[blocked] = None
                import report
                report.main(live_window=True)
                """, engine.path, module, folder.path] + arguments
            try task.run()
            task.waitUntilExit()
            XCTAssertEqual(task.terminationStatus, Int32(expected), module)
        }
    }

    @MainActor
    func testCompressionUnavailableStillAllowsMetadataInspection() async throws {
        let runtime = try XCTUnwrap(Inspector.runtimes.compactMap(InspectionRuntime.init).first)
        let model = Inspector(runtimePaths: [runtime.path], probe: { _, compression in
            compression ? .missingCompression : .supported
        })
        model.target(try makeFolder())
        model.contentInspection = .logs
        model.scan()
        for _ in 0..<100 where model.running { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertFalse(model.running)
        XCTAssertTrue(model.needsPythonSetup)
        XCTAssertTrue(model.error?.contains(model.korean ? "압축" : "compression") == true)
        model.contentInspection = .off
        XCTAssertFalse(model.needsPythonSetup)
        XCTAssertNil(model.error)
        let report = try await scan(model)
        XCTAssertEqual(report.files, 0)
    }

    func testPanelMayFinishApplyingPermissionsAfterSelection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let keep = root.appendingPathComponent("keep.txt")
        let copy = root.appendingPathComponent("copy.txt")
        for url in [keep, copy] { try Data("abc".utf8).write(to: url) }
        var calls = 0
        let pair = try DuplicatePair.afterSelection {
            calls += 1
            if calls == 1 { throw DuplicateReviewError.attributesPending }
            return try DuplicatePair.inspect(keeper: keep, discard: copy, root: root)
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(pair.bytes, 3)
        calls = 0
        XCTAssertThrowsError(try DuplicatePair.afterSelection {
            calls += 1
            throw DuplicateReviewError.attributesPending
        })
        XCTAssertEqual(calls, 3)
        calls = 0
        XCTAssertThrowsError(try DuplicatePair.afterSelection {
            calls += 1
            throw DuplicateReviewError.mismatch
        })
        XCTAssertEqual(calls, 1)
    }

    func testMissingKeeperStopsTrashAndReturnsStagedCopy() throws {
        let root = try makeFolder()
        let source = root.appendingPathComponent("copy.txt")
        let bytes = Data("fixture".utf8)
        try bytes.write(to: source)
        var info = stat()
        XCTAssertEqual(lstat(source.path, &info), 0)
        var checked = false
        XCTAssertThrowsError(try TrashMove.perform(source, volume: info.st_dev, inode: info.st_ino,
            size: info.st_size, changed: info.st_ctimespec, digest: Data(SHA256.hash(data: bytes)),
            keeperIntact: {
                checked = true
                XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
                return false
            }, mover: { url in XCTFail("moved despite missing keeper"); return url }))
        XCTAssertTrue(checked)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["copy.txt"])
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

    func testReplacingAConfirmedFileAtMoveTimeCannotReportSuccess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let keep = root.appendingPathComponent("keep.txt")
        let copy = root.appendingPathComponent("copy.txt")
        let trash = root.appendingPathComponent("trash.txt")
        let bytes = Data("confirmed".utf8)
        for file in [keep, copy] { try bytes.write(to: file) }
        let pair = try DuplicatePair.inspect(keeper: keep, discard: copy, root: root)
        XCTAssertThrowsError(try pair.moveToTrash(confirmed: true) { source in
            XCTAssertNotEqual(source, copy)
            try Data("replacement".utf8).write(to: copy, options: .atomic)
            try FileManager.default.moveItem(at: source, to: trash)
            return trash
        })
        XCTAssertEqual(try Data(contentsOf: keep), bytes)
        XCTAssertEqual(try Data(contentsOf: copy), Data("replacement".utf8))
        XCTAssertEqual(try Data(contentsOf: trash), bytes)
    }

    func testVerifiedMoveIsReportedEvenWhenASaveRecreatesTheSource() throws {
        let root = try makeFolder()
        let source = root.appendingPathComponent("source")
        let trash = root.appendingPathComponent("trash")
        let bytes = Data("original".utf8)
        try bytes.write(to: source)
        var info = stat()
        XCTAssertEqual(lstat(source.path, &info), 0)
        var notified: [URL] = []
        XCTAssertThrowsError(try TrashMove.perform(source, volume: info.st_dev, inode: info.st_ino,
            size: info.st_size, changed: info.st_ctimespec, digest: Data(SHA256.hash(data: bytes)),
            keeperIntact: { true }, didMove: { notified.append($0) }, mover: { url in
                try FileManager.default.moveItem(at: url, to: trash)
                try Data("new".utf8).write(to: source)
                return trash
            }))
        XCTAssertEqual(notified, [trash])
        XCTAssertEqual(try Data(contentsOf: source), Data("new".utf8))
    }

    func testChangedTrashItemIsNotRestoredOrReportedAsSuccess() throws {
        let root = try makeFolder()
        let source = root.appendingPathComponent("source")
        let trash = root.appendingPathComponent("trash")
        let bytes = Data("original".utf8)
        try bytes.write(to: source)
        var info = stat()
        XCTAssertEqual(lstat(source.path, &info), 0)
        XCTAssertThrowsError(try TrashMove.perform(source, volume: info.st_dev, inode: info.st_ino,
                                                   size: info.st_size, changed: info.st_ctimespec,
                                                   digest: Data(SHA256.hash(data: bytes)), keeperIntact: { true },
                                                   didMove: { _ in XCTFail("Unverified move") }) { url in
            try FileManager.default.moveItem(at: url, to: trash)
            try Data("unrelated".utf8).write(to: trash, options: .atomic)
            return trash
        })
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: trash), Data("unrelated".utf8))
    }

    @MainActor
    func testDeveloperInspectionSkipsProtectedSubtrees() async throws {
        let root = try makeFolder()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("secrets/.git"),
                                               withIntermediateDirectories: true)
        let model = Inspector()
        model.target(root)
        model.inspectDeveloper = true
        let report = try await scan(model)
        XCTAssertEqual(report.developer?.git.count, 0)
        XCTAssertTrue(report.incomplete)
    }

    @MainActor
    func testImportedReportsRejectUnsafeAdviceAndUnboundedLists() throws {
        let model = Inspector()
        model.showExample()
        let sample = try XCTUnwrap(model.engine?.appendingPathComponent("example.json"))
        XCTAssertEqual(try Report.snapshot(at: sample).free, model.report?.free)
        let root = try makeFolder()
        let link = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sample)
        XCTAssertThrowsError(try Report.snapshot(at: link))
        let large = root.appendingPathComponent("large.json")
        try Data(repeating: 32, count: Report.snapshotLimit + 1).write(to: large)
        XCTAssertThrowsError(try Report.snapshot(at: large))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: sample))
        var report = try XCTUnwrap(json as? [String: Any])
        let groups = try XCTUnwrap(report["groups"] as? [[String: Any]])
        var changed = groups
        let i = try XCTUnwrap(changed.firstIndex { $0["id"] as? String == "backups" })
        changed[i]["decision"] = "review"
        report["groups"] = changed
        XCTAssertThrowsError(try Report.read(JSONSerialization.data(withJSONObject: report)))
        report["groups"] = groups
        report["conditionalBytes"] = Int64.max / 2
        XCTAssertThrowsError(try Report.read(JSONSerialization.data(withJSONObject: report)))
        report["conditionalBytes"] = 0
        report["duplicates"] = ["hashed": 0, "extraCopies": 1, "extraLogical": 1,
                                "reclaimable": 0, "selected": 0, "matches": [["copies": 2, "size": 1]]] as [String: Any]
        XCTAssertThrowsError(try Report.read(JSONSerialization.data(withJSONObject: report)))
        report["duplicates"] = ["hashed": 1, "extraCopies": 1, "extraLogical": 1, "reclaimable": 0, "selected": 0]
        XCTAssertThrowsError(try Report.read(JSONSerialization.data(withJSONObject: report)))
        report["duplicates"] = ["hashed": 2, "extraCopies": 1, "extraLogical": 10, "reclaimable": 0, "selected": 0]
        XCTAssertThrowsError(try Report.read(JSONSerialization.data(withJSONObject: report)))
        report.removeValue(forKey: "duplicates")
        report["partial"] = false
        report["skipped"] = 1
        report["exclusions"] = ["errno13": 1]
        XCTAssertTrue(try Report.read(JSONSerialization.data(withJSONObject: report)).incomplete)
        report["groups"] = groups + (0..<300).map {
            ["id": "extra-\($0)", "files": 0, "private": 0, "decision": "hold", "reason": "unknown"] as [String: Any]
        }
        XCTAssertThrowsError(try Report.read(JSONSerialization.data(withJSONObject: report)))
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

    func testBuildCleanupMovesOnlyOlderMatchingCopyToTrash() throws {
        let fm = FileManager.default
        let root = try makeFolder()
        let older = root.appendingPathComponent("disk-space-checks.abcdef/contract")
        let newer = root.appendingPathComponent("disk-space-checks.123456/contract")
        let bytes = Data([0xcf, 0xfa, 0xed, 0xfe]) + Data("contract/ContractTests.swift".utf8) + Data(count: 150_000)
        for url in [older, newer] {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            try bytes.write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: older.path)
        let copy = try XCTUnwrap(BuildCopy.scan(in: root).first)
        let mockTrash = root.appendingPathComponent("trash")
        let receipt = try copy.execute { url in
            XCTAssertNotEqual(url.path, older.path)
            XCTAssertEqual(url.lastPathComponent, older.lastPathComponent)
            try fm.moveItem(at: url, to: mockTrash)
            return mockTrash
        }
        XCTAssertEqual(receipt, mockTrash)
        XCTAssertEqual(try Data(contentsOf: mockTrash), bytes)
        XCTAssertEqual(try Data(contentsOf: newer), bytes)
        XCTAssertFalse(fm.fileExists(atPath: older.path))
    }
}
