import Foundation
import MacLoungeKit
import XCTest

final class PhoneSharingRestartTests: XCTestCase {
  private var folder: URL!
  private var file: URL { folder.appendingPathComponent(PhoneSharingStore.fileName) }
  private var store: PhoneSharingStore { PhoneSharingStore(folder: folder) }
  private let fm = FileManager.default

  override func setUpWithError() throws {
    let temporary = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
      ?? fm.temporaryDirectory
    folder = temporary.appendingPathComponent("SharingRestart-\(UUID().uuidString)")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }

  override func tearDownWithError() throws {
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try fm.removeItem(at: folder)
  }

  private func start(_ tag: String = "P") -> PhoneSharingKeeper {
    var keeper = PhoneSharingKeeper(startingMacWith: store)
    keeper.use(registration: tag)
    return keeper
  }

  private func readOnly(_ block: () throws -> Void) throws {
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
    XCTAssertFalse(fm.isWritableFile(atPath: folder.path))
    try block()
  }

  private func held(_ keeper: PhoneSharingKeeper, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(keeper.value, .unreadable, file: file, line: line)
    XCTAssertFalse(keeper.value.sends || keeper.value.asks, file: file, line: line)
    XCTAssertNotNil(keeper.stopRetryID, file: file, line: line)
  }

  func testNormalQuitCarriesOnlyTheSameRegistrationsSavedChoice() throws {
    var mac = start()
    XCTAssertEqual(mac.value, .notAsked)
    XCTAssertFalse(fm.fileExists(atPath: file.path))
    XCTAssertTrue(mac.choose(.receive))
    XCTAssertTrue(mac.value.sends)
    XCTAssertFalse(store.choice(for: "P").sends)
    let active = try Data(contentsOf: file)
    mac.use(registration: "P")
    XCTAssertTrue(mac.value.sends)
    XCTAssertEqual(try Data(contentsOf: file), active)
    XCTAssertTrue(mac.finish())
    XCTAssertFalse(mac.value.sends)
    XCTAssertEqual(store.choice(for: "P"), .receive)
    XCTAssertEqual(start("Q").value, .notAsked)
    for _ in 0..<2 {
      var again = start()
      XCTAssertTrue(again.value.sends)
      XCTAssertNotEqual(try Data(contentsOf: file), active)
      XCTAssertTrue(again.finish())
    }
    XCTAssertEqual(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber, 0o600)
  }

  func testFailedStopCannotPromoteTheOldChoiceOnQuitEvenWhenWritesReturn() throws {
    var mac = start()
    XCTAssertTrue(mac.choose(.receive))
    let active = try Data(contentsOf: file)
    try readOnly {
      XCTAssertFalse(mac.choose(.decline))
      XCTAssertTrue(mac.failed)
      XCTAssertFalse(mac.couldResumeAfterQuit)
      XCTAssertEqual(mac.value, .decline)
    }
    mac.use(registration: "P")
    XCTAssertFalse(mac.finish())
    XCTAssertEqual(try Data(contentsOf: file), active)
    var next = start()
    held(next)
    XCTAssertFalse(next.couldResumeAfterQuit)
    XCTAssertFalse(next.finish())
    held(start())
    XCTAssertEqual(try Data(contentsOf: file), active)
  }

  func testInterruptedRunIsNotADeclineAndCanBeResolvedWithoutEnabling() throws {
    var first = start()
    XCTAssertTrue(first.choose(.receive))
    let active = try Data(contentsOf: file)
    var next = start()
    held(next)
    XCTAssertFalse(next.failed)
    XCTAssertEqual(try Data(contentsOf: file), active)
    let ticket = try XCTUnwrap(next.stopRetryID)
    next.use(registration: "Q")
    XCTAssertEqual(next.value, .notAsked)
    XCTAssertNil(next.stopRetryID)
    next.use(registration: "P")
    held(next)
    XCTAssertNotEqual(next.stopRetryID, ticket)
    XCTAssertTrue(next.choose(.decline))
    XCTAssertFalse(first.finish(), "An old process must not replace a newer stop.")
    XCTAssertEqual(start().value, .decline)
  }

  func testExplicitStopRetryAndNewPermissionSurviveNormalQuit() throws {
    var mac = start()
    XCTAssertTrue(mac.choose(.receive))
    try readOnly { XCTAssertFalse(mac.choose(.decline)) }
    XCTAssertTrue(mac.choose(.decline))
    XCTAssertNil(mac.stopRetryID)
    XCTAssertTrue(mac.finish())
    var again = start()
    XCTAssertEqual(again.value, .decline)
    XCTAssertTrue(again.choose(.receive))
    XCTAssertTrue(again.value.sends)
    XCTAssertTrue(again.finish())
    XCTAssertTrue(start().value.sends)
  }

  func testSavedRefusalNeedsNoQuitCallbackAndSurvivesAFailedEnable() throws {
    var mac = start()
    XCTAssertTrue(mac.choose(.receive))
    XCTAssertTrue(mac.choose(.decline))
    let refusal = try Data(contentsOf: file)
    var reopened = start()
    XCTAssertEqual(reopened.value, .decline)
    try readOnly { XCTAssertFalse(reopened.choose(.receive)) }
    XCTAssertNil(reopened.stopRetryID)
    XCTAssertFalse(reopened.finish())
    XCTAssertEqual(try Data(contentsOf: file), refusal)
    XCTAssertEqual(start().value, .decline)
  }

  func testConfirmationWriteFailureAndReplacementAreNotCleanQuits() throws {
    var mac = start()
    XCTAssertTrue(mac.choose(.receive))
    try readOnly { XCTAssertFalse(mac.finish()) }
    held(start())
    var next = start()
    XCTAssertTrue(next.choose(.receive))
    let broken = Data("not the active choice".utf8)
    try broken.write(to: file)
    XCTAssertFalse(next.finish())
    XCTAssertEqual(try Data(contentsOf: file), broken)
    held(start())
  }

  func testFailedStartCannotSendOrSilentlyResumeOnReconnect() throws {
    var old = start()
    XCTAssertTrue(old.choose(.receive))
    XCTAssertTrue(old.finish())
    var next = PhoneSharingKeeper(startingMacWith: store)
    try readOnly {
      next.use(registration: "P")
      held(next)
      XCTAssertTrue(next.couldResumeAfterQuit)
    }
    next.use(registration: "P")
    held(next)
    XCTAssertTrue(next.choose(.receive))
    XCTAssertTrue(next.value.sends)
    XCTAssertFalse(next.couldResumeAfterQuit)
    XCTAssertTrue(next.finish())
  }

  func testNoDurableEvidenceWhenTheFirstWriteAndTheExplicitStopBothFail() throws {
    var original = start()
    XCTAssertTrue(original.choose(.receive))
    XCTAssertTrue(original.finish())
    let before = try Data(contentsOf: file)
    try readOnly {
      var next = start()
      held(next)
      XCTAssertFalse(next.choose(.decline))
      XCTAssertTrue(next.couldResumeAfterQuit)
      XCTAssertFalse(next.finish())
      XCTAssertEqual(try Data(contentsOf: file), before)
    }
    // There was no protected run on disk. An earlier normal quit is still the only evidence.
    XCTAssertEqual(try Data(contentsOf: file), before)
  }

  func testNormalQuitAfterStorageRecoversDoesNotReopenAnUnsavedStop() throws {
    var first = start()
    XCTAssertTrue(first.choose(.receive))
    XCTAssertTrue(first.finish())
    var mac = PhoneSharingKeeper(startingMacWith: store)
    try readOnly {
      mac.use(registration: "P")
      held(mac)
      XCTAssertFalse(mac.choose(.decline))
      XCTAssertTrue(mac.couldResumeAfterQuit)
      XCTAssertTrue(mac.failed)
      XCTAssertFalse(mac.value.sends)
    }
    // Storage is back at the ordinary quit boundary. Do not fabricate a saved decline.
    XCTAssertFalse(mac.finish())
    var reopened = start()
    held(reopened)
    XCTAssertTrue(reopened.choose(.decline))
    XCTAssertTrue(reopened.finish())
    XCTAssertEqual(start().value, .decline)
  }

  func testQuitCannotInvalidateAReplacementAfterAFailedStart() throws {
    var mac = start()
    XCTAssertTrue(mac.choose(.receive))
    XCTAssertTrue(mac.finish())
    var failed = PhoneSharingKeeper(startingMacWith: store)
    try readOnly {
      failed.use(registration: "P")
      XCTAssertFalse(failed.choose(.decline))
    }
    var newer = start()
    XCTAssertTrue(newer.finish())
    let data = try Data(contentsOf: file)
    XCTAssertFalse(failed.finish())
    XCTAssertEqual(try Data(contentsOf: file), data)
    XCTAssertTrue(start().value.sends)
  }

  func testOldAnswerCannotReplaceANewerStop() throws {
    var mac = start()
    let allow = SharingAnswer(choice: .receive)
    let stop = SharingAnswer(choice: .decline)
    mac.receive(allow)
    mac.receive(stop)
    let saved = try Data(contentsOf: file)
    mac.receive(allow)
    XCTAssertEqual(mac.value, .decline)
    XCTAssertEqual(try Data(contentsOf: file), saved)
    XCTAssertTrue(mac.finish())
    XCTAssertEqual(start().value, .decline)
  }

  func testAnInFlightPhoneEnableCannotOverrideANewerMacStop() throws {
    var mac = start()
    var phone = PhoneSharingRetry()
    phone.receive(mac.value, receipt: mac.receipt, registration: "P", continuous: false, revision: mac.revision)
    XCTAssertTrue(phone.choose(.receive, registration: "P"))
    let answer = try XCTUnwrap(phone.outbound(registration: "P"))
    XCTAssertTrue(mac.choose(.decline))
    mac.receive(answer)
    XCTAssertFalse(mac.value.sends)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: answer.id, saved: false))
    phone.receive(mac.value, receipt: mac.receipt, registration: "P", continuous: true, revision: mac.revision)
    XCTAssertEqual(phone.current, .decline)
    XCTAssertNil(phone.outbound(registration: "P"))
    XCTAssertTrue(mac.finish())
    XCTAssertEqual(start().value, .decline)
  }

  func testOnlyTheCurrentPollCanChangeSharingAfterRelaunch() throws {
    var mac = start()
    var phone = PhoneSharingRetry()
    func poll() throws -> SharingAnswer? {
      let frame = MacPoll(metrics: Metrics(cpuPercent: 0, memoryUsed: 1, memoryTotal: 2, diskFree: nil),
                          receipt: nil, phoneSharing: mac.value, sharingReceipt: mac.receipt,
                          sharingRevision: mac.revision).fittingRoom()
      let decoder = JSONDecoder()
      let current = try decoder.decode(MacPoll.self, from: JSONEncoder().encode(frame))
      phone.receive(current.phoneSharing, receipt: current.sharingReceipt, registration: "P",
                    continuous: true, revision: current.sharingRevision)
      let status = PhoneStatus(action: nil, sharingAnswer: phone.outbound(registration: "P"))
      return try decoder.decode(PhoneStatus.self, from: JSONEncoder().encode(status)).sharingAnswer
    }
    XCTAssertNil(try poll())
    XCTAssertTrue(phone.choose(.receive, registration: "P"))
    let allow = try XCTUnwrap(poll())
    XCTAssertEqual(allow.revision, mac.revision)
    mac.receive(allow)
    XCTAssertTrue(mac.value.sends)
    XCTAssertNil(try poll())
    XCTAssertTrue(phone.choose(.decline, registration: "P"))
    let stop = try XCTUnwrap(poll())
    mac.receive(stop)
    XCTAssertTrue(mac.finish())
    mac = start()
    XCTAssertNil(try poll(), "The saved stop receipt survived a lost reply.")
    XCTAssertEqual(phone.current, .decline)
    XCTAssertNil(phone.problem)
    let bytes = try Data(contentsOf: file)
    mac.receive(allow)
    XCTAssertEqual(mac.value, .decline)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    mac.use(registration: "Q")
    mac.receive(allow)
    XCTAssertEqual(mac.value, .notAsked)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }

  func testLegacyPermissionNeedsOneConfirmationButRefusalAndNewRegistrationDoNot() throws {
    let receipt = UUID()
    try store.save(.receive, for: "P", answer: receipt)
    let legacy = try Data(contentsOf: file)
    var adopted = start()
    held(adopted)
    XCTAssertEqual(adopted.receipt?.id, receipt)
    XCTAssertEqual(try Data(contentsOf: file), legacy)
    XCTAssertEqual(start("Q").value, .notAsked)
    XCTAssertTrue(adopted.choose(.receive))
    XCTAssertTrue(adopted.finish())
    XCTAssertTrue(start().value.sends)
    try store.save(.decline, for: "P")
    XCTAssertEqual(start().value, .decline)
  }

  func testInvalidOrMismatchedRunCannotReopenAndIsNotRepairedByQuit() throws {
    for text in [
      "not json",
      #"{"registration":"P","choice":"receive","receiving":{}}"#,
      #"{"registration":"P","choice":"receive","receiving":{"id":"00000000-0000-4000-8000-000000000004","completed":false}}"#,
      #"{"registration":"P","choice":"unreadable","receiving":{"id":"00000000-0000-4000-8000-000000000004","completed":true}}"#,
    ] {
      let data = Data(text.utf8)
      try data.write(to: file)
      var mac = start()
      held(mac)
      XCTAssertFalse(mac.finish())
      XCTAssertEqual(try Data(contentsOf: file), data)
    }
  }

  func testQuitSealsTheKeeperBeforeLateCallbacks() throws {
    var mac = start()
    XCTAssertTrue(mac.choose(.receive))
    XCTAssertTrue(mac.finish())
    let closed = try Data(contentsOf: file)
    XCTAssertFalse(mac.choose(.decline))
    mac.use(registration: "P")
    XCTAssertFalse(mac.choose(.receive))
    XCTAssertFalse(mac.value.sends || mac.value.asks)
    XCTAssertEqual(try Data(contentsOf: file), closed)
  }

  func testSavingOffOnMacAfterAPhoneFailureClearsOnlyTheOutstandingWarning() throws {
    var mac = start()
    XCTAssertTrue(mac.choose(.receive))
    var phone = PhoneSharingRetry()
    func update() {
      phone.receive(mac.value, receipt: mac.receipt, registration: "P", continuous: true,
                    revision: mac.revision, stopPending: mac.stopRetryID != nil)
    }
    update()
    XCTAssertTrue(phone.choose(.decline, registration: "P"))
    let answer = try XCTUnwrap(phone.outbound(registration: "P"))
    try readOnly { mac.receive(answer) }
    update()
    let retry = try XCTUnwrap(phone.retryID)
    XCTAssertTrue(phone.unsaved)
    XCTAssertTrue(mac.choose(.decline))
    XCTAssertFalse(try XCTUnwrap(mac.receipt).saved, "The iPhone write itself still failed.")
    update()
    XCTAssertEqual(phone.current, .decline)
    XCTAssertNil(phone.problem)
    XCTAssertFalse(phone.retryStop(retry, registration: "P"))
    XCTAssertNil(phone.outbound(registration: "P"))
    XCTAssertTrue(mac.finish())
    XCTAssertEqual(start().value, .decline)
  }

  func testLastLegacyReceiptIsStillRecognisedAfterStartingAndSavingAnotherAnswer() throws {
    var mac = start()
    let allow = SharingAnswer(choice: .receive)
    mac.receive(allow)
    XCTAssertTrue(mac.finish())
    mac = start()
    mac.receive(SharingAnswer(choice: .decline))
    let off = try Data(contentsOf: file)
    mac.receive(allow)
    XCTAssertFalse(mac.value.sends)
    XCTAssertEqual(try Data(contentsOf: file), off)
  }

  func testOlderPhoneReplyToAPollBeforeTheLocalStopIsNotANewChoice() throws {
    var mac = start()
    let poll = mac.revision
    let old = SharingAnswer(choice: .receive)
    XCTAssertTrue(mac.choose(.decline))
    mac.receive(old, respondingTo: poll)
    XCTAssertEqual(mac.receipt, SharingReceipt(id: old.id, saved: false))
    XCTAssertFalse(mac.value.sends)
    mac.receive(old, respondingTo: mac.revision)
    XCTAssertFalse(mac.value.sends)
    mac.receive(SharingAnswer(choice: .receive), respondingTo: mac.revision)
    XCTAssertTrue(mac.value.sends)
  }
}
