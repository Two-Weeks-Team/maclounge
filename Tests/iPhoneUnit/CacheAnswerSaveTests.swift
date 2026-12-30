import Foundation
import MacLoungeKit
import XCTest

/// A first answer or a Put Back is sent only once this iPhone saved it. A tap that could not be saved is not kept to send
/// later, a lost reply sends only the saved answer again, and only a new tap on what is still open saves again.
final class CacheAnswerSaveTests: XCTestCase {
  private let id = UUID(), look = UUID()
  private let rows = [CacheOutcome.Folder(name: "U", state: .moved),
                      CacheOutcome.Folder(name: "Demo/Build/Generated/V", state: .moved)]

  private func roundTrip<T: Codable>(_ value: T) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
  }

  private func offer(_ id: UUID? = nil, revision: Int = 1) -> CacheOffer {
    CacheOffer(id: id ?? self.id, target: "token", revision: revision, project: "Demo", kind: "Test", allocated: 800,
               lastChanged: nil, expires: Date(timeIntervalSinceNow: 600), secondsLeft: 600)
  }

  private func poll(offer: CacheOffer? = nil, outcome: CacheOutcome? = nil, view: CacheReturnView? = nil,
                    share: Bool? = true) throws -> MacPoll {
    try roundTrip(MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                          receipt: nil, phoneSharing: .receive, cacheOffer: offer, cacheOutcome: outcome,
                          cacheShared: share, cacheReturn: view))
  }

  /// What the next reply to the Mac carries, built the way PhoneLink builds it.
  private func reply(_ phone: inout PhoneCacheChoice, now: Double,
                     persist: (CacheDecision.Saved) -> Bool = { _ in true }) throws -> PhoneStatus {
    let request = phone.outbound(registration: "P", now: { now }, persist: persist)
    return try roundTrip(PhoneStatus(action: nil, cacheAnswer: phone.cache.answer, cacheReturn: request))
  }

  private func offered(_ shown: CacheOffer? = nil) throws -> PhoneCacheChoice {
    var phone = PhoneCacheChoice(registration: "P")
    phone.receive(try poll(offer: shown ?? offer()), now: 1, continuous: true)
    return phone
  }

  func testOpenedReviewOnlyUsesEvidenceFromItsCurrentSessionAndDeadline() throws {
    let card = offer()
    let shown = try offered(card)
    let review = PhoneCacheChoice.Review(offer: card, session: shown.session)
    XCTAssertEqual(shown.currentOffer(for: review, now: 600)?.id, card.id)
    XCTAssertNil(shown.currentOffer(for: review, now: 601))
    for next in [offer(UUID()), offer(revision: 2)] {
      var phone = shown
      phone.receive(try poll(offer: next), now: 2, continuous: true)
      XCTAssertNil(phone.currentOffer(for: review, now: 3))
      XCTAssertNil(try reply(&phone, now: 3).cacheAnswer)
    }
    var paused = shown
    paused.pause(now: 2)
    var other = PhoneCacheChoice(registration: "Q")
    other.receive(try poll(offer: card), now: 2, continuous: true)
    for var phone in [paused, other] {
      phone.receive(try poll(offer: card), now: 3, continuous: true)
      XCTAssertEqual(phone.cache.offer?.id, card.id)
      XCTAssertNil(phone.currentOffer(for: review, now: 4))
      XCTAssertNil(phone.cache.answer)
    }
  }

  func testReappearingOfferNeedsANewReviewAfterLosingTheLinkOrProject() throws {
    let card = offer()
    let original = try offered(card)
    let review = PhoneCacheChoice.Review(offer: card, session: original.session)
    for event in ["disconnect", "route", "pending", "missing", "pause", "replaced"] {
      var phone = original
      switch event {
      case "disconnect": phone.disconnect()
      case "route": phone.receive(try poll(offer: card), now: 2, continuous: false)
      case "pending": phone.receive(try poll(offer: card), now: 2, continuous: true, settingsSettled: false)
      case "missing": phone.receive(try poll(), now: 2, continuous: true)
      case "pause": phone.receive(try poll(share: false), now: 2, continuous: true)
      default: phone.receive(try poll(offer: offer(revision: 2)), now: 2, continuous: true)
      }
      phone.receive(try poll(offer: card), now: 3, continuous: true)
      XCTAssertNil(phone.currentOffer(for: review, now: 4), event)
      XCTAssertNil(try reply(&phone, now: 4).cacheAnswer, event)
      let reopened = PhoneCacheChoice.Review(offer: card, session: phone.session)
      XCTAssertEqual(phone.currentOffer(for: reopened, now: 4)?.id, card.id, event)
    }
  }

  func testAFirstAnswerThatCouldNotBeSavedIsNeitherKeptNorSent() throws {
    for approve in [true, false] {
      var phone = try offered()
      var written: [CacheDecision.Saved] = []
      XCTAssertFalse(phone.answer(offer(), approve: approve, now: 2) { written.append($0); return false })
      XCTAssertEqual(written.count, 1, "The save was tried once, with the answer in it.")
      XCTAssertNotNil(written.first?.answer)
      XCTAssertNil(phone.cache.answer, "Nothing unsaved is kept.")
      XCTAssertEqual(phone.answerUnsaved(offer()), approve, "The board says which choice was not saved.")
      // The Mac asks again and again: nothing unsaved goes out, and nothing tries to save it on its own.
      for n in 3...6 {
        phone.receive(try poll(offer: offer()), now: Double(n), continuous: true)
        XCTAssertNil(try reply(&phone, now: Double(n)) { written.append($0); return true }.cacheAnswer)
      }
      XCTAssertEqual(written.count, 1, "No later reply saves or sends the tap.")
      XCTAssertEqual(phone.answerUnsaved(offer()), approve, "The notice stays while the offer is open.")
      // A relaunch only has what was saved before the tap.
      var reopened = PhoneCacheChoice(registration: "P", restoring: CacheDecision.Saved())
      reopened.receive(try poll(offer: offer()), now: 7, continuous: true)
      XCTAssertNil(try reply(&reopened, now: 7).cacheAnswer)
      XCTAssertNil(reopened.answerUnsaved(offer()))
    }
  }

  func testOnlyANewTapOnTheOpenOfferSavesAndSendsIt() throws {
    var phone = try offered()
    XCTAssertFalse(phone.answer(offer(), approve: true, now: 2) { _ in false })
    var saved: CacheDecision.Saved?
    XCTAssertTrue(phone.answer(offer(), approve: true, now: 3) { saved = $0; return true })
    let answer = CacheAnswer(offer: id, target: "token", revision: 1, approve: true)
    XCTAssertEqual(saved?.answer, answer)
    XCTAssertNil(phone.answerUnsaved(offer()))
    XCTAssertEqual(try reply(&phone, now: 4).cacheAnswer, answer)
    // A new tap with a changed mind after a failure saves that one, not the earlier.
    var other = try offered()
    XCTAssertFalse(other.answer(offer(), approve: true, now: 2) { _ in false })
    XCTAssertTrue(other.answer(offer(), approve: false, now: 3) { _ in true })
    XCTAssertEqual(try reply(&other, now: 4).cacheAnswer?.approve, false)
  }

  func testTheNoticeEndsWithTheOfferAndNothingIsSentForAnotherOne() throws {
    // Taken back on the Mac.
    var gone = try offered()
    XCTAssertFalse(gone.answer(offer(), approve: true, now: 2) { _ in false })
    gone.receive(try poll(), now: 3, continuous: true)
    XCTAssertNil(gone.answerUnsaved(offer()))
    XCTAssertNil(try reply(&gone, now: 3).cacheAnswer)
    // Replaced by another offer, or the same folder offered for a new revision.
    for next in [offer(UUID()), offer(revision: 2)] {
      var replaced = try offered()
      XCTAssertFalse(replaced.answer(offer(), approve: true, now: 2) { _ in false })
      replaced.receive(try poll(offer: next), now: 3, continuous: true)
      XCTAssertNil(replaced.answerUnsaved(offer()))
      XCTAssertNil(replaced.answerUnsaved(next))
      XCTAssertNil(try reply(&replaced, now: 3).cacheAnswer)
      // The earlier tap cannot answer the new offer.
      XCTAssertFalse(replaced.answer(offer(), approve: true, now: 4) { _ in true })
      XCTAssertNil(replaced.cache.answer)
    }
    // A late outcome for an earlier offer creates no answer and no notice.
    var late = try offered()
    XCTAssertFalse(late.answer(offer(), approve: true, now: 2) { _ in false })
    late.receive(try poll(offer: offer(), outcome: CacheOutcome(offer: UUID(), state: .moved, planned: 1, moved: 1)),
                 now: 3, continuous: true)
    XCTAssertNil(try reply(&late, now: 3).cacheAnswer)
    XCTAssertNil(late.cache.outcome, "An outcome for an offer this iPhone never answered is not shown.")
    // Sharing stops, or another registration: the notice ends with what it was about.
    var stopped = try offered()
    XCTAssertFalse(stopped.answer(offer(), approve: true, now: 2) { _ in false })
    stopped.receive(try poll(share: false), now: 3, continuous: false)
    XCTAssertNil(stopped.answerUnsaved(offer()))
    XCTAssertNil(PhoneCacheChoice(registration: "Q").answerUnsaved(offer()))
  }

  func testALostReplySendsOnlyTheSavedAnswerAgain() throws {
    var phone = try offered()
    var saved: CacheDecision.Saved?
    XCTAssertTrue(phone.answer(offer(), approve: true, now: 2) { saved = $0; return true })
    let answer = try XCTUnwrap(phone.cache.answer)
    let working = try poll(outcome: CacheOutcome(offer: id, state: .working))
    for n in 3...5 {
      phone.receive(working, now: Double(n), continuous: true)
      XCTAssertEqual(try reply(&phone, now: Double(n)).cacheAnswer, answer, "The same answer, until the Mac names it.")
    }
    var reopened = PhoneCacheChoice(registration: "P", restoring: try XCTUnwrap(saved))
    reopened.receive(working, now: 6, continuous: true)
    XCTAssertEqual(try reply(&reopened, now: 6).cacheAnswer, answer)
    // The Mac's outcome for it ends the answer; a repeat of it makes nothing new.
    let done = try poll(outcome: CacheOutcome(offer: id, state: .moved, planned: 2, moved: 2, folders: rows))
    reopened.receive(done, now: 7, continuous: true)
    XCTAssertNil(try reply(&reopened, now: 7).cacheAnswer)
    reopened.receive(done, now: 8, continuous: true)
    XCTAssertNil(try reply(&reopened, now: 8).cacheAnswer)
  }

  private func movedWithLook() throws -> PhoneCacheChoice {
    var phone = try offered()
    XCTAssertTrue(phone.answer(offer(), approve: true, now: 2) { _ in true })
    phone.receive(try poll(outcome: CacheOutcome(offer: id, state: .moved, planned: 2, moved: 2, folders: rows)),
                  now: 3, continuous: true)
    let view = CacheReturnView(offer: id, look: look, generation: 0, inFlight: false, folders: rows)
    phone.receive(try poll(view: view), now: 4, continuous: true)
    XCTAssertTrue(phone.cache.canPutBack(1))
    return phone
  }

  func testAPutBackThatCouldNotBeSavedIsNotSentUntilTappedAgain() throws {
    var phone = try movedWithLook()
    var written: [CacheDecision.Saved] = []
    XCTAssertFalse(phone.putBack(1) { written.append($0); return false })
    XCTAssertEqual(written.first?.returning?.choice?.indices, [1], "The save was tried with the choice in it.")
    XCTAssertNil(phone.cache.returning?.choice)
    let outcome = try XCTUnwrap(phone.cache.outcome)
    XCTAssertEqual(phone.putBackUnsaved(outcome), rows[1])
    XCTAssertTrue(phone.cache.canPutBack(1), "Put Back can be tapped again.")
    let view = CacheReturnView(offer: id, look: look, generation: 0, inFlight: false, folders: rows)
    for n in 5...7 {
      phone.receive(try poll(view: view), now: Double(n), continuous: true)
      XCTAssertNil(try reply(&phone, now: Double(n)).cacheReturn?.choice, "Nothing unsaved is sent.")
    }
    XCTAssertEqual(phone.putBackUnsaved(outcome), rows[1])
    XCTAssertTrue(phone.putBack(1) { _ in true })
    XCTAssertNil(phone.putBackUnsaved(outcome))
    XCTAssertEqual(try reply(&phone, now: 8).cacheReturn?.choice?.indices, [1])
    // The original move is kept as it was.
    XCTAssertEqual(phone.cache.outcome?.folders?.map(\.name), rows.map(\.name))
  }

  func testTheSeparateChoiceStillNeedsItsOwnSave() throws {
    var phone = try movedWithLook()
    XCTAssertFalse(phone.putBack(1) { _ in false })
    // A failed Put Back does not answer anything else, and the separate choice is not offered by it.
    XCTAssertNil(phone.question(now: 5))
    XCTAssertNil(try reply(&phone, now: 5).cacheReturn?.second)
  }
  private func settings(_ question: UUID, reading: [String], paused: Bool = false, unsaved: Bool = false,
                        stop: Bool = false, share: PhoneSharing = .receive,
                        offer: CacheOffer? = nil, view: CacheReturnView? = nil) -> MacPoll {
    MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
            receipt: nil, phoneSharing: share, sharingRevision: look, sharingStopPending: stop,
            projectQuestion: .init(id: question, projects: [.init(id: "a", name: "A"), .init(id: "b", name: "B")],
                                   reading: reading, asking: [], unsaved: unsaved, paused: paused),
            cacheOffer: offer, cacheShared: true, cacheReturn: view)
  }

  func testOnlyCurrentSettingsCanCarryAnUnconfirmedMoveAfterRelaunch() throws {
    let question = UUID()
    let offered = settings(question, reading: ["a"], offer: offer())
    var first = PhoneCacheChoice(registration: "P")
    first.receive(offered, now: 1, continuous: true)
    var saved: CacheDecision.Saved?
    XCTAssertTrue(first.answer(offer(), approve: true, now: 2) { saved = $0; return true })
    let checkpoint = try roundTrip(try XCTUnwrap(saved))
    for poll in [settings(question, reading: [], offer: offer()),
                 settings(question, reading: ["a"], paused: true, offer: offer()),
                 settings(question, reading: ["a"], unsaved: true, offer: offer()),
                 settings(question, reading: ["a"], stop: true, offer: offer()),
                 settings(question, reading: ["a"], share: .decline, offer: offer()),
                 settings(question, reading: ["a"], share: .unreadable, offer: offer())] {
      var phone = PhoneCacheChoice(registration: "P", restoring: checkpoint)
      phone.receive(poll, now: 3, continuous: true)
      XCTAssertNil(phone.cache.offer)
      let off = try reply(&phone, now: 3)
      XCTAssertNil(off.cacheAnswer)
      XCTAssertNil(off.cacheReturn)
      phone.receive(offered, now: 4, continuous: true)
      XCTAssertNil(try reply(&phone, now: 4).cacheAnswer)
    }
    for changed in [settings(UUID(), reading: ["a"]), settings(question, reading: ["b"])] {
      var phone = PhoneCacheChoice(registration: "P", restoring: checkpoint)
      phone.receive(changed, now: 3, continuous: true)
      XCTAssertNil(try reply(&phone, now: 3).cacheAnswer)
    }
    var same = PhoneCacheChoice(registration: "P", restoring: checkpoint)
    same.receive(offered, now: 3, continuous: true)
    XCTAssertEqual(try reply(&same, now: 3).cacheAnswer, first.cache.answer)
  }

  func testReadPauseRetiresPutBackAndTheOpenConfirmationEvenOnTheSameLook() throws {
    let view = CacheReturnView(offer: id, look: look, generation: 0, inFlight: false, folders: rows)
    let q = UUID()
    for saveFirst in [false, true] {
      var phone = try movedWithLook()
      phone.receive(settings(q, reading: ["a"], view: view), now: 5, continuous: true)
      let ask = try XCTUnwrap(phone.askPutBack(1))
      if saveFirst { XCTAssertTrue(phone.putBack(ask) { _ in true }) }
      phone.receive(settings(q, reading: [], unsaved: true, view: view), now: 6, continuous: true)
      XCTAssertNil(try reply(&phone, now: 6).cacheReturn)
      XCTAssertNil(phone.cache.returned)
      phone.receive(settings(UUID(), reading: ["a"], view: view), now: 7, continuous: true)
      XCTAssertNil(try reply(&phone, now: 7).cacheReturn?.choice)
      XCTAssertFalse(phone.putBack(ask) { _ in XCTFail("An old confirmation must not write"); return true })
      let fresh = try XCTUnwrap(phone.askPutBack(1))
      XCTAssertTrue(phone.putBack(fresh) { _ in true })
      XCTAssertEqual(try reply(&phone, now: 8).cacheReturn?.choice?.indices, [1])
    }
  }

}
