import Foundation
import XCTest

@testable import MacLoungeKit

final class StorageCleanupTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("cache/build"), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: folder.appendingPathComponent("cache/build/old.bin"))
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  func testOnlyAFileInsideTheAllowedFolderIsProposed() throws {
    XCTAssertEqual(StorageCleanup.relative(folder.appendingPathComponent("cache/build/old.bin"), in: folder), "cache/build/old.bin")
    XCTAssertNil(StorageCleanup.relative(folder, in: folder))
    XCTAssertNil(StorageCleanup.relative(folder.deletingLastPathComponent(), in: folder))
    XCTAssertNil(StorageCleanup.relative(folder.appendingPathComponent(".maclounge-shelf/x/old.bin"), in: folder))
    XCTAssertNil(StorageCleanup.relative(URL(fileURLWithPath: "/etc/hosts"), in: folder))
    XCTAssertNil(StorageCleanup.relative(URL(fileURLWithPath: "/etc/hosts"), in: URL(fileURLWithPath: "/")))
    // A link inside the folder that leads out of it is read where it leads.
    let outside = folder.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
    try Data("o".utf8).write(to: outside)
    defer { try? FileManager.default.removeItem(at: outside) }
    let link = folder.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    XCTAssertNil(StorageCleanup.relative(link, in: folder))
  }

  func testClosedUnlessAFolderIsAllowed() {
    XCTAssertEqual(StorageCleanup.roots(nil)["roots"] as? [String], [])
    XCTAssertEqual(StorageCleanup.roots(URL(fileURLWithPath: "/"))["roots"] as? [String], [])
    XCTAssertEqual(
      StorageCleanup.roots(folder)["roots"] as? [String], [folder.resolvingSymlinksInPath().standardizedFileURL.path])
  }

  func testACandidateNamesOneFileAndWhatToDo() {
    let c = StorageCleanup.candidate("cache/build/old.bin", want: "trash", id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
    XCTAssertEqual(c?["path"] as? String, "cache/build/old.bin")
    XCTAssertEqual(c?["want"] as? String, "trash")
    XCTAssertEqual(c?["kinds"] as? [String], ["inspect", "trash", "restore"])
    XCTAssertEqual(c?["id"] as? String, "storage-candidate:00000000-0000-0000-0000-000000000001")
    XCTAssertNil(StorageCleanup.candidate("a", want: "delete"))
  }

  func testTheCardNamesEachPart() {
    XCTAssertEqual(LoungeLabels.name("root"), "허용한 폴더")
    XCTAssertEqual(LoungeLabels.name("path"), "파일")
    XCTAssertEqual(LoungeLabels.name("kind"), "할 일")
  }

  /// The frames the Mac sends, kept as a fixture the lounge's own test replays (lounge/fixtures/storage-cleanup-frames.json).
  func testTheFramesMatchTheLoungeFixture() throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("lounge/fixtures/storage-cleanup-frames.json")
    let kept = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any]
    let made: [String: Any] = [
      "closed": StorageCleanup.roots(nil),
      "candidate": StorageCleanup.candidate(
        "cache/build/old.bin", want: "trash", id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)!,
    ]
    XCTAssertEqual(
      try JSONSerialization.data(withJSONObject: made, options: .sortedKeys),
      try JSONSerialization.data(withJSONObject: kept ?? [:], options: .sortedKeys))
  }
}
