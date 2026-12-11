import Darwin
import Foundation
import MacLoungeKit
import XCTest
@testable import MacLoungeHost

/// What a restarted Mac may remove or put back, and when a move's own result is final. Test files only.
final class MoveOwnershipTests: XCTestCase {
    let files = FileManager.default
    var root: URL!

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent("MacLoungeOwnership-" + UUID().uuidString)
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

    private func mark(of url: URL) throws -> FileMark {
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        return FileMark(info)
    }

    private func entry(_ source: URL, disk: URL, tag: String, moved: URL, phase: MovePhase = .started,
                       digest: String? = nil) throws -> MoveJournal.Entry {
        MoveJournal.Entry(request: UUID(), registration: "test", source: source.path,
                          identity: try XCTUnwrap(FileIdentity(source)), volumeUUID: nil, volumePath: disk.path,
                          volumeName: "Test disk", draft: ".\(source.lastPathComponent).\(tag).maclounge-partial",
                          tag: tag, file: StorageFile(id: "f", name: source.lastPathComponent, bytes: 64),
                          folder: "Downloads", freeBefore: nil, phase: phase, digest: digest,
                          movedFolder: try identity(of: moved))
    }

    func testRecoveryRemovesTheHiddenCopyOnlyWhenItIsTheFileTheMoveCreated() throws {
        let disk = try folder("approved")
        let moved = try folder("approved/MacLounge Moved")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("clip.bin")
        try Data(repeating: 3, count: 64).write(to: source)
        var started = try entry(source, disk: disk, tag: "own00001", moved: moved)
        let partial = moved.appendingPathComponent(started.draft)
        try Data(repeating: 3, count: 8).write(to: partial)
        started.draftFile = try mark(of: partial)

        // Another app replaces the hidden copy with its own file under the same name.
        try files.removeItem(at: partial)
        try Data([9, 9]).write(to: partial)
        let other = FileMove.reconcile(started)
        XCTAssertEqual(other.outcome, .interrupted)
        XCTAssertEqual(try? Data(contentsOf: partial), Data([9, 9]), "a file the move did not create stays")
        XCTAssertTrue(other.detail?.contains("hidden partial copy") ?? false, "the person learns a file remains")

        // The file the move created goes.
        try files.removeItem(at: partial)
        try Data(repeating: 3, count: 8).write(to: partial)
        started.draftFile = try mark(of: partial)
        XCTAssertEqual(FileMove.reconcile(started).outcome, .interrupted)
        XCTAssertFalse(files.fileExists(atPath: partial.path))
        XCTAssertEqual(try Data(contentsOf: source), Data(repeating: 3, count: 64))
    }

    func testRecordFromBeforeTheHiddenCopyWasRecordedStillDecodesAndRemovesNothing() throws {
        let disk = try folder("approved")
        let moved = try folder("approved/MacLounge Moved")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("clip.bin")
        try Data(repeating: 4, count: 64).write(to: source)
        let current = try entry(source, disk: disk, tag: "old00001", moved: moved)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any])
        json["draftFile"] = nil
        let earlier = try JSONDecoder().decode(MoveJournal.Entry.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(earlier.draftFile)
        let partial = moved.appendingPathComponent(earlier.draft)
        try Data(repeating: 4, count: 8).write(to: partial)
        XCTAssertEqual(FileMove.reconcile(earlier).outcome, .interrupted)
        XCTAssertTrue(files.fileExists(atPath: partial.path), "without the recorded identity nothing is removed")
    }

    func testOriginalEditedWhileSetAsideIsPutBackWithItsEdits() throws {
        let disk = try folder("approved")
        let moved = try folder("approved/MacLounge Moved")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("notes.txt")
        try Data("first".utf8).write(to: source)
        let named = try entry(source, disk: disk, tag: "edit0001", moved: moved, phase: .named, digest: "not-this-copy")
        let aside = downloads.appendingPathComponent(FileMove.removingName("notes.txt", tag: "edit0001"))
        try files.moveItem(at: source, to: aside)
        let handle = try FileHandle(forWritingTo: aside)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(" and later".utf8))
        try handle.close()

        let result = FileMove.reconcile(named)
        XCTAssertEqual(try? Data(contentsOf: source), Data("first and later".utf8), "the edited original is back")
        XCTAssertFalse(files.fileExists(atPath: aside.path))
        XCTAssertNotEqual(result.outcome, .moved)
    }

    func testEditedOriginalSetAsideStaysBesideAnotherFileWithItsName() throws {
        let disk = try folder("approved")
        let moved = try folder("approved/MacLounge Moved")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("notes.txt")
        try Data("first".utf8).write(to: source)
        let named = try entry(source, disk: disk, tag: "edit0002", moved: moved, phase: .named, digest: "x")
        let aside = downloads.appendingPathComponent(FileMove.removingName("notes.txt", tag: "edit0002"))
        try files.moveItem(at: source, to: aside)
        try Data("first, edited".utf8).write(to: aside)
        try Data("another".utf8).write(to: source)

        let result = FileMove.reconcile(named)
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertFalse(result.settled, "checked again once the name is free")
        XCTAssertTrue(result.detail?.contains(aside.lastPathComponent) ?? false, "the person learns where it is")
        XCTAssertEqual(try? Data(contentsOf: aside), Data("first, edited".utf8))
        XCTAssertEqual(try? Data(contentsOf: source), Data("another".utf8))
    }

    func testOriginalKeptAsideIsNotFinalAndIsPutBackOnceItsNameIsFree() throws {
        let disk = try folder("approved")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("note.bin")
        let original = Data([1, 2, 3, 4])
        try original.write(to: source)
        let identity = try XCTUnwrap(FileIdentity(source))
        var digest: String?
        var folderIdentity: FolderIdentity?
        let other = Data([7])
        let live = FileMove.move(source, identity: identity, into: disk, volume: nil,
                                 draft: ".note.bin.keep0002.maclounge-partial", tag: "keep0002", afterSettingAside: {
            // A sync app writes a new file under the name and changes the set-aside original.
            if (try? other.write(to: source)) == nil { XCTFail("Could not write the other file") }
            let aside = downloads.appendingPathComponent(FileMove.removingName("note.bin", tag: "keep0002"))
            XCTAssertEqual(setxattr(aside.path, "org.maclounge.test", "x", 1, 0, 0), 0)
        }) { phase, progress in
            if phase == .started { folderIdentity = progress.folder }
            if phase == .named { digest = progress.digest }
            return true
        }
        XCTAssertEqual(live.outcome, .needsAttention)
        XCTAssertFalse(live.settled, "a later check can put the original back")

        // The other file leaves the name; the next lookup on the Mac checks the files again.
        try files.removeItem(at: source)
        let record = MoveJournal.Entry(request: UUID(), registration: "test", source: source.path, identity: identity,
                                       volumeUUID: nil, volumePath: disk.path, volumeName: "Test disk",
                                       draft: ".note.bin.keep0002.maclounge-partial", tag: "keep0002",
                                       file: StorageFile(id: "f", name: "note.bin", bytes: 4), folder: "Downloads",
                                       freeBefore: nil, phase: .named, digest: digest, movedFolder: folderIdentity)
        let later = FileMove.reconcile(record)
        XCTAssertEqual(later.outcome, .needsAttention)
        XCTAssertTrue(later.settled)
        XCTAssertEqual(try? Data(contentsOf: source), original, "the original is back under its name")
        XCTAssertEqual(try? Data(contentsOf: disk.appendingPathComponent("MacLounge Moved/note.bin")), original)
    }

    func testOriginalStaysWhenTheCopyIsRemovedRightAfterItIsSetAside() throws {
        let disk = try folder("approved")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("note.bin")
        let original = Data([5, 6, 7])
        try original.write(to: source)
        let copy = disk.appendingPathComponent("MacLounge Moved/note.bin")
        let result = FileMove.move(source, identity: try XCTUnwrap(FileIdentity(source)), into: disk, volume: nil,
                                   draft: ".note.bin.gone0001.maclounge-partial", tag: "gone0001", afterSettingAside: {
            // Another app moves the copy away from the approved folder.
            if (try? self.files.removeItem(at: copy)) == nil { XCTFail("Could not remove the copy") }
        }) { _, _ in true }
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertEqual(try? Data(contentsOf: source), original, "the original is back under its name")
    }
}
