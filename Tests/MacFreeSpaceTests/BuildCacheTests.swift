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
    // Synthetic package checkouts here are taken as able to come back; git's own answer is tested on real repositories.
    private let idle = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true })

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
        // A line the user confirmed about recent activity in the project keeps its build products, and only its own.
        let project = URL(fileURLWithPath: caches[0].project).standardizedFileURL
        let confirmed = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true },
                                      confirmedActivity: { $0.standardizedFileURL == project })
        XCTAssertEqual(status(confirmed), .keep([.confirmedActivity]))
        let elsewhere = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true },
                                      confirmedActivity: { _ in false })
        XCTAssertEqual(status(elsewhere), .ready)
        // The Disk Space window's own check asks what MacLounge set.
        let system = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true },
                                   confirmedActivity: CacheActivity.system.confirmedActivity)
        XCTAssertEqual(status(system), .ready)
        ConfirmedActivity.use { $0.standardizedFileURL == project }
        defer { ConfirmedActivity.use { _ in false } }
        XCTAssertEqual(status(system), .keep([.confirmedActivity]))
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

    /// Links on the way out of the chosen folder, sources that may not come back, results inside and a record that
    /// cannot be written: none moves, and a plain cache still moves and comes back.
    func testLinksUniqueSourcesResultsAndAnUnwritableRecordKeepEverything() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("cache-keep-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let later = Date().addingTimeInterval(3_600)
        let idle = CacheActivity(openFiles: { _ in false }, working: { _ in false })
        func run(_ name: String, _ build: (URL, URL) throws -> Void, ledgerAt: String = "ledger.json")
            throws -> (listed: [CacheCandidate], result: Result<CacheReceipt, ResultCleanup.Held>?, moves: Int, recorded: Int?) {
            let root = base.appendingPathComponent(name), chosen = root.appendingPathComponent("chosen")
            let outside = root.appendingPathComponent("outside")
            try fm.createDirectory(at: chosen, withIntermediateDirectories: true)
            try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            try build(chosen, outside)
            let ledger = CacheLedger(url: root.appendingPathComponent(ledgerAt))
            let spent = SpentApprovals(url: root.appendingPathComponent("spent.json"))
            let rows = BuildCaches.classify(BuildCaches.discover(in: chosen), now: later, activity: idle, record: CacheRecord())
            var moves = 0
            let shelf = root.appendingPathComponent("shelf")
            try fm.createDirectory(at: shelf, withIntermediateDirectories: true)
            let cache = rows.first?.cache
            let result = cache.map {
                CacheCleanup.run(CacheApproval($0, now: later), root: chosen, now: later, activity: idle, ledger: ledger,
                                 spent: spent, free: { _ in 1 }, mover: { u in
                    moves += 1
                    let to = shelf.appendingPathComponent(UUID().uuidString)
                    try fm.moveItem(at: u, to: to)
                    return to
                })
            }
            return (rows, result, moves, (try? ledger.read())?.cleaned.count)
        }
        func put(_ url: URL, _ text: String = "x") throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func cargoTarget(_ at: URL) throws {
            try put(at.appendingPathComponent("target/CACHEDIR.TAG"), "Signature: 8a477f597d28d172789f06886806bc55")
            try put(at.appendingPathComponent("target/.rustc_info.json"), "{}")
        }
        let plist = """
        <plist version="1.0"><dict><key>WorkspacePath</key><string>/synthetic/App.xcodeproj</string></dict></plist>
        """

        // A plain cache moves once, is recorded, and comes back.
        let normal = try run("normal") { c, _ in
            try cargoTarget(c)
            try put(c.appendingPathComponent("target/debug/.fingerprint/id"))
            try put(c.appendingPathComponent("target/debug/incremental/object"))
        }
        XCTAssertEqual(normal.listed.map(\.status), [.ready])
        guard case let .success(receipt)? = normal.result else { return XCTFail("\(String(describing: normal.result))") }
        XCTAssertEqual(normal.moves, 1)
        XCTAssertEqual(normal.recorded, 1)
        XCTAssertEqual(ResultCleanup.restore(receipt.moved).count, 0)

        // A link on the way (Cargo's profile, SwiftPM's out, Xcode's Build) is never listed and nothing moves.
        let cargoLink = try run("cargoLink") { c, out in
            try cargoTarget(c)
            try put(out.appendingPathComponent(".fingerprint/id"))
            try put(out.appendingPathComponent("incremental/object"))
            try fm.createSymbolicLink(at: c.appendingPathComponent("target/debug"), withDestinationURL: out)
        }
        let swiftLink = try run("swiftLink") { c, out in
            try put(c.appendingPathComponent(".build/workspace-state.json"), "{}")
            try put(out.appendingPathComponent("Intermediates.noindex/object"))
            try fm.createSymbolicLink(at: c.appendingPathComponent(".build/out"), withDestinationURL: out)
        }
        let xcodeLink = try run("xcodeLink") { c, out in
            try put(c.appendingPathComponent("info.plist"), plist)
            try put(out.appendingPathComponent("Intermediates.noindex/object"))
            try fm.createSymbolicLink(at: c.appendingPathComponent("Build"), withDestinationURL: out)
        }
        // A mark that is a link to a file outside does not name a cache either.
        let markLink = try run("markLink") { c, out in
            try put(out.appendingPathComponent("CACHEDIR.TAG"), "Signature: 8a477f597d28d172789f06886806bc55")
            try put(c.appendingPathComponent("target/.rustc_info.json"), "{}")
            try fm.createSymbolicLink(at: c.appendingPathComponent("target/CACHEDIR.TAG"),
                                      withDestinationURL: out.appendingPathComponent("CACHEDIR.TAG"))
            try put(c.appendingPathComponent("target/debug/.fingerprint/id"))
            try put(c.appendingPathComponent("target/debug/incremental/object"))
        }
        for (name, r) in [("cargoLink", cargoLink), ("swiftLink", swiftLink), ("xcodeLink", xcodeLink), ("markLink", markLink)] {
            XCTAssertTrue(r.listed.isEmpty, name)
            XCTAssertEqual(r.moves, 0, name)
        }

        // A checkout git cannot vouch for, and a cache with results inside, stay.
        let dirty = try run("dirtyCheckout") { c, _ in
            try put(c.appendingPathComponent(".build/workspace-state.json"), "{}")
            try put(c.appendingPathComponent(".build/checkouts/dep/.git/HEAD"), "ref: refs/heads/main")
            try put(c.appendingPathComponent(".build/checkouts/dep/Sources/Only.swift"), "// untracked work")
        }
        XCTAssertEqual(dirty.listed.map(\.status), [.keep([.uniqueSource])])
        let nested = try run("nestedResult") { c, _ in
            try cargoTarget(c)
            try put(c.appendingPathComponent("target/debug/.fingerprint/id"))
            try put(c.appendingPathComponent("target/debug/incremental/Case.xcresult/Info.plist"))
        }
        XCTAssertEqual(nested.listed.map(\.status), [.keep([.holdsResults])])
        for (name, r) in [("dirty", dirty), ("nested", nested)] {
            guard case .failure(.notReady)? = r.result else { return XCTFail("\(name): \(String(describing: r.result))") }
            XCTAssertEqual(r.moves, 0, name)
        }

        // A record that cannot be written holds the run before anything moves.
        let ledger = try run("ledger", { c, _ in
            try cargoTarget(c)
            try put(c.appendingPathComponent("target/debug/.fingerprint/id"))
            try put(c.appendingPathComponent("target/debug/incremental/object"))
            try put(c.deletingLastPathComponent().appendingPathComponent("file"), "not a folder")
        }, ledgerAt: "file/ledger.json")
        guard case .failure(.unreadable)? = ledger.result else { return XCTFail("\(String(describing: ledger.result))") }
        XCTAssertEqual(ledger.moves, 0)
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("ledger/chosen/target/debug/incremental/object").path))
    }

    /// A record that breaks after the move: the folders go back and the run is not called a success.
    func testARecordThatFailsAfterTheMovePutsTheCacheBack() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("cache-late-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let chosen = root.appendingPathComponent("chosen"), shelf = root.appendingPathComponent("shelf")
        try fm.createDirectory(at: shelf, withIntermediateDirectories: true)
        for (path, text) in [("target/CACHEDIR.TAG", "Signature: 8a477f597d28d172789f06886806bc55"), ("target/.rustc_info.json", "{}"),
                             ("target/debug/.fingerprint/id", "x"), ("target/debug/incremental/object", "x")] {
            let u = chosen.appendingPathComponent(path)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: u)
        }
        let later = Date().addingTimeInterval(3_600)
        let idle = CacheActivity(openFiles: { _ in false }, working: { _ in false })
        let ledger = CacheLedger(url: root.appendingPathComponent("records/ledger.json"))
        let cache = try XCTUnwrap(BuildCaches.discover(in: chosen).first)
        let result = CacheCleanup.run(CacheApproval(cache, now: later), root: chosen, now: later, activity: idle, ledger: ledger,
                                      spent: SpentApprovals(url: root.appendingPathComponent("spent.json")), free: { _ in 1 },
                                      mover: { u in
            // The record's folder turns into a file while the cache moves.
            try fm.removeItem(at: root.appendingPathComponent("records"))
            try Data("x".utf8).write(to: root.appendingPathComponent("records"))
            let to = shelf.appendingPathComponent(u.lastPathComponent)
            try fm.moveItem(at: u, to: to)
            return to
        })
        guard case .failure(.unreadable) = result else { return XCTFail("\(result)") }
        XCTAssertTrue(fm.fileExists(atPath: chosen.appendingPathComponent("target/debug/incremental/object").path))
    }

    /// Real git checkouts: only what a remote branch holds comes back. Untracked or ignored files, changes, a stash,
    /// a local commit and a commit only a local tag names all stay; a clean checkout at a remote commit comes back.
    func testGitDecidesWhetherACheckoutComesBack() throws {
        let fm = FileManager.default
        let repo = fm.temporaryDirectory.appendingPathComponent("checkout-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: repo) }
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        func git(_ args: String...) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", repo.path, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"] + args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, args.joined(separator: " "))
        }
        func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: repo.appendingPathComponent(name)) }
        let check = CacheActivity.gitReproducible
        try git("init", "-q")
        try write("a.swift", "let a = 1\n")
        try write(".gitignore", "local.swift\n")
        try git("add", "a.swift", ".gitignore")
        try git("commit", "-q", "-m", "one")
        XCTAssertEqual(check(repo), false, "no remote holds anything")
        try git("update-ref", "refs/remotes/origin/main", "HEAD")
        XCTAssertEqual(check(repo), true, "clean at a remote commit")

        try write("b.swift", "// mine\n")
        XCTAssertEqual(check(repo), false, "untracked")
        try fm.removeItem(at: repo.appendingPathComponent("b.swift"))
        try write("local.swift", "// hidden by .gitignore\n")
        XCTAssertEqual(check(repo), false, "ignored")
        try fm.removeItem(at: repo.appendingPathComponent("local.swift"))
        try write("a.swift", "let a = 2\n")
        XCTAssertEqual(check(repo), false, "changed")
        try git("stash", "-q")
        XCTAssertEqual(check(repo), false, "kept only in a stash")
        try git("stash", "drop", "-q")
        XCTAssertEqual(check(repo), true, "clean again")

        try write("c.swift", "let c = 3\n")
        try git("add", "c.swift")
        try git("commit", "-q", "-m", "two")
        try git("tag", "vLocal")
        XCTAssertEqual(check(repo), false, "a commit only a local tag names")
        try git("checkout", "-q", "--detach", "HEAD~1")
        XCTAssertEqual(check(repo), false, "HEAD is held, but a local branch and tag name a commit no remote has")
        try git("update-ref", "refs/remotes/origin/main", "vLocal")
        XCTAssertEqual(check(repo), true, "a remote branch holds every commit now")
    }
}

private extension Result {
    var failureValue: Failure? {
        if case let .failure(f) = self { return f }
        return nil
    }

}
