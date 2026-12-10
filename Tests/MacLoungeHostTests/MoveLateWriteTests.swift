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

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private enum Moment { case setAside, checked, removed }

    private func moveWhileSaving(at moment: Moment) throws -> (MoveResult, source: URL, aside: URL, edit: Data) {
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
                                   afterRemovingOriginal: moment == .removed ? save : nil) { _, _ in true }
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
}
