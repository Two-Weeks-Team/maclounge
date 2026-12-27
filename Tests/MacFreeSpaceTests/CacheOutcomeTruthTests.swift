import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

/// What the Mac tells the iPhone about an answer that did not finish, from its rows and nothing more: a folder seen in
/// the Trash, one seen back in its place, one whose place is not known, and one that never moved.
final class CacheOutcomeTruthTests: XCTestCase {
  private let id = UUID()
  private let root = URL(fileURLWithPath: "/private/var/empty/A")
  private let u = ResultReceipt.Moved(original: "/private/var/empty/A/.build/debug/U.build", trashed: "/t/U", fingerprint: "u")
  private let v = "/private/var/empty/A/.build/debug/V.build"

  private func outcome(_ held: ResultCleanup.Held, _ states: [PhoneCacheOffer.Recovery.State]) -> CacheOutcome {
    let rows = states.enumerated().map { item -> PhoneCacheOffer.Recovery in
      item.offset == 0 ? .init(original: u.original, move: item.element == .notMoved ? nil : u, state: item.element)
                       : .init(original: v, move: nil, state: item.element)
    }
    return PhoneCacheDesk.outcome(id, .failure(held), rows: rows, root: root, moverCalled: true)
  }

  /// The first folder could not move: nothing moved, and nothing is said to have been put back.
  func testAFailureBeforeAnythingMovedSaysNothingMoved() {
    let result = outcome(.moveFailed, [.notMoved, .notMoved])
    XCTAssertEqual(result.state, .notMoved)
    XCTAssertEqual(result.reason, "Moving failed, so nothing moved.")
    XCTAssertEqual(result.catLine, "The build files didn’t move.")
    XCTAssertEqual(result.folders?.map(\.state), [.notMoved, .notMoved])
  }

  /// A folder moved and then came back after a later check failed: that is said, not "nothing moved".
  func testEveryFolderThatMovedAndCameBackIsToldAsPutBack() {
    for (held, cause) in [(ResultCleanup.Held.changed, "The build files changed while they were moving"),
                          (.unreadable, "Your Mac could not save its cleanup record"),
                          (.expired, "The time to decide ran out while the folders were moving"),
                          (.moveFailed, "Moving failed part way")] {
      let result = outcome(held, [.restored, .notMoved])
      XCTAssertEqual(result.state, .notMoved, "\(held)")
      XCTAssertEqual(result.reason, cause + ", so your Mac put back the 1 folder that had moved. None of them is in the Trash.")
      XCTAssertFalse(result.reason?.contains("nothing moved") == true)
      XCTAssertEqual(result.catLine, "I put back the build files that had moved.")
      XCTAssertEqual(result.folders?.map(\.state), [.putBack, .notMoved])
    }
  }

  /// A folder whose place was not seen is not said to have moved, nor to have stayed.
  func testAFolderWhosePlaceIsNotKnownIsNotToldAsMoved() {
    let alone = outcome(.moveFailed, [.unknown(nil), .notMoved])
    XCTAssertEqual(alone.state, .unknown)
    XCTAssertEqual(alone.reason, "Your Mac can’t confirm where 1 folder is now, so it moves nothing more for this answer.")
    XCTAssertEqual(alone.catLine, "I can’t tell what happened to the build files.")
    XCTAssertEqual(alone.folders?.map(\.state), [.unknown, .notMoved])
    let withBack = PhoneCacheDesk.outcome(id, .failure(.moveFailed),
                                          rows: [.init(original: u.original, move: u, state: .restored),
                                                 .init(original: v, move: nil, state: .unknown(nil))],
                                          root: root, moverCalled: true)
    XCTAssertEqual(withBack.state, .unknown)
    XCTAssertEqual(withBack.reason, "Your Mac can’t confirm where 1 folder is now, so it moves nothing more for this answer. "
                   + "It put back 1 folder that had moved.")
  }

  /// A folder seen in the Trash makes it partial, as before, with or without a folder that could not go back.
  func testAFolderSeenInTheTrashIsPartial() {
    let held = outcome(.incomplete(.changed, [Unrestored(item: u, why: .occupied)]), [.pending(.occupied), .notMoved])
    XCTAssertEqual(held.state, .partial)
    XCTAssertEqual(held.reason, "Some folders moved, and not all of them could go back. Each one says where it is.")
    XCTAssertEqual(held.catLine, "Some build files are still in the Trash.")
    let stopped = outcome(.moveFailed, [.moved, .unknown(nil)])
    XCTAssertEqual(stopped.state, .partial)
    XCTAssertEqual(stopped.reason, "Moving stopped part way. Each folder says where it is.")
  }

  /// Without rows the refusals read as before: nothing moved, or not known once the Trash was asked.
  func testWithoutRowsTheReasonsStayAsTheyWere() {
    let none = PhoneCacheDesk.outcome(id, .failure(.moveFailed), rows: nil, root: root, moverCalled: true)
    XCTAssertEqual(none.reason, "Moving failed, so nothing moved.")
    XCTAssertEqual(PhoneCacheDesk.outcome(id, .failure(.changed), rows: nil, root: root, moverCalled: true).state, .unknown)
    XCTAssertEqual(PhoneCacheDesk.outcome(id, .failure(.expired), rows: nil, root: root, moverCalled: false).reason,
                   "The time to decide had passed, so nothing moved.")
  }
}
