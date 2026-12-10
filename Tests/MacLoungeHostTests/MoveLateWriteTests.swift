import Foundation
import MacLoungeKit
import XCTest
@testable import MacLoungeHost

/// An app that already has the original open saves into it while MacLounge is checking it or removing it.
final class MoveLateWriteTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MacLoungeLateSave-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("approved"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Folders a test made read-only are writable again so they can be removed.
        for folder in [root!, root.appendingPathComponent("approved/\(StorageDestination.folderName)")] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }
        try? FileManager.default.removeItem(at: root)
    }

    private enum Moment { case setAside, checked, removed }

    private func moveWhileSaving(at moment: Moment, alsoAtRemoval: @escaping () -> Void = {}) throws
        -> (MoveResult, source: URL, aside: URL, edit: Data) {
        let source = root.appendingPathComponent("note.bin")
        try Data([11, 22, 33]).write(to: source)
        let editor = try FileHandle(forWritingTo: source)
        defer { try? editor.close() }
        let edit = Data([44, 55, 66, 77])
        let save = {
            do {
                try editor.seek(toOffset: 0)
                try editor.write(contentsOf: edit)
                try editor.synchronize()
            } catch { XCTFail("Could not save: \(error)") }
        }
        let result = FileMove.move(source, identity: try XCTUnwrap(FileIdentity(source)),
                                   into: root.appendingPathComponent("approved"), volume: nil,
                                   draft: ".note.bin.late0001.maclounge-partial", tag: "late0001",
                                   afterSettingAside: moment == .setAside ? save : nil,
                                   afterCheckingOriginal: moment == .checked ? save : nil,
                                   afterRemovingOriginal: moment == .removed ? { save(); alsoAtRemoval() } : nil) { _, _ in true }
        return (result, source, root.appendingPathComponent(FileMove.removingName("note.bin", tag: "late0001")), edit)
    }

    private var copy: Data? {
        try? Data(contentsOf: root.appendingPathComponent("approved/\(StorageDestination.folderName)/note.bin"))
    }

    func testASaveRightAfterTheOriginalIsSetAsideKeepsIt() throws {
        let (result, source, aside, edit) = try moveWhileSaving(at: .setAside)
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertEqual(try? Data(contentsOf: source), edit)
        XCTAssertFalse(FileManager.default.fileExists(atPath: aside.path))
        XCTAssertEqual(copy, Data([11, 22, 33]), "The checked copy stays as it was.")
    }

    func testASaveWhileTheOriginalIsCheckedKeepsIt() throws {
        let (result, source, aside, edit) = try moveWhileSaving(at: .checked)
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertTrue(result.detail?.contains("changed while it was being moved") == true, result.detail ?? "")
        XCTAssertEqual(try? Data(contentsOf: source), edit)
        XCTAssertFalse(FileManager.default.fileExists(atPath: aside.path))
    }

    func testASaveAsTheOriginalIsRemovedIsWrittenBack() throws {
        let (result, source, _, edit) = try moveWhileSaving(at: .removed)
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertTrue(result.detail?.contains("saved again") == true, result.detail ?? "")
        XCTAssertEqual(try? Data(contentsOf: source), edit)
        XCTAssertEqual(copy, Data([11, 22, 33]))
    }

    func testWithoutASaveTheMoveStillCompletes() throws {
        let source = root.appendingPathComponent("plain.bin")
        try Data(repeating: 3, count: 4096).write(to: source)
        let result = FileMove.move(source, identity: try XCTUnwrap(FileIdentity(source)),
                                   into: root.appendingPathComponent("approved"), volume: nil,
                                   draft: ".plain.bin.late0002.maclounge-partial", tag: "late0002",
                                   afterSettingAside: nil) { _, _ in true }
        XCTAssertEqual(result.outcome, .moved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    private var moved: URL { root.appendingPathComponent("approved/\(StorageDestination.folderName)") }

    private func readOnly(_ folder: URL) {
        XCTAssertNoThrow(try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path))
    }

    func testALateSaveIsClonedUnderTheMovesOwnNameBeforeItTakesBackTheOriginalsName() throws {
        let (result, source, _, edit) = try moveWhileSaving(at: .removed)
        XCTAssertTrue(result.detail?.contains("back in") == true, result.detail ?? "")
        XCTAssertEqual(try? Data(contentsOf: source), edit)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(FileMove.savedName("note.bin", tag: "late0001")).path),
                       "The move's own name is free again once the saved version has its name back.")
    }

    func testAFileThatTookTheNameStaysAndTheLateSaveKeepsItsOwnName() throws {
        let theirs = Data([9, 9])
        let source = root.appendingPathComponent("note.bin")
        let (result, _, _, edit) = try moveWhileSaving(at: .removed) {
            do { try theirs.write(to: source) } catch { XCTFail("Could not write the other file: \(error)") }
        }
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertEqual(try? Data(contentsOf: source), theirs, "The other file is never replaced or removed.")
        let saved = root.appendingPathComponent(FileMove.savedName("note.bin", tag: "late0001"))
        XCTAssertEqual(try? Data(contentsOf: saved), edit)
        XCTAssertTrue(result.detail?.contains(saved.lastPathComponent) == true, result.detail ?? "")
    }

    func testALateSaveTheOriginalsFolderCannotTakeGoesBesideTheCopy() throws {
        let (result, source, _, edit) = try moveWhileSaving(at: .removed) { self.readOnly(self.root) }
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let beside = moved.appendingPathComponent("note (saved during move).bin")
        XCTAssertEqual(try? Data(contentsOf: beside), edit, "The saved version is on the approved disk under its own name.")
        XCTAssertEqual(copy, Data([11, 22, 33]), "The checked copy keeps its name and contents.")
        XCTAssertTrue(result.detail?.contains("note (saved during move).bin") == true, result.detail ?? "")
    }

    func testALateSaveTakesTheNextFreeNameBesideTheCopyWhenItsNameIsTaken() throws {
        let existing = moved.appendingPathComponent("note (saved during move).bin")
        let previous = Data([91, 92])
        let (result, _, _, edit) = try moveWhileSaving(at: .removed) {
            do { try previous.write(to: existing) } catch { XCTFail("Could not write the earlier file: \(error)") }
            self.readOnly(self.root)
        }
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertEqual(try? Data(contentsOf: existing), previous, "The file that had the name is left as it was.")
        XCTAssertEqual(copy, Data([11, 22, 33]), "The checked copy keeps its name and contents.")
        let next = moved.appendingPathComponent("note (saved during move 2).bin")
        XCTAssertEqual(try? Data(contentsOf: next), edit, "The late save is under the next free name.")
        XCTAssertTrue(result.detail?.contains("saved as note (saved during move 2).bin") == true, result.detail ?? "")
    }

    func testALateSaveNeitherDiskCanKeepIsReportedAsLost() throws {
        let (result, _, _, _) = try moveWhileSaving(at: .removed) {
            self.readOnly(self.root)
            self.readOnly(self.moved)
        }
        XCTAssertEqual(result.outcome, .needsAttention)
        XCTAssertTrue(result.detail?.contains("are lost") == true, result.detail ?? "")
        XCTAssertEqual(copy, Data([11, 22, 33]))
    }

    func testTheNameBesideTheCopyKeepsTheExtension() {
        XCTAssertEqual(FileMove.laterName("Report.pages"), "Report (saved during move).pages")
        XCTAssertEqual(FileMove.laterName("README"), "README (saved during move)")
    }
}
