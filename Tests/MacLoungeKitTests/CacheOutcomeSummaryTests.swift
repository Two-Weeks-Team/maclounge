import Foundation
import XCTest
@testable import MacLoungeKit

/// After a relaunch, or once the project can't be confirmed, a result that did not finish shows no folder names. It
/// still tells, on this iPhone, how many folders the Mac reported in each state, what is not known and what can happen.
final class CacheOutcomeSummaryTests: XCTestCase {
  private let card = CacheOffer(id: UUID(), target: "first", revision: 2, project: "A", kind: "build",
                                allocated: 1, lastChanged: nil, expires: Date(timeIntervalSince1970: 100), secondsLeft: 90)

  private func wire<T: Codable>(_ value: T) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
  }

  private func relaunched(_ result: CacheOutcome) throws -> CacheDecision {
    var phone = CacheDecision()
    phone.receive(offer: card, outcome: nil, now: 0, shared: true)
    _ = try XCTUnwrap(phone.choose(card, approve: true, now: 1))
    phone.receive(offer: nil, outcome: result, now: 2, shared: true)
    XCTAssertEqual(phone.outcome, result, "The answer's own run shows the rows.")
    var reopened = CacheDecision(restoring: try wire(phone.saved))
    reopened.receive(offer: nil, outcome: result, now: 3, shared: true)
    XCTAssertEqual(reopened.saved.outcome, result, "The original record is kept.")
    return reopened
  }

  private func told(_ phone: CacheDecision) throws -> String {
    let shown = try XCTUnwrap(phone.outcome)
    XCTAssertNil(shown.folders)
    let text = shown.lines(bytes: String.init).joined(separator: " ")
    for name in ["U.build", "V.build", ".build", "A/"] { XCTAssertFalse(text.contains(name), name) }
    XCTAssertFalse(text.contains("on your Mac"), "The iPhone itself tells what is known.")
    XCTAssertTrue(text.hasSuffix("Folder names aren’t shown again, because this iPhone can’t confirm their project now."))
    XCTAssertTrue(text.contains("Nothing more happens for this answer."))
    XCTAssertNil(phone.returnRequest)
    XCTAssertFalse(phone.canPutBack(0))
    return text
  }

  private func row(_ name: String, _ state: CacheOutcome.Folder.State) -> CacheOutcome.Folder {
    .init(name: ".build/debug/" + name, state: state)
  }

  func testAPartialMoveTellsWhatIsInTheTrash() throws {
    let result = CacheOutcome(offer: card.id, state: .partial, reason: "Some folders moved, and not all of them could go back. Each one says where it is.",
                              folders: [row("U.build", .held), row("V.build", .notMoved)])
    let phone = try relaunched(result)
    let text = try told(phone)
    XCTAssertTrue(text.hasPrefix("Moving stopped part way. Your Mac’s result counted 2 folders: 1 still in the Trash, 1 not moved."))
    XCTAssertTrue(text.contains("Folders in the Trash stay there until they are put back or the Trash is emptied."))
    XCTAssertEqual(phone.catLine, "Some build files are still in the Trash.")
  }

  func testEverythingPutBackIsToldAsPutBack() throws {
    let result = CacheOutcome(offer: card.id, state: .notMoved, reason: "Moving failed part way, so your Mac put back the 1 folder that had moved. None of them is in the Trash.",
                              folders: [row("U.build", .putBack), row("V.build", .notMoved)])
    let phone = try relaunched(result)
    let text = try told(phone)
    XCTAssertTrue(text.hasPrefix("Moving stopped, and what had moved was put back. Your Mac’s result counted 2 folders: 1 put back, 1 not moved."))
    XCTAssertFalse(text.contains("Trash stay"))
    XCTAssertEqual(phone.catLine, "I put back the build files that had moved.")
  }

  func testAFailureBeforeAnythingMovedSaysNothingMoved() throws {
    let result = CacheOutcome(offer: card.id, state: .notMoved, reason: "Moving failed, so nothing moved.",
                              folders: [row("U.build", .notMoved), row("V.build", .notMoved)])
    let phone = try relaunched(result)
    let text = try told(phone)
    XCTAssertTrue(text.hasPrefix("Nothing moved. Your Mac’s result counted 2 folders: 2 not moved."))
    XCTAssertFalse(text.contains("put back"))
    XCTAssertEqual(phone.catLine, "The build files didn’t move.")
  }

  /// A result with a folder whose place is not known keeps its names to its own run too.
  func testAFolderNotKnownIsToldAsNotKnownWithoutItsName() throws {
    let result = CacheOutcome(offer: card.id, state: .unknown,
                              reason: "Your Mac can’t confirm where 1 folder is now, so it moves nothing more for this answer.",
                              folders: [row("U.build", .unknown), row("V.build", .notMoved)])
    let phone = try relaunched(result)
    let text = try told(phone)
    XCTAssertTrue(text.hasPrefix("Your Mac can’t confirm where every folder is. Your Mac’s result counted 2 folders: 1 not known, 1 not moved. Where that one is isn’t known."))
    XCTAssertEqual(phone.catLine, "I can’t tell what happened to the build files.")
  }

  /// A finished move and a result without rows read as the Mac sent them.
  func testResultsWithoutRowsAreUnchanged() throws {
    let unknown = CacheOutcome(offer: card.id, state: .unknown, reason: "This answer was already used. Your Mac has no result for it.")
    let phone = try relaunched(unknown)
    XCTAssertEqual(phone.outcome, unknown)
    XCTAssertEqual(phone.catLine, unknown.catLine)
  }
}
