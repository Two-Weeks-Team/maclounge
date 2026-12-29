import Foundation
import MacLoungeKit
import XCTest

/// Put Back puts back the folder its question showed, on the Mac's look it was asked on. When the look, the connection
/// or the registration changed while the question was open, confirming saves and sends nothing: the user chooses again
/// on what is shown now. A choice already saved and sent is not made twice.
final class CachePutBackAskTests: XCTestCase {
  private let id = UUID(), look = UUID()
  private let rows = [CacheOutcome.Folder(name: "U", state: .moved),
                      CacheOutcome.Folder(name: "Demo/Build/Generated/V", state: .moved)]

  private func roundTrip<T: Codable>(_ value: T) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
  }

  private var offer: CacheOffer {
    CacheOffer(id: id, target: "token", revision: 1, project: "Demo", kind: "Test", allocated: 800,
               lastChanged: nil, expires: Date(timeIntervalSinceNow: 600), secondsLeft: 600)
  }

  private func poll(offer: CacheOffer? = nil, outcome: CacheOutcome? = nil, view: CacheReturnView? = nil) throws -> MacPoll {
    try roundTrip(MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                          receipt: nil, phoneSharing: .receive, cacheOffer: offer, cacheOutcome: outcome,
                          cacheShared: true, cacheReturn: view))
  }

  private func view(_ look: UUID? = nil, generation: Int = 0, _ folders: [CacheOutcome.Folder]? = nil) -> CacheReturnView {
    CacheReturnView(offer: id, look: look ?? self.look, generation: generation, inFlight: false, folders: folders ?? rows)
  }

  private func sent(_ phone: inout PhoneCacheChoice, registration: String = "P", now: Double) -> CacheReturnRequest.Choice? {
    phone.outbound(registration: registration, now: { now }, persist: { _ in true })?.choice
  }

  private func asked(registration: String = "P") throws -> (PhoneCacheChoice, PhoneCacheChoice.PutBackAsk) {
    var phone = PhoneCacheChoice(registration: registration)
    phone.receive(try poll(offer: offer), now: 1, continuous: true)
    XCTAssertTrue(phone.answer(offer, approve: true, now: 2) { _ in true })
    phone.receive(try poll(outcome: CacheOutcome(offer: id, state: .moved, planned: 2, moved: 2, folders: rows)),
                  now: 3, continuous: true)
    phone.receive(try poll(view: view()), now: 4, continuous: true)
    let ask = try XCTUnwrap(phone.askPutBack(1))
    XCTAssertEqual(ask.row.folder, rows[1])
    return (phone, ask)
  }

  /// Each change shown while the question is open: a newer generation, a new look after a reconnect, or the same
  /// folder already put back.
  func testAQuestionAnsweredAfterTheMacsLookChangedSavesAndSendsNothing() throws {
    let changes: [(String, CacheReturnView)] = [
      ("newer generation", view(generation: 1)),
      ("new look", view(UUID())),
      ("already put back", view(generation: 1, [rows[0], .init(name: rows[1].name, state: .putBack)])),
    ]
    for (change, next) in changes {
      var (phone, ask) = try asked()
      phone.receive(try poll(view: next), now: 5, continuous: true)
      var writes = 0
      XCTAssertFalse(phone.putBack(ask) { _ in writes += 1; return true }, change)
      XCTAssertEqual(writes, 0, "Nothing is saved: \(change).")
      XCTAssertNil(phone.cache.returning?.choice, change)
      XCTAssertNil(sent(&phone, now: 6), "Nothing is sent: \(change).")
      XCTAssertEqual(phone.putBackChanged, id, "The board says to choose again: \(change).")
      XCTAssertNil(phone.putBackUnsaved(try XCTUnwrap(phone.cache.outcome)))
      // A new tap on what is shown now asks again, on the latest look.
      if let again = phone.askPutBack(1) {
        XCTAssertNil(phone.putBackChanged, "A new question ends the notice.")
        XCTAssertEqual(again.row.look, next.look)
        XCTAssertEqual(again.row.generation, next.generation)
        XCTAssertTrue(phone.putBack(again) { _ in true }, change)
        XCTAssertEqual(sent(&phone, now: 7), .init(look: next.look, generation: next.generation, indices: [1]))
      } else {
        XCTAssertEqual(change, "already put back", "Only a folder no longer in the Trash can't be asked again.")
      }
    }
  }

  /// A look naming other folders than the original move is never shown under those names. The move is not shown
  /// either until the Mac sends a look that matches it, so the open question saves and sends nothing.
  func testALookWithOtherFoldersShowsNothingAndTheQuestionSendsNothing() throws {
    var (phone, ask) = try asked()
    phone.receive(try poll(view: view(generation: 1, [rows[0], .init(name: "Demo/Build/Other", state: .moved)])),
                  now: 5, continuous: true)
    XCTAssertEqual(phone.cache.returned, view(), "The other rows are not taken.")
    XCTAssertNil(phone.cache.outcome, "Nothing is shown from that poll.")
    var writes = 0
    XCTAssertFalse(phone.putBack(ask) { _ in writes += 1; return true })
    XCTAssertEqual(writes, 0)
    XCTAssertNil(sent(&phone, now: 6))
  }

  /// The connection broke and came back with the same look while the question was open.
  func testAQuestionAskedBeforeTheConnectionBrokeIsNotConfirmedAfterIt() throws {
    var (phone, ask) = try asked()
    phone.receive(try poll(view: view()), now: 5, continuous: false)
    phone.receive(try poll(view: view()), now: 6, continuous: true)
    XCTAssertTrue(phone.cache.stillShows(ask.row), "The Mac's look is the same.")
    var writes = 0
    XCTAssertFalse(phone.putBack(ask) { _ in writes += 1; return true })
    XCTAssertEqual(writes, 0)
    XCTAssertNil(sent(&phone, now: 7))
    XCTAssertEqual(phone.putBackChanged, id)
  }

  /// The question was asked on another registration.
  func testAQuestionFromAnotherRegistrationIsNotConfirmed() throws {
    let (_, ask) = try asked(registration: "P")
    var (other, _) = try asked(registration: "Q")
    var writes = 0
    XCTAssertFalse(other.putBack(ask) { _ in writes += 1; return true })
    XCTAssertEqual(writes, 0)
    XCTAssertNil(sent(&other, registration: "Q", now: 7))
  }

  /// Unchanged, it is saved and sent once. Confirming the same question again makes nothing new and tells nothing.
  func testAnUnchangedQuestionIsSavedAndSentOnce() throws {
    var (phone, ask) = try asked()
    phone.receive(try poll(view: view()), now: 5, continuous: true)
    var writes = 0
    XCTAssertTrue(phone.putBack(ask) { _ in writes += 1; return true })
    XCTAssertFalse(phone.putBack(ask) { _ in writes += 1; return true })
    XCTAssertEqual(writes, 1)
    XCTAssertNil(phone.putBackChanged)
    let chosen = CacheReturnRequest.Choice(look: look, generation: 0, indices: [1])
    XCTAssertEqual(sent(&phone, now: 6), chosen)
    XCTAssertEqual(sent(&phone, now: 7), chosen, "A lost reply sends the same choice, nothing new.")
    XCTAssertNil(phone.askPutBack(0), "One at a time.")
  }

  /// A Put Back that could not be saved tells only about that folder, while the Mac still shows it the same way.
  func testTheUnsavedNoticeNamesOnlyTheFolderTried() throws {
    var (phone, ask) = try asked()
    XCTAssertFalse(phone.putBack(ask) { _ in false })
    let outcome = try XCTUnwrap(phone.cache.outcome)
    XCTAssertEqual(phone.putBackUnsaved(outcome), rows[1])
    phone.receive(try poll(view: view()), now: 5, continuous: true)
    XCTAssertEqual(phone.putBackUnsaved(outcome), rows[1])
    phone.receive(try poll(view: view(generation: 1)), now: 6, continuous: true)
    XCTAssertNil(phone.putBackUnsaved(outcome), "A newer look ends it.")
    XCTAssertNil(sent(&phone, now: 7))
  }

  /// A failed first answer names the choice tried.
  func testTheUnsavedAnswerNamesTheChoiceTried() throws {
    for approve in [true, false] {
      var phone = PhoneCacheChoice(registration: "P")
      phone.receive(try poll(offer: offer), now: 1, continuous: true)
      XCTAssertFalse(phone.answer(offer, approve: approve, now: 2) { _ in false })
      XCTAssertEqual(phone.answerUnsaved(offer), approve)
    }
  }
}
