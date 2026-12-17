import Darwin
import Foundation
import MacLoungeKit
import XCTest
@testable import MacLoungeHost

/// The move keeps everything about the file, stays inside the approved folder, never replaces or removes
/// a file it did not choose, and leaves a record a restarted app can answer from.
@MainActor
final class MoveIntegrityTests: XCTestCase {
    let manager = FileManager.default
    private var root: URL!

    override func setUp() async throws {
        root = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("MacLoungeMove-" + UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() async throws {
        if let root, let items = try? manager.subpathsOfDirectory(atPath: root.path) {
            for item in items { _ = chflags(root.appendingPathComponent(item).path, 0) }
        }
        try? manager.removeItem(at: root)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func attribute(_ name: String, of url: URL) -> Data? {
        let length = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard length >= 0 else { return nil }
        var value = [UInt8](repeating: 0, count: length)
        guard getxattr(url.path, name, &value, length, 0, XATTR_NOFOLLOW) == length else { return nil }
        return Data(value)
    }

    private func setAttribute(_ name: String, _ value: Data, on url: URL) {
        let result = value.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
        XCTAssertEqual(result, 0)
    }

    private func info(_ url: URL) -> stat {
        var result = stat()
        XCTAssertEqual(lstat(url.path, &result), 0)
        return result
    }

    private func move(_ source: URL, to disk: URL, volume: StorageVolume? = nil, tag: String = "testtag1",
                      record: (MovePhase, MoveProgress) -> Bool = { _, _ in true }) throws -> MoveResult {
        FileMove.move(source, identity: try XCTUnwrap(FileIdentity(source)), into: disk, volume: volume,
                      draft: ".\(source.lastPathComponent).\(tag).maclounge-partial", tag: tag, record: record)
    }

    private func hidden(in disk: URL) -> [String] {
        let moved = disk.appendingPathComponent(StorageDestination.folderName)
        return ((try? manager.contentsOfDirectory(atPath: moved.path)) ?? []).filter { $0.hasPrefix(".") }
    }

    // MARK: Metadata (from the manager review's failing checks)

    func testKeepsFileMetadataAfterMove() throws {
        let source = root.appendingPathComponent("note.bin")
        let approved = try folder("approved")
        try Data([11, 22, 33]).write(to: source)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: source.path)
        setAttribute("org.maclounge.integrity-review", Data("dummy metadata".utf8), on: source)
        let outcome = StorageAssistant.moveFile(source, identity: try XCTUnwrap(FileIdentity(source)),
                                                to: approved, freeOnDestination: nil)
        let destination = approved.appendingPathComponent("MacLounge Moved/note.bin")
        XCTAssertEqual(outcome, .moved)
        XCTAssertEqual(try Data(contentsOf: destination), Data([11, 22, 33]))
        XCTAssertFalse(manager.fileExists(atPath: source.path))
        XCTAssertEqual(attribute("org.maclounge.integrity-review", of: destination), Data("dummy metadata".utf8))
        XCTAssertEqual(try manager.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int, 0o700)
    }

    func testRejectsRedirectedMoveFolder() throws {
        let source = root.appendingPathComponent("guide.bin")
        let approved = try folder("approved")
        let unrelated = try folder("unrelated")
        try Data([44, 55, 66]).write(to: source)
        try manager.createSymbolicLink(at: approved.appendingPathComponent("MacLounge Moved"), withDestinationURL: unrelated)
        let outcome = StorageAssistant.moveFile(source, identity: try XCTUnwrap(FileIdentity(source)),
                                                to: approved, freeOnDestination: nil)
        XCTAssertNotEqual(outcome, .moved)
        XCTAssertTrue(manager.fileExists(atPath: source.path))
        XCTAssertFalse(manager.fileExists(atPath: unrelated.appendingPathComponent("guide.bin").path))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: unrelated.path), [])
    }

    func testKeepsResourceForkFlagsReadOnlyPermissionsAndModificationDate() throws {
        let source = root.appendingPathComponent("Old Document")
        let disk = try folder("Backup")
        try Data(repeating: 9, count: 5_000_000).write(to: source)
        let fork = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        setAttribute("com.apple.ResourceFork", fork, on: source)
        let finderInfo = Data([0x54, 0x45, 0x58, 0x54] + [UInt8](repeating: 0, count: 28))
        setAttribute("com.apple.FinderInfo", finderInfo, on: source)
        XCTAssertEqual(chflags(source.path, UInt32(UF_HIDDEN)), 0)
        let date = Date(timeIntervalSince1970: 1_500_000_000)
        try manager.setAttributes([.modificationDate: date, .posixPermissions: 0o444], ofItemAtPath: source.path)
        let result = try move(source, to: disk)
        XCTAssertEqual(result, MoveResult(.moved))
        let copy = disk.appendingPathComponent("MacLounge Moved/Old Document")
        XCTAssertEqual(attribute("com.apple.ResourceFork", of: copy), fork)
        XCTAssertEqual(attribute("com.apple.FinderInfo", of: copy), finderInfo)
        let copied = info(copy)
        XCTAssertEqual(copied.st_mode & 0o7777, 0o444)
        XCTAssertEqual(copied.st_flags & UInt32(UF_HIDDEN), UInt32(UF_HIDDEN))
        XCTAssertEqual(copied.st_mtimespec.tv_sec, 1_500_000_000)
        XCTAssertFalse(manager.fileExists(atPath: source.path))
        XCTAssertEqual(hidden(in: disk), [])
    }

    // MARK: Other files and the original

    func testSameNameCreatedDuringTheCopyIsNeverReplaced() throws {
        let source = root.appendingPathComponent("movie.mov")
        let disk = try folder("Backup")
        try Data(repeating: 1, count: 2_000_000).write(to: source)
        let theirs = disk.appendingPathComponent("MacLounge Moved/movie.mov")
        let result = try move(source, to: disk) { phase, _ in
            // Someone saves a file with the same name while MacLounge is copying.
            if phase == .started { try? Data("theirs".utf8).write(to: theirs) }
            return true
        }
        XCTAssertEqual(result.outcome, .conflict)
        XCTAssertEqual(try Data(contentsOf: theirs), Data("theirs".utf8), "the other file is not replaced")
        XCTAssertEqual(try Data(contentsOf: source).count, 2_000_000, "the original stays")
        XCTAssertEqual(hidden(in: disk), [], "the partial copy is removed")
    }

    func testOriginalEditedDuringTheCopyStays() throws {
        let source = root.appendingPathComponent("notes.txt")
        let disk = try folder("Backup")
        try Data(repeating: 2, count: 1_000_000).write(to: source)
        let result = try move(source, to: disk) { phase, _ in
            if phase == .started, let handle = try? FileHandle(forWritingTo: source) {
                handle.seekToEndOfFile()
                handle.write(Data("edit".utf8))
                try? handle.close()
            }
            return true
        }
        XCTAssertEqual(result.outcome, .sourceChanged)
        XCTAssertEqual(try Data(contentsOf: source).count, 1_000_004)
        XCTAssertFalse(manager.fileExists(atPath: disk.appendingPathComponent("MacLounge Moved/notes.txt").path))
        XCTAssertEqual(hidden(in: disk), [])
    }

    func testAnotherFilePutInTheOriginalsPlaceIsNeverRemoved() throws {
        let source = root.appendingPathComponent("report.pdf")
        let disk = try folder("Backup")
        try Data(repeating: 3, count: 1_000_000).write(to: source)
        let setAside = root.appendingPathComponent("report-original.pdf")
        let result = try move(source, to: disk) { phase, _ in
            // After the copy is named, another file takes the original's name.
            if phase == .named {
                try? FileManager.default.moveItem(at: source, to: setAside)
                try? Data("replacement".utf8).write(to: source)
            }
            return true
        }
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertEqual(try Data(contentsOf: source), Data("replacement".utf8), "the file under the name is not removed")
        XCTAssertEqual(try Data(contentsOf: setAside).count, 1_000_000)
        XCTAssertEqual(try Data(contentsOf: disk.appendingPathComponent("MacLounge Moved/report.pdf")).count, 1_000_000)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: root.path).filter { $0.contains("maclounge") }, [])
    }

    func testLockedFileAndPlainFileInPlaceOfTheFolderAreLeftAlone() throws {
        let source = root.appendingPathComponent("locked.bin")
        let disk = try folder("Backup")
        try Data(repeating: 4, count: 1000).write(to: source)
        XCTAssertEqual(chflags(source.path, UInt32(UF_IMMUTABLE)), 0)
        let locked = try move(source, to: disk)
        XCTAssertEqual(locked.outcome, .failed)
        XCTAssertTrue(locked.detail?.contains("locked") == true)
        XCTAssertEqual(chflags(source.path, 0), 0)

        let other = try folder("Other")
        try Data("not a folder".utf8).write(to: other.appendingPathComponent("MacLounge Moved"))
        let blocked = try move(source, to: other)
        XCTAssertEqual(blocked.outcome, .failed)
        XCTAssertEqual(try Data(contentsOf: other.appendingPathComponent("MacLounge Moved")), Data("not a folder".utf8))
        XCTAssertTrue(manager.fileExists(atPath: source.path))
    }

    func testADifferentDiskAtTheApprovedPlaceIsRefused() throws {
        let source = root.appendingPathComponent("movie.mov")
        let disk = try folder("Backup")
        try Data(repeating: 5, count: 1000).write(to: source)
        let wrong = StorageVolume(id: "backup", name: "Backup", url: disk, device: info(disk).st_dev &+ 1)
        let result = try move(source, to: disk, volume: wrong)
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertTrue(result.detail?.contains("not the disk you approved") == true)
        XCTAssertFalse(manager.fileExists(atPath: disk.appendingPathComponent("MacLounge Moved").path))
        XCTAssertTrue(manager.fileExists(atPath: source.path))
        let wrongUUID = StorageVolume(id: "backup", name: "Backup", url: disk, uuid: UUID().uuidString)
        XCTAssertEqual(try move(source, to: disk, volume: wrongUUID).outcome, .failed)
    }

    func testMoveThatCannotBeRecordedNeverStarts() throws {
        let source = root.appendingPathComponent("movie.mov")
        let disk = try folder("Backup")
        try Data(repeating: 6, count: 1000).write(to: source)
        let result = try move(source, to: disk) { _, _ in false }
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertTrue(manager.fileExists(atPath: source.path))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: disk.appendingPathComponent("MacLounge Moved").path), [])
    }

    func testCopyIsNamedOnlyAfterItIsCompleteAndRecorded() throws {
        let source = root.appendingPathComponent("movie.mov")
        let disk = try folder("Backup")
        try Data(repeating: 7, count: 3_000_000).write(to: source)
        var phases: [MovePhase] = []
        var digest: String?
        let target = disk.appendingPathComponent("MacLounge Moved/movie.mov")
        let result = try move(source, to: disk) { phase, value in
            phases.append(phase)
            if phase == .started { XCTAssertFalse(FileManager.default.fileExists(atPath: target.path)) }
            if phase == .named {
                digest = value.digest
                XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the original stays until the copy is recorded")
            }
            return true
        }
        XCTAssertEqual(result.outcome, .moved)
        XCTAssertEqual(phases, [.started, .drafted, .named])
        XCTAssertEqual(digest, FileMove.fileDigest(target).map(FileMove.hex))
    }

    // MARK: Record and restart

    private func entry(_ source: URL, disk: URL, phase: MovePhase, digest: String? = nil, registration: String = "reg") throws -> MoveJournal.Entry {
        MoveJournal.Entry(request: UUID(), registration: registration, source: source.path,
                          identity: try XCTUnwrap(FileIdentity(source)), volumeUUID: nil, volumePath: disk.path,
                          volumeName: "Backup", draft: ".\(source.lastPathComponent).abcd1234.maclounge-partial",
                          tag: "abcd1234", file: StorageFile(id: "f", name: source.lastPathComponent, bytes: 0),
                          folder: "Downloads", freeBefore: 100, phase: phase, digest: digest,
                          movedFolder: movedFolder(on: disk))
    }

    /// A file as a move records its hidden copy.
    private func mark(of url: URL) -> FileMark? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileMark(info)
    }

    /// The disk's "MacLounge Moved" folder as a move records it, or nil when there is none.
    private func movedFolder(on disk: URL) -> FolderIdentity? {
        var folder = stat()
        guard lstat(disk.appendingPathComponent(StorageDestination.folderName).path, &folder) == 0 else { return nil }
        return FolderIdentity(device: folder.st_dev, inode: folder.st_ino)
    }

    func testRestartedMacSettlesUnfinishedMovesFromTheFiles() throws {
        let disk = try folder("Backup")
        let moved = try folder("Backup/MacLounge Moved")
        // Stopped while copying: the original stays and the hidden partial copy goes.
        let a = root.appendingPathComponent("a.bin")
        try Data(repeating: 1, count: 1000).write(to: a)
        var started = try entry(a, disk: disk, phase: .started)
        try Data(repeating: 1, count: 10).write(to: moved.appendingPathComponent(started.draft))
        started.draftFile = mark(of: moved.appendingPathComponent(started.draft))
        XCTAssertEqual(FileMove.reconcile(started).outcome, .interrupted)
        XCTAssertFalse(manager.fileExists(atPath: moved.appendingPathComponent(started.draft).path))
        XCTAssertTrue(manager.fileExists(atPath: a.path))

        // Stopped after the original was removed: moved.
        let b = root.appendingPathComponent("b.bin")
        try Data(repeating: 2, count: 1000).write(to: b)
        try manager.copyItem(at: b, to: moved.appendingPathComponent("b.bin"))
        let named = try entry(b, disk: disk, phase: .named,
                              digest: FileMove.fileDigest(b).map(FileMove.hex))
        try manager.removeItem(at: b)
        XCTAssertEqual(FileMove.reconcile(named).outcome, .moved)

        // Stopped after the original was set aside: it goes back, and both copies are reported.
        let c = root.appendingPathComponent("c.bin")
        try Data(repeating: 3, count: 1000).write(to: c)
        try manager.copyItem(at: c, to: moved.appendingPathComponent("c.bin"))
        let aside = try entry(c, disk: disk, phase: .named, digest: FileMove.fileDigest(c).map(FileMove.hex))
        try manager.moveItem(at: c, to: root.appendingPathComponent(".c.bin.abcd1234.maclounge-removing"))
        XCTAssertEqual(FileMove.reconcile(aside).outcome, .needsAttention)
        XCTAssertTrue(manager.fileExists(atPath: c.path), "the original is back under its name")
    }

    private func assistant(journal: MoveJournal, registration: String, finder: StaticFinder, folder: URL, disk: URL) -> StorageAssistant {
        StorageAssistant(folder: { folder }, finder: finder,
                         volumes: { [StorageVolume(id: "backup", name: "Backup", url: disk)] },
                         freeSpace: { url in url.path.contains("/Backup") ? .max : 1_000 }, settle: .milliseconds(1),
                         journal: journal, registration: registration)
    }

    func testMoveRecordAnswersTheSameIdAfterARestartAndNeverMovesTwice() async throws {
        let downloads = try folder("Downloads")
        let disk = try folder("Backup")
        let movie = downloads.appendingPathComponent("movie.mov")
        try Data(repeating: 8, count: 4000).write(to: movie)
        let journalFile = DurableFile(url: root.appendingPathComponent("Moves.json"))
        let finder = StaticFinder(movie)
        let first = assistant(journal: MoveJournal(file: journalFile), registration: "reg", finder: finder,
                              folder: downloads, disk: disk)
        let scan = await first.perform(StorageRequest(kind: .scan))
        let file = try XCTUnwrap(scan.files?.first)
        _ = await first.perform(StorageRequest(kind: .reveal(file: file.id)))
        let move = StorageRequest(kind: .move(file: file.id, destination: "backup"))
        let reply = await first.perform(move)
        XCTAssertEqual(reply.outcome, .moved)

        // A new run of the app reads the same record.
        let second = assistant(journal: MoveJournal(file: journalFile), registration: "reg", finder: finder,
                               folder: downloads, disk: disk)
        XCTAssertEqual(second.lookup(move.id), .reply(reply), "the result and its measurements survive")
        XCTAssertEqual(second.lookup(UUID()), .unknown)
        let repeated = await second.perform(move)
        XCTAssertEqual(repeated, reply, "the same request is answered, not run again")
        let other = assistant(journal: MoveJournal(file: journalFile), registration: "other", finder: finder,
                              folder: downloads, disk: disk)
        XCTAssertEqual(other.lookup(move.id), .unknown, "another registration cannot read this move")
    }

    func testUnreadableRecordAnswersNothingAndAnUnwritableOneStopsTheMove() async throws {
        let downloads = try folder("Downloads")
        let disk = try folder("Backup")
        let movie = downloads.appendingPathComponent("movie.mov")
        try Data(repeating: 9, count: 4000).write(to: movie)
        let broken = root.appendingPathComponent("Broken.json")
        try Data("not json".utf8).write(to: broken)
        let unreadable = assistant(journal: MoveJournal(file: DurableFile(url: broken)), registration: "reg",
                                   finder: StaticFinder(movie), folder: downloads, disk: disk)
        XCTAssertEqual(unreadable.lookup(UUID()), .unavailable, "an unreadable record never answers unknown")

        let unwritable = assistant(journal: MoveJournal(file: DurableFile(url: URL(fileURLWithPath: "/dev/null/Moves.json"))),
                                   registration: "reg", finder: StaticFinder(movie), folder: downloads, disk: disk)
        let scan = await unwritable.perform(StorageRequest(kind: .scan))
        let file = try XCTUnwrap(scan.files?.first)
        _ = await unwritable.perform(StorageRequest(kind: .reveal(file: file.id)))
        let reply = await unwritable.perform(StorageRequest(kind: .move(file: file.id, destination: "backup")))
        XCTAssertEqual(reply.outcome, .failed)
        XCTAssertTrue(manager.fileExists(atPath: movie.path))
        XCTAssertFalse(manager.fileExists(atPath: disk.appendingPathComponent("MacLounge Moved/movie.mov").path))
    }

    func testDiskThatCannotKeepTheFileIsRefusedWithItsReason() async throws {
        let downloads = try folder("Downloads")
        let disk = try folder("Stick")
        let movie = downloads.appendingPathComponent("movie.mov")
        try Data(repeating: 1, count: 4000).write(to: movie)
        let helper = StorageAssistant(folder: { downloads }, finder: StaticFinder(movie),
                                      volumes: { [StorageVolume(id: "stick", name: "Stick", url: disk, format: "exfat")] },
                                      freeSpace: { _ in .max }, settle: .milliseconds(1),
                                      journal: MoveJournal(file: DurableFile(url: self.root.appendingPathComponent("M.json"))),
                                      registration: "reg")
        let scan = await helper.perform(StorageRequest(kind: .scan))
        XCTAssertEqual(scan.destinations?.first?.format, "ExFAT")
        XCTAssertNotNil(scan.destinations?.first?.problem)
        let file = try XCTUnwrap(scan.files?.first)
        _ = await helper.perform(StorageRequest(kind: .reveal(file: file.id)))
        let reply = await helper.perform(StorageRequest(kind: .move(file: file.id, destination: "stick")))
        XCTAssertEqual(reply.outcome, .unsupportedDisk)
        XCTAssertTrue(reply.detail?.contains("ExFAT") == true)
        XCTAssertTrue(manager.fileExists(atPath: movie.path))
        XCTAssertFalse(manager.fileExists(atPath: disk.appendingPathComponent("MacLounge Moved").path))
    }

    // MARK: Session

    func testSessionAnswersLookupsFromTheRecordAndNeverRunsARecordedMove() async throws {
        let recorded = StorageReply(request: UUID(), outcome: .moved, freeBefore: 1, freeAfter: 5)
        var runs = 0
        let session = StorageSession(perform: { request in
            runs += 1
            return StorageReply(request: request.id, outcome: .listed, files: [])
        }, lookup: { id in id == recorded.request ? .reply(recorded) : .unknown })
        session.receive(PhoneStorage(request: StorageRequest(id: recorded.request, kind: .move(file: "f", destination: "d")),
                                     acknowledged: nil))
        XCTAssertEqual(runs, 0)
        XCTAssertEqual(session.pendingReply, recorded)
        session.receive(PhoneStorage(request: nil, acknowledged: recorded.request))
        let lost = UUID()
        session.receive(PhoneStorage(request: nil, acknowledged: nil, lookup: lost))
        XCTAssertEqual(session.pendingReply, StorageReply(request: lost, outcome: .unknown))
        session.receive(PhoneStorage(request: StorageRequest(id: lost, kind: .move(file: "f", destination: "d")),
                                     acknowledged: lost))
        XCTAssertEqual(runs, 0, "a move the Mac said it never had cannot start later")
    }

    func testSessionWithoutSharingStartsNothingAndSendsOnlyWhatHappenedToMoves() async throws {
        var runs = 0
        let recorded = StorageReply(request: UUID(), outcome: .moved, file: StorageFile(id: "f", name: "a", bytes: 1),
                                    destination: "Backup", freeBefore: 1, freeAfter: 5)
        let session = StorageSession(perform: { request in
            runs += 1
            return StorageReply(request: request.id, outcome: .listed, files: [])
        }, lookup: { id in id == recorded.request ? .reply(recorded) : .unknown })
        session.sharing = false
        let scan = StorageRequest(kind: .scan)
        session.receive(PhoneStorage(request: scan, acknowledged: nil,
                                     pointAt: StoragePointer(visit: UUID(), reveal: UUID())))
        XCTAssertEqual(runs, 0)
        XCTAssertNil(session.pointer)
        XCTAssertEqual(session.outbound(notice: nil, noticeAge: nil),
                       MacStorage(notice: nil, reply: StorageReply(request: scan.id, outcome: .notShared), withheld: true))
        session.receive(PhoneStorage(request: nil, acknowledged: scan.id, lookup: recorded.request))
        XCTAssertEqual(session.outbound(notice: nil, noticeAge: nil).reply, StorageReply(request: recorded.request, outcome: .moved),
                       "only the outcome of an accepted move leaves the Mac")
        let stage = StorageAlert(episode: UUID(), volume: "v", stage: .warning, reasons: [], policy: 1,
                                 free: 19_960_000_000, total: 994_660_000_000, date: Date())
        let sims = SimulatorSummary(candidates: 2, candidateBytes: 5_000_000_000, kept: 4)
        let off = session.outbound(notice: nil, noticeAge: nil, pressure: stage, pressureAge: 1, simulators: sims)
        XCTAssertNil(off.pressure, "the disk stage stays on the Mac while disk space is not shared")
        XCTAssertNil(off.simulators, "so do the simulator counts")
        session.sharing = true
        let shared = session.outbound(notice: nil, noticeAge: nil, pressure: stage, pressureAge: 1, simulators: sims)
        XCTAssertEqual(shared.pressure, stage)
        XCTAssertEqual(shared.pressureAge, 1)
        XCTAssertEqual(shared.simulators, sims)
    }

    func testRevealThatFinderNeverAnswersEndsWithAReason() async throws {
        let downloads = try folder("Downloads")
        let movie = downloads.appendingPathComponent("movie.mov")
        try Data(repeating: 1, count: 4000).write(to: movie)
        let finder = StaticFinder(movie)
        finder.error = StorageAssistant.FinderError.noAnswer
        let helper = assistant(journal: MoveJournal(file: DurableFile(url: root.appendingPathComponent("M.json"))),
                               registration: "reg", finder: finder, folder: downloads, disk: try folder("Backup"))
        let scan = await helper.perform(StorageRequest(kind: .scan))
        let reply = await helper.perform(StorageRequest(kind: .reveal(file: try XCTUnwrap(scan.files?.first).id)))
        XCTAssertEqual(reply.outcome, .failed)
        XCTAssertTrue(reply.detail?.contains("Finder did not answer") == true)
        XCTAssertEqual(finder.asked, 6, "the attempts are bounded")
    }

    func testFinderQuestionIsStoppedAtItsLimit() throws {
        // A question to a stuck Finder (here, a command that never ends) is stopped at the limit.
        let start = Date()
        XCTAssertThrowsError(try SystemFinder.run(["/bin/sleep", "30"], limit: 0.5))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }
}

private final class StaticFinder: FinderSelection, @unchecked Sendable {
    private let lock = NSLock()
    private let file: URL
    private var _error: Error?
    private var _asked = 0

    init(_ file: URL) { self.file = file }

    var error: Error? {
        get { lock.withLock { _error } }
        set { lock.withLock { _error = newValue } }
    }

    var asked: Int { lock.withLock { _asked } }

    @MainActor func select(_ url: URL) {}

    func selectedFile() async throws -> URL? {
        try lock.withLock {
            _asked += 1
            if let _error { throw _error }
            return file
        }
    }
}
