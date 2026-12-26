import Foundation
import MacLoungeKit
import XCTest

final class DurableFileTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("DurableFileTests-\(UUID().uuidString)")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func mode(_ url: URL) throws -> Int? {
    (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
  }

  /// The mode is set on the new bytes before they replace the file: a file that was readable by others is replaced by
  /// an owner-only one in the same step, and no draft is left behind.
  func testTheModeIsOnTheNewBytesBeforeTheyReplaceTheFile() throws {
    let file = DurableFile(url: folder.appendingPathComponent("choice.json"))
    try file.write(Data("one".utf8))
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.url.path)
    try file.write(Data("two".utf8), permissions: 0o600)
    XCTAssertEqual(try mode(file.url), 0o600)
    XCTAssertEqual(try file.read(), Data("two".utf8))
    let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    XCTAssertEqual(left, ["choice.json"], "No draft is left.")
  }

  /// Without a mode the new bytes get the mode any new file gets here, as before: a mode set by an earlier write is not
  /// carried over. The default depends on the umask (owner-only under 077), so it is read from a new file first.
  func testWithoutAModeTheDefaultStays() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let reference = folder.appendingPathComponent("reference")
    try Data("x".utf8).write(to: reference)
    let fresh = try XCTUnwrap(try mode(reference))
    try FileManager.default.removeItem(at: reference)
    let earlier = 0o640
    try XCTSkipIf(fresh == earlier, "A new file here already has the earlier mode, so the two cannot be told apart.")

    let file = DurableFile(url: folder.appendingPathComponent("visit.json"))
    try file.write(Data("one".utf8), permissions: earlier)
    XCTAssertEqual(try mode(file.url), earlier)
    try file.write(Data("two".utf8))
    XCTAssertEqual(try mode(file.url), fresh)
    XCTAssertEqual(try file.read(), Data("two".utf8))
  }
}
