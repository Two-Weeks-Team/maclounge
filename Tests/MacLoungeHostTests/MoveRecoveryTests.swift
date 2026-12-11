import Darwin
import Foundation
import MacLoungeKit
import XCTest
@testable import MacLoungeHost

/// The last step of a move and the checks after a restart, with test files in a temporary folder only.
final class MoveRecoveryTests: XCTestCase {
    let files = FileManager.default
    var root: URL!

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent("MacLoungeRecovery-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? files.removeItem(at: root)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func identity(of folder: URL) throws -> FolderIdentity {
        var info = stat()
        XCTAssertEqual(lstat(folder.path, &info), 0)
        return FolderIdentity(device: info.st_dev, inode: info.st_ino)
    }

    private func mark(of url: URL) -> FileMark? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileMark(info)
    }

    private func move(_ source: URL, to disk: URL, tag: String, afterSettingAside: @escaping () -> Void) throws -> MoveResult {
        FileMove.move(source, identity: try XCTUnwrap(FileIdentity(source)), into: disk, volume: nil,
                      draft: ".\(source.lastPathComponent).\(tag).maclounge-partial", tag: tag,
                      afterSettingAside: afterSettingAside) { _, _ in true }
    }

    func testOriginalIsKeptAsideAndNamedWhenAnotherFileTakesItsNameDuringRemoval() throws {
        let disk = try folder("approved")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("note.bin")
        let original = Data([1, 2, 3, 4])
        try original.write(to: source)
        let aside = downloads.appendingPathComponent(".note.bin.keep0001.maclounge-removing")
        let other = Data([7])
        let result = try move(source, to: disk, tag: "keep0001") {
            // A sync app writes a new file under the name and touches the set-aside original.
            if (try? other.write(to: source)) == nil { XCTFail("Could not write the other file") }
            XCTAssertEqual(setxattr(aside.path, "org.maclounge.test", "x", 1, 0, 0), 0)
        }
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertEqual(try? Data(contentsOf: aside), original, "the original is kept")
        XCTAssertEqual(try? Data(contentsOf: source), other, "the other file is kept")
        XCTAssertEqual(try? Data(contentsOf: disk.appendingPathComponent("MacLounge Moved/note.bin")), original)
        XCTAssertTrue(result.detail?.contains(".note.bin.keep0001.maclounge-removing in Downloads") == true,
                      result.detail ?? "nil")
    }

    func testOriginalChangedAfterBeingSetAsideGoesBackUnderItsName() throws {
        let disk = try folder("approved")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("note.bin")
        let original = Data([1, 2, 3, 4])
        try original.write(to: source)
        let aside = downloads.appendingPathComponent(".note.bin.back0001.maclounge-removing")
        let result = try move(source, to: disk, tag: "back0001") {
            XCTAssertEqual(setxattr(aside.path, "org.maclounge.test", "x", 1, 0, 0), 0)
        }
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertEqual(try? Data(contentsOf: source), original, "the original is back under its name")
        XCTAssertFalse(files.fileExists(atPath: aside.path))
    }

    private func entry(_ source: URL, disk: URL, tag: String, movedFolder: FolderIdentity?, phase: MovePhase = .started,
                       digest: String? = nil, registration: String = "test", request: UUID = UUID()) throws -> MoveJournal.Entry {
        MoveJournal.Entry(request: request, registration: registration, source: source.path,
                          identity: try XCTUnwrap(FileIdentity(source)), volumeUUID: nil, volumePath: disk.path,
                          volumeName: "Test disk", draft: ".\(source.lastPathComponent).\(tag).maclounge-partial",
                          tag: tag, file: StorageFile(id: "f", name: source.lastPathComponent, bytes: 64),
                          folder: "Downloads", freeBefore: nil, phase: phase, digest: digest, movedFolder: movedFolder)
    }

    func testRecoveryRemovesOnlyItsOwnPartialCopyFromTheRecordedFolder() throws {
        let disk = try folder("approved")
        let moved = try folder("approved/\(StorageDestination.folderName)")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("note.bin")
        try Data(repeating: 4, count: 64).write(to: source)
        var started = try entry(source, disk: disk, tag: "part0001", movedFolder: try identity(of: moved))
        let partial = moved.appendingPathComponent(started.draft)
        try Data(repeating: 4, count: 10).write(to: partial)
        started.draftFile = mark(of: partial)
        let result = FileMove.reconcile(started)
        XCTAssertEqual(result.outcome, .interrupted)
        XCTAssertTrue(result.settled)
        XCTAssertFalse(files.fileExists(atPath: partial.path), "its own partial copy in the recorded folder goes")

        // The same names in a different folder that took the recorded folder's place stay untouched.
        try files.moveItem(at: moved, to: disk.appendingPathComponent("Earlier"))
        let replaced = try folder("approved/\(StorageDestination.folderName)")
        let stranger = replaced.appendingPathComponent(started.draft)
        try Data([9]).write(to: stranger)
        let again = FileMove.reconcile(started)
        XCTAssertEqual(again.outcome, .unknown)
        XCTAssertFalse(again.settled)
        XCTAssertEqual(try? Data(contentsOf: stranger), Data([9]))
    }

    func testRecoveryKeepsAPartialCopyWhenTheOriginalIsGone() throws {
        let disk = try folder("approved")
        let moved = try folder("approved/\(StorageDestination.folderName)")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("note.bin")
        try Data(repeating: 4, count: 64).write(to: source)
        let started = try entry(source, disk: disk, tag: "gone0001", movedFolder: try identity(of: moved))
        let partial = moved.appendingPathComponent(started.draft)
        try Data(repeating: 4, count: 64).write(to: partial)
        try files.removeItem(at: source)
        let result = FileMove.reconcile(started)
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertFalse(result.settled)
        XCTAssertTrue(files.fileExists(atPath: partial.path), "it may be the only copy left")
    }

    @MainActor
    func testUnfinishedMoveIsSettledOnceItsDiskIsConnectedAgain() async throws {
        let disk = try folder("approved")
        let moved = try folder("approved/\(StorageDestination.folderName)")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("note.bin")
        try Data(repeating: 6, count: 64).write(to: source)
        let journal = MoveJournal(file: DurableFile(url: root.appendingPathComponent("Moves.json")))
        var started = try entry(source, disk: disk, tag: "plug0001", movedFolder: try identity(of: moved))
        try Data(repeating: 6, count: 10).write(to: moved.appendingPathComponent(started.draft))
        started.draftFile = mark(of: moved.appendingPathComponent(started.draft))
        XCTAssertTrue(journal.begin(started))
        let unplugged = root.appendingPathComponent("unplugged")
        try files.moveItem(at: disk, to: unplugged)
        let assistant = StorageAssistant(folder: { downloads }, volumes: { [] }, freeSpace: { _ in nil },
                                         journal: journal, registration: "test")
        XCTAssertEqual(assistant.lookup(started.request), .running, "the files are checked away from the main actor")
        guard case let .reply(first) = await assistant.settledLookup(started.request) else { return XCTFail() }
        XCTAssertEqual(first.outcome, .unknown)
        XCTAssertTrue(first.detail?.contains("Connect Test disk") == true, first.detail ?? "nil")

        try files.moveItem(at: unplugged, to: disk)
        guard case let .reply(second) = await assistant.settledLookup(started.request) else { return XCTFail() }
        XCTAssertEqual(second.outcome, .interrupted)
        guard case let .entry(saved) = journal.find(started.request) else { return XCTFail() }
        XCTAssertEqual(saved.reply, second, "a settled result is saved")
        XCTAssertFalse(files.fileExists(atPath: moved.appendingPathComponent(started.draft).path))
    }

    @MainActor
    func testAMoveRecordedForAnotherRegistrationIsNeverRunAgain() async throws {
        let disk = try folder("approved")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("note.bin")
        try Data(repeating: 3, count: 64).write(to: source)
        let journal = MoveJournal(file: DurableFile(url: root.appendingPathComponent("Moves.json")))
        let earlier = try entry(source, disk: disk, tag: "regs0001", movedFolder: nil, registration: "earlier")
        XCTAssertTrue(journal.begin(earlier))
        let assistant = StorageAssistant(folder: { downloads }, finder: PathFinder(source), volumes: { [] },
                                         freeSpace: { _ in nil }, settle: .milliseconds(1), journal: journal,
                                         registration: "current")
        XCTAssertEqual(assistant.lookup(earlier.request), .unknown)
        let reply = await assistant.perform(StorageRequest(id: earlier.request, kind: .move(file: "f", destination: "d")))
        XCTAssertEqual(reply.outcome, .unknown, "the phone hears that the result is not known, not that nothing moved")
        XCTAssertEqual(try? Data(contentsOf: source), Data(repeating: 3, count: 64))
    }
}
