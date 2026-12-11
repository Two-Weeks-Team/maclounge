import Darwin
import Foundation
import MacLoungeKit
import XCTest
@testable import MacLoungeHost

final class MoveCommitReviewTests: XCTestCase {
    let files = FileManager.default

    func temporary() throws -> URL {
        let folder = files.temporaryDirectory.appendingPathComponent("MacLoungeReview-" + UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    func testKeepsOriginalWhenDestinationChangesDuringFinalSourceCheck() throws {
        let root = try temporary()
        defer { try? files.removeItem(at: root) }
        let disk = root.appendingPathComponent("approved")
        try files.createDirectory(at: disk, withIntermediateDirectories: false)
        let source = root.appendingPathComponent("note.bin")
        let destination = disk.appendingPathComponent("MacLounge Moved/note.bin")
        let original = Data([11, 22, 33])
        let replacement = Data([44, 55, 66])
        try original.write(to: source)
        let result = FileMove.move(source, identity: try XCTUnwrap(FileIdentity(source)), into: disk, volume: nil,
                                   draft: ".review-partial", tag: "review", afterSettingAside: {
            do {
                try self.files.removeItem(at: destination)
                try replacement.write(to: destination)
            } catch {
                XCTFail("Could not replace the temporary destination: \(error)")
            }
        }) { _, _ in true }
        XCTAssertNotEqual(result.outcome, .moved)
        let aside = root.appendingPathComponent(FileMove.removingName("note.bin", tag: "review"))
        let retained = (try? Data(contentsOf: source)) ?? (try? Data(contentsOf: aside))
        XCTAssertEqual(retained, original)
        XCTAssertEqual(try? Data(contentsOf: destination), replacement)
    }

    func testRecoveryKeepsUnidentifiedDraftInCorrectFolder() throws {
        let root = try temporary()
        defer { try? files.removeItem(at: root) }
        let disk = root.appendingPathComponent("approved")
        let folder = disk.appendingPathComponent(StorageDestination.folderName)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("note.bin")
        let original = Data([11, 22, 33])
        try original.write(to: source)
        let unrelated = folder.appendingPathComponent(".review-partial")
        try Data([9]).write(to: unrelated)
        var folderInfo = stat()
        XCTAssertEqual(lstat(folder.path, &folderInfo), 0)
        let entry = MoveJournal.Entry(request: UUID(), registration: "isolated-test", source: source.path,
                                      identity: try XCTUnwrap(FileIdentity(source)), volumeUUID: nil,
                                      volumePath: disk.path, volumeName: "Test volume", draft: unrelated.lastPathComponent,
                                      tag: "review", file: StorageFile(id: "isolated", name: "note.bin", bytes: 3),
                                      folder: "test-folder", freeBefore: nil, movedFolder: FolderIdentity(folderInfo))
        _ = FileMove.reconcile(entry)
        XCTAssertEqual(try? Data(contentsOf: unrelated), Data([9]))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }
}
