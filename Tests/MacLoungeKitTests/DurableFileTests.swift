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

  /// Without a mode the file keeps the default for new files, as every other user of the file expects.
  func testWithoutAModeTheDefaultStays() throws {
    let file = DurableFile(url: folder.appendingPathComponent("visit.json"))
    try file.write(Data("one".utf8))
    let first = try mode(file.url)
    try file.write(Data("two".utf8))
    XCTAssertEqual(try mode(file.url), first)
    XCTAssertNotEqual(first, 0o600, "The default here is not owner-only, so the test tells the two apart.")
  }
}
