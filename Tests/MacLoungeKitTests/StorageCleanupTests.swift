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
      StorageCleanup.roots(folder)["roots"] as? [String], [StorageCleanup.real(folder)])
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
    XCTAssertEqual(LoungeLabels.name("root"), "Allowed folder")
    XCTAssertEqual(LoungeLabels.name("path"), "File")
    XCTAssertEqual(LoungeLabels.name("kind"), "Action")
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

  private func path(_ url: URL) -> String { StorageCleanup.real(url) }

  func testNothingShowsAsShelvedUntilTheLoungeSaysSo() {
    var s = CleanupState()
    s.choose(folder)
    s.sent("f1")
    XCTAssertFalse(s.canPropose, "not applied yet")
    s.host(applied: "f1", roots: [path(folder)], shelved: [])
    XCTAssertTrue(s.canPropose)
    // A move asked for, then refused, cancelled or failed: the lounge lists nothing, so nothing shows.
    s.host(applied: nil, roots: [path(folder)], shelved: [])
    XCTAssertEqual(s.restorable, [])
    // Moved: the lounge lists it.
    let moved = ShelvedFile(root: path(folder), path: "cache/build/old.bin", receipt: "r1")
    s.host(applied: nil, roots: [path(folder)], shelved: [moved])
    XCTAssertEqual(s.restorable, [moved])
    // Asking to put it back changes nothing until the lounge has put it back.
    XCTAssertEqual(s.restorable, [moved])
    s.host(applied: nil, roots: [path(folder)], shelved: [])
    XCTAssertEqual(s.restorable, [])
  }

  func testAnotherFoldersFileOfTheSameNameIsNotShown() {
    var s = CleanupState()
    s.choose(folder)
    s.sent("f1")
    let other = ShelvedFile(root: "/elsewhere", path: "cache/build/old.bin", receipt: "r2")
    let mine = ShelvedFile(root: path(folder), path: "cache/build/old.bin", receipt: "r1")
    s.host(applied: "f1", roots: [path(folder)], shelved: [other, mine])
    XCTAssertEqual(s.restorable, [mine])
  }

  func testClosingThatCouldNotBeSentStaysVisibleAndBlocksNewRequests() {
    var s = CleanupState()
    s.choose(folder)
    s.sent("f1")
    let moved = ShelvedFile(root: path(folder), path: "a.bin", receipt: "r1")
    s.host(applied: "f1", roots: [path(folder)], shelved: [moved])
    s.choose(nil)
    s.sent(nil)
    XCTAssertNil(s.wanted, "saved as closed, as chosen")
    XCTAssertFalse(s.confirmed)
    XCTAssertTrue(s.needsSending)
    XCTAssertFalse(s.canPropose)
    XCTAssertTrue(s.status.contains("Could not send"))
    // The lounge still holds the folder open until the closing arrives; the shelf list stays the lounge's.
    XCTAssertEqual(s.applied, [path(folder)])
    XCTAssertEqual(s.shelved, [moved])
    // Sent again once connected, and applied.
    s.sent("f2")
    XCTAssertFalse(s.needsSending)
    XCTAssertTrue(s.status.contains("Waiting"))
    s.host(applied: "f2", roots: [], shelved: [])
    XCTAssertTrue(s.confirmed)
    XCTAssertFalse(s.canPropose)
  }

  func testTheSameFolderChosenAgainShowsWhatCanStillBePutBack() {
    var s = CleanupState()
    s.choose(folder)
    s.sent("f1")
    let moved = ShelvedFile(root: path(folder), path: "a.bin", receipt: "r1")
    s.host(applied: "f1", roots: [path(folder)], shelved: [moved])
    s.choose(nil)
    s.sent("f2")
    // Closed: the lounge lists nothing it may act on.
    s.host(applied: "f2", roots: [], shelved: [])
    XCTAssertEqual(s.restorable, [])
    s.choose(folder)
    s.sent("f3")
    // The ledger still holds the move; the lounge lists it again for the folder.
    s.host(applied: "f3", roots: [path(folder)], shelved: [moved])
    XCTAssertEqual(s.restorable, [moved])
    XCTAssertTrue(s.canPropose)
  }

  func testAFrameSentButNotYetAppliedIsNotTakenForApplied() {
    var s = CleanupState()
    s.choose(folder)
    s.sent("f1")
    // An older account from the lounge (before it read f1) does not confirm the new choice.
    s.host(applied: nil, roots: [], shelved: [])
    XCTAssertFalse(s.confirmed)
    XCTAssertFalse(s.needsSending, "still on its way")
    XCTAssertEqual(StorageCleanup.roots(nil)["roots"] as? [String], [])
    let body: [String: Any] = ["shelved": [["root": "/r", "path": "a", "receipt_id": "x"], ["root": 1]]]
    XCTAssertEqual(CleanupState.shelved(body), [ShelvedFile(root: "/r", path: "a", receipt: "x")])
  }

  /// The lounge could not apply a withdrawal (its settings could not be saved) and answered with an error naming the
  /// frame. The choice becomes sendable again, by hand and on the next connection; new files stay blocked; the folder
  /// the lounge still holds is reported as it is.
  func testAnErrorForThePendingChoiceMakesItSendableAgain() throws {
    var state = CleanupState()
    state.choose(folder)
    state.sent("open")
    let root = try XCTUnwrap(state.wanted)
    state.host(applied: "open", roots: [root], shelved: [])
    XCTAssertTrue(state.canPropose)

    state.choose(nil)
    state.sent("close")
    XCTAssertFalse(state.needsSending)
    state.refused(frame: "close")
    XCTAssertNil(state.pending)
    XCTAssertEqual(state.refused, "close")
    XCTAssertTrue(state.needsSending, "the withdrawal can be sent again")
    XCTAssertFalse(state.canPropose)
    XCTAssertEqual(state.applied, [root], "the lounge still holds the folder until it says otherwise")
    XCTAssertTrue(state.status.contains("could not disable suggestions"))

    // Saved and reloaded (the app restarted): still sendable.
    var reloaded = try JSONDecoder().decode(CleanupState.self, from: JSONEncoder().encode(state))
    XCTAssertTrue(reloaded.needsSending)

    // Sent again and applied: settled, and the late error for the refused frame changes nothing.
    reloaded.sent("close-again")
    XCTAssertNil(reloaded.refused)
    XCTAssertFalse(reloaded.needsSending)
    reloaded.refused(frame: "close")
    XCTAssertEqual(reloaded.pending, "close-again")
    reloaded.host(applied: "close-again", roots: [], shelved: [])
    XCTAssertTrue(reloaded.confirmed)
    XCTAssertFalse(reloaded.needsSending)
    reloaded.refused(frame: "close-again")
    XCTAssertTrue(reloaded.confirmed, "an error after the lounge applied the frame does not reopen it")
  }

  /// An error for an earlier frame, arriving after a newer choice was sent, leaves the newer one on its way, and new
  /// files stay blocked until the lounge applies it.
  func testALateErrorForAnEarlierFrameDoesNotTouchTheLatestChoice() {
    var state = CleanupState()
    state.choose(folder)
    state.sent("first")
    state.choose(nil)
    state.sent("second")
    state.refused(frame: "first")
    XCTAssertEqual(state.pending, "second")
    XCTAssertNil(state.refused)
    XCTAssertFalse(state.needsSending)
    XCTAssertFalse(state.canPropose)
  }

  /// A state saved before this field existed still loads.
  func testAStateSavedBeforeRefusalsStillLoads() throws {
    let old = #"{"wanted":"/tmp/x","pending":"a","unsent":false,"applied":[],"shelved":[]}"#
    let state = try JSONDecoder().decode(CleanupState.self, from: Data(old.utf8))
    XCTAssertEqual(state.pending, "a")
    XCTAssertNil(state.refused)
  }

  /// A folder under /private/tmp is named as the lounge names it (with /private), so the Mac can see it applied.
  func testAFolderIsNamedWithEveryLinkReadAsTheLoungeReadsIt() throws {
    let tmp = URL(fileURLWithPath: "/tmp").appendingPathComponent("cleanup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let real = try XCTUnwrap(StorageCleanup.roots(tmp)["roots"] as? [String]).first
    XCTAssertEqual(real, "/private/tmp/" + tmp.lastPathComponent)
    var state = CleanupState()
    state.choose(tmp)
    state.sent("a")
    state.host(applied: "a", roots: [real!], shelved: [])
    XCTAssertTrue(state.confirmed)
    try Data("x".utf8).write(to: tmp.appendingPathComponent("f"))
    XCTAssertEqual(StorageCleanup.relative(tmp.appendingPathComponent("f"), in: tmp), "f")
  }
}
