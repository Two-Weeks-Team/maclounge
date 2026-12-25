import Foundation
import MacLoungeKit
import XCTest

final class PhoneSharingTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneSharingTests-\(UUID().uuidString)")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try? FileManager.default.removeItem(at: folder)
  }

  private func store() -> PhoneSharingStore { PhoneSharingStore(folder: folder) }

  func testANewRegistrationIsNotAskedYet() {
    XCTAssertEqual(store().choice(for: "aaaa"), .notAsked)
  }

  func testTheChoiceSurvivesARelaunch() throws {
    try store().save(.receive, for: "aaaa")
    XCTAssertEqual(store().choice(for: "aaaa"), .receive, "A new store, as after relaunching the app.")
    try store().save(.decline, for: "aaaa")
    XCTAssertEqual(store().choice(for: "aaaa"), .decline)
  }

  func testAnotherRegistrationIsNotAskedYet() throws {
    try store().save(.receive, for: "aaaa")
    XCTAssertEqual(store().choice(for: "bbbb"), .notAsked, "A new registration starts again.")
    XCTAssertEqual(store().choice(for: "aaaa"), .receive)
  }

  func testForgettingTheRegistrationForgetsTheChoice() throws {
    try store().save(.receive, for: "aaaa")
    try store().forget()
    XCTAssertEqual(store().choice(for: "aaaa"), .notAsked)
    try store().forget()  // nothing saved: still fine
  }

  func testTheFileHoldsOnlyTheRegistrationTagAndIsTheOwnersOnly() throws {
    try store().save(.receive, for: "aaaa")
    let file = folder.appendingPathComponent(PhoneSharingStore.fileName)
    let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String]
    XCTAssertEqual(saved, ["registration": "aaaa", "choice": "receive"])
    let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
    XCTAssertEqual(mode?.intValue, 0o600)
    let folderMode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber
    XCTAssertEqual(folderMode?.intValue, 0o700)
  }

  /// A file that can't be read or understood is never read as receive, and does not ask again either: nothing is
  /// sent until the user chooses on the Mac.
  func testAnUnreadableOrUnknownChoiceIsNotReceive() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(PhoneSharingStore.fileName)
    for text in [#"{"registration":"aaaa","choice":"maybe"}"#, "not json", #"{"choice":"receive"}"#] {
      try Data(text.utf8).write(to: file)
      XCTAssertEqual(store().choice(for: "aaaa"), .unreadable, text)
      XCTAssertFalse(store().choice(for: "aaaa").sends, text)
      XCTAssertFalse(store().choice(for: "aaaa").asks, text)
    }
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    XCTAssertEqual(store().choice(for: "aaaa"), .unreadable, "A folder where the file should be.")
  }

  /// A save that fails leaves nothing that reads as receive, and says so to the caller.
  func testAFailedSaveDoesNotLookEnabled() throws {
    try store().save(.decline, for: "aaaa")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    XCTAssertThrowsError(try store().save(.receive, for: "aaaa"))
    XCTAssertEqual(store().choice(for: "aaaa"), .decline)
  }

  func testOnlyReceiveSendsAndOnlyNotAskedAsks() {
    XCTAssertTrue(PhoneSharing.receive.sends)
    for choice in [PhoneSharing.notAsked, .decline, .unreadable] { XCTAssertFalse(choice.sends, "\(choice)") }
    XCTAssertTrue(PhoneSharing.notAsked.asks)
    for choice in [PhoneSharing.receive, .decline, .unreadable] { XCTAssertFalse(choice.asks, "\(choice)") }
  }

  /// The question the cat asks once, on the room's TV, drawer and board, in plain words.
  func testTheQuestionSaysWhatComesAndThatNothingRunsWithoutApproval() {
    let screen = TeamDecisionScreen.sharingQuestion()
    XCTAssertEqual(screen.phase, .sharing)
    XCTAssertEqual(screen.catLine, "Your Mac asks whether to send its requests here.")
    XCTAssertEqual(screen.notice, "Receive requests from your Mac?")
    XCTAssertEqual(screen.headline, "Receive requests from your Mac?")
    XCTAssertNil(screen.target)
    XCTAssertNil(screen.change)
    XCTAssertNil(screen.version)
    XCTAssertEqual(screen.drawer, .init(label: "Comes here", value: "Agents’ requests and cards"))
    XCTAssertEqual(screen.message, [
      "Your Mac can send its agents’ requests and cards to this iPhone.",
      "Nothing runs until you approve a request.",
      "You can change this later in Settings on this iPhone or in Lounge on your Mac.",
    ])
    XCTAssertEqual(screen.actions, [.reject, .approve])
    XCTAssertNil(screen.deadline)
  }

  /// The Mac tells the phone what it has saved; the phone answers with the user's choice. An earlier app sends or
  /// reads neither, and nothing unknown becomes a choice.
  func testTheChoiceOnTheWireAndFromEarlierApps() throws {
    let decoder = JSONDecoder()
    let metrics = Metrics(cpuPercent: 1, memoryUsed: 1, memoryTotal: 2, diskFree: nil)
    let earlier = try JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil))
    XCTAssertFalse(String(decoding: earlier, as: UTF8.self).contains("phoneSharing"), "Nothing new on the wire")
    XCTAssertNil(try decoder.decode(MacPoll.self, from: earlier).phoneSharing)
    let earlierStatus = try decoder.decode(PhoneStatus.self, from: Data(#"{"action":null}"#.utf8))
    XCTAssertNil(earlierStatus.sharingChoice)
    let asked = MacPoll(metrics: metrics, receipt: nil, phoneSharing: .notAsked)
    let again = try decoder.decode(MacPoll.self, from: JSONEncoder().encode(asked))
    XCTAssertEqual(again.phoneSharing, .notAsked)
    let chose = try decoder.decode(PhoneStatus.self,
                                   from: JSONEncoder().encode(PhoneStatus(action: nil, sharingChoice: .receive)))
    XCTAssertEqual(chose.sharingChoice, .receive)
    // A value a later app might send is not taken for any choice, and the rest of the message still reads.
    let later = try decoder.decode(PhoneStatus.self, from: Data(#"{"action":null,"sharingChoice":"sometimes"}"#.utf8))
    XCTAssertNil(later.sharingChoice)
    // The phone can only answer receive or decline.
    for raw in ["notAsked", "unreadable"] {
      let odd = try decoder.decode(PhoneStatus.self, from: Data(#"{"action":null,"sharingChoice":"\#(raw)"}"#.utf8))
      XCTAssertNil(odd.sharingChoice, raw)
    }
    let declined = try decoder.decode(PhoneStatus.self, from: Data(#"{"action":null,"sharingChoice":"decline"}"#.utf8))
    XCTAssertEqual(declined.sharingChoice, .decline)
  }
}
