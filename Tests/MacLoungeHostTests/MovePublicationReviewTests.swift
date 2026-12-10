import Darwin
import Foundation
import MacLoungeKit
import XCTest
@testable import MacLoungeHost

final class MovePublicationReviewTests: XCTestCase {
    let files = FileManager.default

    func temporary() throws -> URL {
        let folder = files.temporaryDirectory.appendingPathComponent("MacLoungeReview-" + UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    func testPreservesOriginalIfPublishedCopyChangesWhileMoveIsRecorded() throws {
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
                                   draft: ".review-partial", tag: "review") { phase, _ in
            if phase == .named {
                do {
                    try self.files.removeItem(at: destination)
                    try replacement.write(to: destination)
                } catch {
                    XCTFail("Could not reproduce a replacement in the dedicated temporary directory: \(error)")
                    return false
                }
            }
            return true
        }
        XCTAssertNotEqual(result.outcome, .moved)
        XCTAssertEqual(try? Data(contentsOf: source), original)
        XCTAssertEqual(try? Data(contentsOf: destination), replacement)
    }

    func testPreservesOriginalIfMetadataChangesWhileMoveIsRecorded() throws {
        let root = try temporary()
        defer { try? files.removeItem(at: root) }
        let disk = root.appendingPathComponent("approved")
        try files.createDirectory(at: disk, withIntermediateDirectories: false)
        let source = root.appendingPathComponent("note.bin")
        let original = Data([11, 22, 33])
        try original.write(to: source)
        let key = "org.maclounge.review"
        func addMetadata(_ value: String) -> Bool {
            let bytes = value.utf8CString
            return bytes.withUnsafeBytes { setxattr(source.path, key, $0.baseAddress, $0.count, 0, 0) == 0 }
        }
        XCTAssertTrue(addMetadata("original"))
        let result = FileMove.move(source, identity: try XCTUnwrap(FileIdentity(source)), into: disk, volume: nil,
                                   draft: ".review-partial", tag: "review") { phase, _ in
            phase != .named || addMetadata("updated during a move")
        }
        XCTAssertNotEqual(result.outcome, .moved)
        XCTAssertEqual(try? Data(contentsOf: source), original)
    }
}

extension MovePublicationReviewTests {
    func testRecoveryKeepsUnidentifiedFileAfterDestinationFolderChanges() throws {
        let root = try temporary()
        defer { try? files.removeItem(at: root) }
        let disk = root.appendingPathComponent("approved")
        let changed = root.appendingPathComponent("other-folder")
        for folder in [disk, changed] {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let source = root.appendingPathComponent("note.bin")
        let original = Data([11, 22, 33])
        try original.write(to: source)
        let draftName = ".review-partial"
        let unrelated = changed.appendingPathComponent(draftName)
        try Data([9]).write(to: unrelated)
        try files.createSymbolicLink(at: disk.appendingPathComponent("MacLounge Moved"), withDestinationURL: changed)
        let entry = MoveJournal.Entry(request: UUID(), registration: "isolated-test", source: source.path,
                                      identity: try XCTUnwrap(FileIdentity(source)), volumeUUID: nil,
                                      volumePath: disk.path, volumeName: "Test volume", draft: draftName,
                                      tag: "review", file: StorageFile(id: "isolated", name: "note.bin", bytes: 3),
                                      folder: "test-folder", freeBefore: nil)
        _ = FileMove.reconcile(entry)
        XCTAssertEqual(try? Data(contentsOf: unrelated), Data([9]))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }
}
