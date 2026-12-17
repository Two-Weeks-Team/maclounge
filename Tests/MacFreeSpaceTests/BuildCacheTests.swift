import Foundation
import XCTest
@testable import MacFreeSpace

/// Build caches in made-up projects laid out as each tool lays them out. Activity is answered by the test, the Trash
/// is a folder of the test's own, and the record and approvals live in the test folder.
final class BuildCacheTests: XCTestCase {
    private var root: URL!
    private var shelf: URL!
    private var ledger: CacheLedger!
    private var spent: SpentApprovals!
    private let later = Date().addingTimeInterval(3_600)
    private let idle = CacheActivity(openFiles: { _ in false }, working: { _ in false })

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("caches-" + UUID().uuidString)
        shelf = root.appendingPathComponent(".shelf")
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        ledger = CacheLedger(url: root.appendingPathComponent(".record/caches.json"))
        spent = SpentApprovals(url: root.appendingPathComponent(".record/spent.json"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func put(_ path: String, _ text: String = "x") throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func cargo() throws {
        try put("rusty/Cargo.toml", "[package]")
        try put("rusty/src/main.rs", "fn main() {}")
        try put("rusty/target/CACHEDIR.TAG", "Signature: 8a477f597d28d172789f06886806bc55\n")
        try put("rusty/target/.rustc_info.json", "{}")
        for part in ["incremental/a/b", "deps/libx.rlib", "build/x/out", ".fingerprint/x"] { try put("rusty/target/debug/" + part) }
        try put("rusty/target/debug/rusty", "binary")
    }

    private func swiftPM() throws {
        try put("swifty/Package.swift", "// swift-tools-version")
        try put("swifty/.build/workspace-state.json", "{}")
        try put("swifty/.build/arm64-apple-macosx/debug/description.json", "{}")
        try put("swifty/.build/arm64-apple-macosx/debug/Tiny.build/main.o")
        try put("swifty/.build/arm64-apple-macosx/debug/index/store")
        try put("swifty/.build/arm64-apple-macosx/debug/ModuleCache/x.pcm")
        try put("swifty/.build/arm64-apple-macosx/debug/Tiny", "binary")
        try put("swifty/.build/checkouts/dep/Package.swift")
    }

    private func xcode() throws {
        try put("Derived/App-abc/info.plist", """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>WorkspacePath</key>\
        <string>/synthetic/App/App.xcodeproj</string></dict></plist>
        """)
        try put("Derived/App-abc/Build/Intermediates.noindex/App.build/x.o")
        try put("Derived/App-abc/Build/Products/Debug/App.app/App", "binary")
        try put("Derived/App-abc/Index.noindex/DataStore/v5/x")
        try put("Derived/App-abc/Logs/Test/Run.xcresult/Info.plist", "result")
        try put("Derived/App-abc/ModuleCache.noindex/x.pcm")
    }

    private func found() -> [String: BuildCache] {
        Dictionary(uniqueKeysWithValues: BuildCaches.discover(in: root).map { ("\($0.tool.rawValue).\($0.part.rawValue)", $0) })
    }

    func testEachToolsCachesAreFoundAndProductsResultsAndSourcesAreNot() throws {
        try cargo(); try swiftPM(); try xcode()
        // Look-alikes without the tool's signature are not caches.
        try put("fake/target/debug/incremental/x")
        try put("fake/.build/debug/index/x")
        let f = found()
        XCTAssertEqual(Set(f.keys), ["cargo.incremental", "cargo.dependencies", "cargo.buildScripts", "swiftPM.intermediates",
                                     "swiftPM.index", "swiftPM.moduleCache", "swiftPM.packageDownloads", "xcode.intermediates",
                                     "xcode.index", "xcode.moduleCache"])
        let listed = f.values.flatMap(\.folders)
        for kept in ["rusty/target/debug/rusty", "rusty/src", "swifty/.build/arm64-apple-macosx/debug/Tiny"] {
            XCTAssertFalse(listed.contains { $0.hasSuffix(kept) }, kept)
        }
        for kept in ["Build/Products", "Logs", ".fingerprint", "fake/"] { XCTAssertFalse(listed.contains { $0.contains(kept) }, kept) }
        XCTAssertEqual(f["xcode.intermediates"]?.project, "/synthetic/App")
        XCTAssertEqual(f["cargo.incremental"].map { URL(fileURLWithPath: $0.home).deletingLastPathComponent().path },
                       f["cargo.incremental"]?.project)
        XCTAssertTrue(f["cargo.incremental"]?.project.hasSuffix("/rusty") == true)
    }

    /// ps pads each name with spaces; a padded build tool is still one.
    func testBuildToolsAreFoundInPaddedProcessLists() {
        let ps = "  101 cargo           \n  202 launchd         \n 303 swift-frontend  \n404 /usr/bin/xcodebuild\n505 cargo-like      \n"
        XCTAssertEqual(CacheActivity.buildToolPIDs(ps), [101, 303, 404])
    }

    func testOpenRecentActiveOrUncheckedCachesStay() throws {
        try cargo()
        let caches = BuildCaches.discover(in: root)
        func status(_ a: CacheActivity, now: Date? = nil) -> CacheCandidate.Status {
            BuildCaches.classify(caches.filter { $0.part == .incremental }, now: now ?? later, activity: a, record: CacheRecord())[0].status
        }
        XCTAssertEqual(status(idle), .ready)
        XCTAssertEqual(status(idle, now: Date()), .keep([.recentlyChanged]))
        XCTAssertEqual(status(CacheActivity(openFiles: { _ in true }, working: { _ in false })), .keep([.openFiles]))
        XCTAssertEqual(status(CacheActivity(openFiles: { _ in nil }, working: { _ in false })), .keep([.unchecked]))
        XCTAssertEqual(status(CacheActivity(openFiles: { _ in false }, working: { _ in true })), .keep([.activeWork]))
        XCTAssertEqual(status(CacheActivity(openFiles: { _ in false }, working: { _ in nil })), .keep([.activeWork]))
    }

    private func mover() -> ResultCleanup.Mover {
        { [shelf] url in
            let to = shelf!.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
    }

    private func attempt(_ a: CacheApproval, activity: CacheActivity? = nil, mover: ResultCleanup.Mover? = nil,
                         free: Int64 = 100) -> Result<CacheReceipt, ResultCleanup.Held> {
        CacheCleanup.run(a, root: root, now: later, activity: activity ?? idle, ledger: ledger, spent: spent,
                         free: { _ in free }, mover: mover ?? self.mover())
    }

    func testAnApprovedCacheMovesWholeOnceAndComesBack() throws {
        try swiftPM()
        let cache = try XCTUnwrap(found()["swiftPM.intermediates"])
        let approval = CacheApproval(cache, now: later)
        let receipt = try attempt(approval).get()
        XCTAssertEqual(receipt.planned, cache.folders)
        XCTAssertEqual(receipt.moved.map(\.original), cache.folders)
        XCTAssertEqual(receipt.measuredChange, 0, "nothing is freed until the Trash is emptied")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("swifty/.build/arm64-apple-macosx/debug/Tiny").path),
                      "the product stays")
        XCTAssertEqual(attempt(approval).failureValue, .gone)
        XCTAssertEqual(ResultCleanup.restore(receipt.moved), [])
        XCTAssertEqual(attempt(approval).failureValue, .alreadyUsed, "one approval moves once")
    }

    func testAnythingChangedOrBusySinceApprovalHolds() throws {
        try cargo()
        let cache = try XCTUnwrap(found()["cargo.incremental"])
        let approval = CacheApproval(cache, now: later)
        XCTAssertEqual(attempt(approval, activity: CacheActivity(openFiles: { _ in false }, working: { _ in true })).failureValue,
                       .notReady([.running]))
        XCTAssertEqual(CacheCleanup.run(approval, root: root, now: later.addingTimeInterval(600), activity: idle, ledger: ledger,
                                        spent: spent, mover: mover()).failureValue, .expired)
        try put("rusty/target/debug/incremental/a/new")
        XCTAssertEqual(attempt(approval).failureValue, .changed)
        // A folder swapped for a link to somewhere else is not the folder approved.
        let fresh = CacheApproval(try XCTUnwrap(found()["cargo.incremental"]), now: later)
        let folder = root.appendingPathComponent("rusty/target/debug/incremental")
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("elsewhere"))
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: root.appendingPathComponent("elsewhere"))
        XCTAssertEqual(attempt(fresh).failureValue, .gone, "a link is not listed as the cache")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("elsewhere/a/b").path))
    }

    func testAPartMovesAllOrNoneWithEachFolderCheckedJustBeforeItMoves() throws {
        try put("Derived/App-abc/info.plist", """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>WorkspacePath</key>\
        <string>/synthetic/App/App.xcodeproj</string></dict></plist>
        """)
        try put("Derived/App-abc/Build/Products/Debug/x")
        try put("Derived/App-abc/SourcePackages/checkouts/a/Package.swift")
        try put("Derived/App-abc/SourcePackages/repositories/a/HEAD")
        let cache = try XCTUnwrap(found()["xcode.packageDownloads"])
        XCTAssertEqual(cache.folders.count, 2)
        var count = 0
        let changing: ResultCleanup.Mover = { [shelf, root] url in
            count += 1
            let to = shelf!.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            if count == 1 { try Data("y".utf8).write(to: root!.appendingPathComponent("Derived/App-abc/SourcePackages/repositories/a/HEAD")) }
            return to
        }
        XCTAssertEqual(attempt(CacheApproval(cache, now: later), mover: changing).failureValue, .changed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.folders[0]), "the first one came back")
    }

    /// A cache the tool made again after it was moved is shown as regenerated, and the record counts each folder once.
    func testARegeneratedCacheIsNotCountedAgain() throws {
        try cargo()
        let cache = try XCTUnwrap(found()["cargo.dependencies"])
        _ = try attempt(CacheApproval(cache, now: later)).get()
        try put("rusty/target/debug/deps/libx.rlib", "made again")
        let again = try XCTUnwrap(found()["cargo.dependencies"])
        let record = try ledger.read()
        XCTAssertTrue(BuildCaches.classify([again], now: later, activity: idle, record: record)[0].regenerated)
        let second = try attempt(CacheApproval(again, now: later)).get()
        XCTAssertTrue(second.regenerated)
        let after = try ledger.read()
        XCTAssertEqual(after.cleaned.count, 2)
        XCTAssertEqual(after.countedOnce, cache.allocated, "the folder made again is not counted twice")
    }

    /// What real tools left in a throwaway project: cargo build and swift build output, read only.
    func testRealToolOutputIsRecognised() throws {
        guard let sample = ProcessInfo.processInfo.environment["MACLOUNGE_CACHE_SAMPLES"] else {
            throw XCTSkip("set MACLOUNGE_CACHE_SAMPLES to a folder with a cargo crate and a swift package built in it")
        }
        let caches = BuildCaches.discover(in: URL(fileURLWithPath: sample))
        let kinds = Set(caches.map { "\($0.tool.rawValue).\($0.part.rawValue)" })
        XCTAssertTrue(kinds.isSuperset(of: ["cargo.incremental", "cargo.dependencies", "cargo.buildScripts", "swiftPM.intermediates",
                                            "swiftPM.moduleCache"]), "\(kinds)")
        let folders = caches.flatMap(\.folders)
        XCTAssertFalse(folders.contains { $0.contains("/Products") || $0.hasSuffix("/debug") || $0.contains("/src") }, "\(folders)")
        for c in caches { print("cache", c.tool, c.part, c.allocated, c.folders.map { URL(fileURLWithPath: $0).lastPathComponent }) }
        // The real open-file and build-tool checks on a copy, then a move to this test's own Trash and back.
        let copy = root.appendingPathComponent("copy")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: sample), to: copy)
        let found = BuildCaches.discover(in: copy)
        let rows = BuildCaches.classify(found, now: later, activity: .system, record: CacheRecord())
        for r in rows { print("real check", r.cache.tool, r.cache.part, r.status) }
        XCTAssertTrue(rows.allSatisfy { $0.status == .ready }, "nothing is open in or building the copy")
        // A file held open in one of them keeps it.
        let held = try XCTUnwrap(found.first { $0.tool == .cargo && $0.part == .dependencies })
        let inside = try XCTUnwrap(FileManager.default.enumerator(atPath: held.folders[0])?.nextObject() as? String)
        let tail = Process()
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-f", held.folders[0] + "/" + inside]
        tail.standardOutput = FileHandle.nullDevice
        try tail.run()
        defer { tail.terminate() }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(BuildCaches.classify([held], now: later, activity: .system, record: CacheRecord())[0].status,
                       .keep([.openFiles]))
        tail.terminate()
        tail.waitUntilExit()
        // A real cargo build working in a crate keeps its caches while it runs. Built once to completion, then again
        // with its build script told to wait 40 seconds.
        let busy = root.appendingPathComponent("busy")
        try FileManager.default.createDirectory(at: busy.appendingPathComponent("src"), withIntermediateDirectories: true)
        try Data("[package]\nname = \"busy_fixture\"\nversion = \"0.1.0\"\nedition = \"2021\"\n".utf8)
            .write(to: busy.appendingPathComponent("Cargo.toml"))
        try Data("fn main() {}\n".utf8).write(to: busy.appendingPathComponent("src/main.rs"))
        try Data("""
        fn main() {
            println!("cargo:rerun-if-env-changed=BUSY_SECONDS");
            let s: u64 = std::env::var("BUSY_SECONDS").ok().and_then(|v| v.parse().ok()).unwrap_or(0);
            if s > 0 { std::fs::write("active", "1").unwrap(); }
            std::thread::sleep(std::time::Duration::from_secs(s));
        }
        """.utf8).write(to: busy.appendingPathComponent("build.rs"))
        func build(_ seconds: Int) -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["BUSY_SECONDS=\(seconds)", "cargo", "build", "--offline", "--quiet"]
            p.currentDirectoryURL = busy
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            return p
        }
        let first = build(0)
        try first.run()
        first.waitUntilExit()
        XCTAssertEqual(first.terminationStatus, 0)
        XCTAssertEqual(CacheActivity.system.working(busy), false, "before the build")
        let cargo = build(40)
        try cargo.run()
        var waited = 0
        while !FileManager.default.fileExists(atPath: busy.appendingPathComponent("active").path) && cargo.isRunning && waited < 1_200 {
            Thread.sleep(forTimeInterval: 0.05); waited += 1
        }
        XCTAssertTrue(cargo.isRunning, "the build script is running")
        let during = BuildCaches.classify(BuildCaches.discover(in: busy), now: later, activity: .system, record: CacheRecord())
        XCTAssertFalse(during.isEmpty)
        XCTAssertTrue(during.allSatisfy { if case let .keep(why) = $0.status { return why.contains(.activeWork) }; return false },
                      "\(during.map(\.status))")
        XCTAssertTrue(cargo.isRunning, "still building when it was checked")
        cargo.waitUntilExit()
        XCTAssertEqual(cargo.terminationStatus, 0)
        XCTAssertEqual(CacheActivity.system.working(busy), false, "after the build")
        let cache = try XCTUnwrap(found.first { $0.tool == .cargo && $0.part == .incremental })
        let receipt = try CacheCleanup.run(CacheApproval(cache, now: later), root: copy, now: later, activity: .system,
                                           ledger: ledger, spent: spent, mover: mover()).get()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.folders[0]))
        XCTAssertEqual(ResultCleanup.restore(receipt.moved), [])
        XCTAssertEqual(BuildCaches.discover(in: copy).first { $0.id == cache.id }?.items.map(\.fingerprint), cache.items.map(\.fingerprint))
    }
}

private extension Result {
    var failureValue: Failure? {
        if case let .failure(f) = self { return f }
        return nil
    }
}
