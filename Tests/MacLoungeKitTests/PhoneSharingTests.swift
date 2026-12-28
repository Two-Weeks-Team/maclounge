import Foundation
import MacLoungeKit
import XCTest

final class PhoneSharingTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    let temporary = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
      ?? FileManager.default.temporaryDirectory
    folder = temporary.appendingPathComponent("PhoneSharingTests-\(UUID().uuidString)")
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
    XCTAssertEqual(screen.drawer, .init(label: "Comes here", value: "Requests, updates"))
    XCTAssertEqual(screen.message, [
      "Your Mac can send its agents’ requests and updates to this iPhone.",
      "Nothing runs until you approve a request.",
      "You can change this later in Settings on this iPhone or in Lounge on your Mac.",
    ])
    XCTAssertEqual(screen.actions, [.reject, .approve])
    XCTAssertNil(screen.deadline)
  }

  /// The Mac tells the phone what it has saved and what it did with the phone's answer; the phone answers with the
  /// user's choice and its ID. An earlier app sends or reads none of it, and nothing unknown becomes a choice.
  func testTheChoiceOnTheWireAndFromEarlierApps() throws {
    let decoder = JSONDecoder()
    let metrics = Metrics(cpuPercent: 1, memoryUsed: 1, memoryTotal: 2, diskFree: nil)
    let earlier = try JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil))
    let earlierText = String(decoding: earlier, as: UTF8.self)
    XCTAssertFalse(earlierText.contains("phoneSharing") || earlierText.contains("sharingReceipt"), "Nothing new on the wire")
    XCTAssertNil(try decoder.decode(MacPoll.self, from: earlier).phoneSharing)
    XCTAssertNil(try decoder.decode(MacPoll.self, from: earlier).sharingReceipt)
    let earlierStatus = try decoder.decode(PhoneStatus.self, from: Data(#"{"action":null}"#.utf8))
    XCTAssertNil(earlierStatus.sharingAnswer)
    let id = UUID()
    let asked = MacPoll(metrics: metrics, receipt: nil, phoneSharing: .notAsked,
                        sharingReceipt: SharingReceipt(id: id, saved: false))
    let again = try decoder.decode(MacPoll.self, from: JSONEncoder().encode(asked))
    XCTAssertEqual(again.phoneSharing, .notAsked)
    XCTAssertEqual(again.sharingReceipt, SharingReceipt(id: id, saved: false))
    let answer = SharingAnswer(id: id, choice: .receive)
    let chose = try decoder.decode(PhoneStatus.self,
                                   from: JSONEncoder().encode(PhoneStatus(action: nil, sharingAnswer: answer)))
    XCTAssertEqual(chose.sharingAnswer, answer)
    // A value a later app might send is not taken for any choice, and the rest of the message still reads.
    for raw in ["sometimes", "notAsked", "unreadable"] {
      let odd = try decoder.decode(PhoneStatus.self, from: Data(
        #"{"action":null,"sharingAnswer":{"id":"\#(id.uuidString)","choice":"\#(raw)"}}"#.utf8))
      XCTAssertNil(odd.sharingAnswer, raw)
    }
    // A bare choice, without an ID, is no answer.
    let bare = try decoder.decode(PhoneStatus.self, from: Data(#"{"action":null,"sharingAnswer":"receive"}"#.utf8))
    XCTAssertNil(bare.sharingAnswer)
    let declined = try decoder.decode(PhoneStatus.self, from: Data(
      #"{"action":null,"sharingAnswer":{"id":"\#(id.uuidString)","choice":"decline"}}"#.utf8))
    XCTAssertEqual(declined.sharingAnswer, SharingAnswer(id: id, choice: .decline))
  }

  // MARK: - The Mac takes each iPhone answer once

  private func keeper(_ registration: String = "aaaa") -> PhoneSharingKeeper {
    var keeper = PhoneSharingKeeper(store: store())
    keeper.use(registration: registration)
    return keeper
  }

  /// Receive is chosen on the iPhone and saved; before the iPhone hears so, the user turns it off on the Mac. The same
  /// answer arriving again is only confirmed: off stays.
  func testACopyOfAnAnswerDoesNotUndoTheMacsLaterChoice() {
    var mac = keeper()
    let answer = SharingAnswer(choice: .receive)
    mac.receive(answer)
    XCTAssertEqual(mac.value, .receive)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: answer.id, saved: true))
    XCTAssertTrue(mac.choose(.decline), "Turned off on the Mac.")
    mac.receive(answer)
    XCTAssertEqual(mac.value, .decline, "The copy changes nothing.")
    XCTAssertEqual(mac.receipt, SharingReceipt(id: answer.id, saved: true), "It is still confirmed, so the iPhone stops.")
    XCTAssertEqual(store().choice(for: "aaaa"), .decline)
  }

  func testACopyOfDontReceiveDoesNotTurnTheMacsLaterReceiveOff() {
    var mac = keeper()
    let answer = SharingAnswer(choice: .decline)
    mac.receive(answer)
    mac.choose(.receive)
    mac.receive(answer)
    XCTAssertEqual(mac.value, .receive)
    XCTAssertEqual(store().choice(for: "aaaa"), .receive)
  }

  /// The answer taken is saved with the choice, so a copy after the Mac app restarts changes nothing either.
  func testACopyAfterTheMacRestartsChangesNothing() {
    var mac = keeper()
    let answer = SharingAnswer(choice: .receive)
    mac.receive(answer)
    mac.choose(.decline)
    var restarted = keeper()
    XCTAssertEqual(restarted.value, .decline)
    XCTAssertEqual(restarted.receipt, SharingReceipt(id: answer.id, saved: true))
    restarted.receive(answer)
    XCTAssertEqual(restarted.value, .decline)
    XCTAssertEqual(store().choice(for: "aaaa"), .decline)
  }

  /// A new answer from the iPhone is taken as usual, after the Mac changed the choice too.
  func testANewAnswerIsTaken() {
    var mac = keeper()
    mac.receive(SharingAnswer(choice: .receive))
    mac.choose(.decline)
    let again = SharingAnswer(choice: .receive)
    mac.receive(again)
    XCTAssertEqual(mac.value, .receive)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: again.id, saved: true))
    let same = SharingAnswer(choice: .receive)
    mac.receive(same)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: same.id, saved: true), "The same value again is confirmed too.")
  }

  /// An answer that can't be saved is reported as not saved, and is not tried again at every poll; the earlier choice
  /// stays. Only a new answer is tried.
  func testAnAnswerThatCannotBeSavedIsReportedAndNotRetried() throws {
    try store().save(.decline, for: "aaaa")
    var mac = keeper()
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    let answer = SharingAnswer(choice: .receive)
    mac.receive(answer)
    XCTAssertEqual(mac.value, .decline)
    XCTAssertTrue(mac.failed)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: answer.id, saved: false))
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    mac.receive(answer)
    XCTAssertEqual(mac.value, .decline, "Not tried again.")
    XCTAssertEqual(store().choice(for: "aaaa"), .decline)
    let again = SharingAnswer(choice: .receive)
    mac.receive(again)
    XCTAssertEqual(mac.value, .receive)
    XCTAssertFalse(mac.failed)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: again.id, saved: true))
  }

  /// Answers belong to their registration: another starts with nothing taken, and only real answers count.
  func testAnswersBelongToTheirRegistration() {
    var mac = keeper()
    mac.receive(SharingAnswer(choice: .receive))
    mac.use(registration: "bbbb")
    XCTAssertEqual(mac.value, .notAsked)
    XCTAssertNil(mac.receipt)
    mac.receive(SharingAnswer(choice: .notAsked))
    mac.receive(SharingAnswer(choice: .unreadable))
    XCTAssertEqual(mac.value, .notAsked)
    XCTAssertNil(mac.receipt)
    mac.use(registration: nil)
    mac.receive(SharingAnswer(choice: .receive))
    XCTAssertNil(mac.receipt, "No registration: nothing taken.")
  }

  // MARK: - A stop takes effect even when the Mac cannot save it

  private func withoutWrites(_ operation: () throws -> Void) throws {
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
    XCTAssertFalse(FileManager.default.isWritableFile(atPath: folder.path))
    try operation()
  }

  private func stopped(_ mac: PhoneSharingKeeper, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(mac.value, .decline, file: file, line: line)
    XCTAssertFalse(mac.value.sends, file: file, line: line)
    XCTAssertFalse(mac.value.asks, file: file, line: line)
    XCTAssertTrue(mac.failed, file: file, line: line)
  }

  func testMacStopFailsClosedUntilTheSameChoiceIsExplicitlySaved() throws {
    var mac = keeper()
    let earlier = SharingAnswer(choice: .receive)
    mac.receive(earlier)
    let file = folder.appendingPathComponent(PhoneSharingStore.fileName)
    let original = try Data(contentsOf: file)
    try withoutWrites {
      XCTAssertFalse(mac.choose(.decline))
      stopped(mac)
      XCTAssertFalse(mac.choose(.decline))
      stopped(mac)
    }
    mac.use(registration: "aaaa")
    stopped(mac)
    mac.receive(earlier)
    stopped(mac)
    mac.use(registration: nil)
    XCTAssertNil(mac.receipt)
    XCTAssertFalse(mac.value.sends)
    mac.use(registration: "aaaa")
    stopped(mac)
    XCTAssertEqual(try Data(contentsOf: file), original, "Rechecking a choice must not retry a write.")
    XCTAssertTrue(mac.choose(.decline))
    XCTAssertFalse(mac.failed)
    XCTAssertEqual(store().choice(for: "aaaa"), .decline)
    var restarted = keeper()
    restarted.receive(earlier)
    XCTAssertEqual(restarted.value, .decline)
    XCTAssertEqual(restarted.receipt, SharingReceipt(id: earlier.id, saved: true))
  }

  func testPhoneStopRemainsUnsavedAcrossReconnectAndCopies() throws {
    var mac = keeper()
    let earlier = SharingAnswer(choice: .receive)
    let stop = SharingAnswer(choice: .decline)
    let failure = SharingReceipt(id: stop.id, saved: false)
    mac.receive(earlier)
    try withoutWrites {
      mac.receive(stop)
      stopped(mac)
      XCTAssertEqual(mac.receipt, failure)
    }
    mac.use(registration: nil)
    mac.use(registration: "aaaa")
    stopped(mac)
    XCTAssertEqual(mac.receipt, failure)
    mac.receive(stop)
    stopped(mac)
    mac.receive(earlier)
    stopped(mac)
    mac.receive(stop)
    stopped(mac)
    XCTAssertEqual(mac.receipt, failure)
    XCTAssertEqual(store().saved(for: "aaaa").answer, earlier.id)
    XCTAssertEqual(store().choice(for: "aaaa"), .receive)
    XCTAssertTrue(mac.choose(.decline), "Explicitly retry on this Mac.")
    XCTAssertEqual(store().choice(for: "aaaa"), .decline)
    XCTAssertFalse(mac.failed)
    mac.use(registration: "aaaa")
    mac.receive(stop)
    XCTAssertEqual(mac.receipt, failure, "The Mac saved its own choice, not that phone answer.")
    XCTAssertEqual(store().saved(for: "aaaa").answer, earlier.id)
    XCTAssertFalse(mac.failed)
  }

  func testPhoneCanExplicitlyRetryAStopWithANewAnswer() throws {
    var mac = keeper()
    XCTAssertTrue(mac.choose(.receive))
    let first = SharingAnswer(choice: .decline)
    try withoutWrites { mac.receive(first) }
    stopped(mac)
    let second = SharingAnswer(choice: .decline)
    mac.receive(second)
    XCTAssertFalse(mac.failed)
    XCTAssertEqual(mac.value, .decline)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: second.id, saved: true))
    let restarted = keeper()
    XCTAssertEqual(restarted.value, .decline)
    XCTAssertEqual(restarted.receipt, mac.receipt)
    let file = folder.appendingPathComponent(PhoneSharingStore.fileName)
    let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String]
    XCTAssertEqual(raw, ["registration": "aaaa", "choice": "decline", "answer": second.id.uuidString])
    let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
    XCTAssertEqual(mode?.intValue, 0o600)
  }

  func testANewReceiveMustSaveBeforeAnUnsavedStopCanEnd() throws {
    var mac = keeper()
    XCTAssertTrue(mac.choose(.receive))
    let receive = SharingAnswer(choice: .receive)
    try withoutWrites {
      XCTAssertFalse(mac.choose(.decline))
      XCTAssertFalse(mac.choose(.receive))
      stopped(mac)
      mac.receive(receive)
      stopped(mac)
      XCTAssertEqual(mac.receipt, SharingReceipt(id: receive.id, saved: false))
    }
    mac.use(registration: "aaaa")
    mac.receive(receive)
    stopped(mac)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: receive.id, saved: false))
    let explicit = SharingAnswer(choice: .receive)
    mac.receive(explicit)
    XCTAssertTrue(mac.value.sends)
    XCTAssertFalse(mac.failed)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: explicit.id, saved: true))
    XCTAssertEqual(keeper().value, .receive)
  }

  func testAnExplicitMacReceiveCanReplaceAnUnsavedStop() throws {
    var mac = keeper()
    XCTAssertTrue(mac.choose(.receive))
    let stop = SharingAnswer(choice: .decline)
    try withoutWrites { mac.receive(stop) }
    stopped(mac)
    XCTAssertTrue(mac.choose(.receive))
    XCTAssertTrue(mac.value.sends)
    XCTAssertFalse(mac.failed)
    mac.receive(stop)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: stop.id, saved: false))
    XCTAssertEqual(mac.value, .receive)
  }

  func testAnUnsavedStopStaysWithItsRegistrationUntilRemoval() throws {
    var mac = keeper()
    XCTAssertTrue(mac.choose(.receive))
    let stop = SharingAnswer(choice: .decline)
    try withoutWrites { mac.receive(stop) }
    mac.use(registration: "bbbb")
    XCTAssertEqual(mac.value, .notAsked)
    XCTAssertFalse(mac.failed)
    XCTAssertNil(mac.receipt)
    mac.use(registration: "aaaa")
    stopped(mac)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: stop.id, saved: false))
    mac.forget()
    mac.use(registration: "aaaa")
    XCTAssertEqual(mac.value, .notAsked)
    XCTAssertNil(mac.receipt)
    XCTAssertFalse(mac.failed)
    XCTAssertNil(store().saved(for: "aaaa").answer)
  }

  func testARejectedEnableCopyIsNotASuccessAfterReload() throws {
    var mac = keeper()
    XCTAssertTrue(mac.choose(.decline))
    let enable = SharingAnswer(choice: .receive)
    try withoutWrites { mac.receive(enable) }
    mac.use(registration: "aaaa")
    mac.receive(enable)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: enable.id, saved: false))
    XCTAssertFalse(mac.value.sends)
    XCTAssertEqual(store().choice(for: "aaaa"), .decline)
    mac.receive(SharingAnswer(choice: .receive))
    XCTAssertTrue(mac.value.sends)
    XCTAssertFalse(mac.failed)
  }

  func testARecheckDuringAReadErrorDoesNotForgetTheEarlierAnswer() throws {
    var mac = keeper()
    let first = SharingAnswer(choice: .receive)
    mac.receive(first)
    try withoutWrites { XCTAssertFalse(mac.choose(.decline)) }
    let file = folder.appendingPathComponent(PhoneSharingStore.fileName)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
    XCTAssertEqual(store().choice(for: "aaaa"), .unreadable)
    mac.use(registration: "aaaa")
    stopped(mac)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    mac.receive(first)
    stopped(mac)
    XCTAssertTrue(mac.choose(.decline))
    XCTAssertEqual(store().saved(for: "aaaa").answer, first.id)
  }

  func testAnExplicitRetryRequiresTheRegistration() throws {
    var mac = keeper()
    XCTAssertTrue(mac.choose(.receive))
    try withoutWrites { XCTAssertFalse(mac.choose(.decline)) }
    mac.use(registration: nil)
    XCTAssertFalse(mac.choose(.decline))
    XCTAssertNil(mac.receipt)
    XCTAssertEqual(store().choice(for: "aaaa"), .receive)
    mac.use(registration: "aaaa")
    stopped(mac)
    XCTAssertTrue(mac.choose(.decline))
    XCTAssertEqual(keeper().value, .decline)
  }
}
