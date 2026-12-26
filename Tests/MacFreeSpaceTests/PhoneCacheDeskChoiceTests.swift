import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

final class PhoneCacheDeskChoiceTests: XCTestCase {
  private typealias Desk = PhoneCacheDesk
  private typealias Request = CacheReturnRequest

  // Only the ledger and empty synthetic root touch disk. All positions, readings and effects are in memory.
  // Each test uses one serial desk at a time and waits for settle() before inspecting the counters.
  private final class World: @unchecked Sendable {
    let offer = UUID(), volume = UUID()
    let root: URL
    let live: Desk.Live
    let ledger: CacheLedger
    let rows: [ResultReceipt.Moved]
    var now = Date(timeIntervalSince1970: 1_900_000_000)
    var home = Set<Int>(), gone = Set<Int>()
    var puts = [Int](), actions = [Int]()
    var confirmed = true, wrongVolume = false, loseConfirmation = false
    var after: Int64? = 110
    var duringMeasure: (() -> Void)?
    var duringProbe: (() -> Void)?
    var duringConfirm: (() -> Void)?
    var lookup: Request { Request(offer: offer, target: "T", revision: live.revision) }

    init(evidence: Bool = true) throws {
      let scratch = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
      let dir = try XCTUnwrap(BuildCaches.realRoot(URL(fileURLWithPath: scratch, isDirectory: true)))
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      root = dir
      live = Desk.Live(registration: "P", folders: ["test": dir.path])
      ledger = CacheLedger(url: dir.appendingPathComponent("ledger.json"))
      rows = ["U", "V"].map { .init(original: dir.appendingPathComponent($0).path,
                                    trashed: "/virtual/" + $0, fingerprint: "fingerprint-" + $0) }
      var receipt = CacheReceipt(cache: "test", planned: rows.map(\.original), moved: rows, allocated: 800,
                                 regenerated: false, freeBefore: nil, freeAfter: nil, at: now)
      if evidence {
        let v = rows[1]
        receipt = receipt.recordingVolumes(offer: offer, pairs: [(nil, nil), (
          .init(path: v.original, fingerprint: v.fingerprint, volume: volume, freeBytes: 30),
          .init(path: v.trashed, fingerprint: v.fingerprint, volume: volume, freeBytes: 31))])
      }
      func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
      }
      let saved: [String: Any] = [
        "id": offer.uuidString, "target": "T", "approve": true,
        "scope": try object(XCTUnwrap(live.scope(dir))), "root": try object(XCTUnwrap(PhoneCacheOffer.Root(dir))),
        "outcome": ["moved": ["_0": try object(receipt)]]
      ]
      let bytes = try JSONSerialization.data(withJSONObject: saved)
      let record = try JSONSerialization.data(withJSONObject: [
        "version": 1, "cleaned": [], "phoneResults": [offer.uuidString: bytes.base64EncodedString()]
      ] as [String: Any])
      try record.write(to: ledger.url)
    }

    func desk(supply: Bool = true) -> Desk {
      let io = ResultCleanup.RestoreIO(probe: { [self] path, fingerprint in
        let callback = duringProbe
        duringProbe = nil
        callback?()
        for (i, item) in rows.enumerated() where !gone.contains(i) {
          if (home.contains(i) ? item.original : item.trashed) == path {
            return fingerprint == item.fingerprint ? .matching : .different
          }
        }
        return .absent
      }, putBack: { [self] item in
        guard let i = rows.firstIndex(of: item) else { return false }
        puts.append(i)
        return home.insert(i).inserted
      })
      let idle = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true })
      var tools = Desk.Tools(now: { self.now }, activity: idle, ledger: ledger,
                            spent: SpentApprovals(url: root.appendingPathComponent("spent")),
                            free: { _ in nil }, restoreIO: io, mover: { _ in XCTFail(); throw ResultCleanup.Held.changed },
                            confirm: { [self] dir in duringConfirm?(); return confirmed && dir.path == root.path })
      if supply {
        tools.second = .init(readVolume: { [self] path in
          guard path == rows[1].trashed else { return nil }
          return .init(path: path, fingerprint: rows[1].fingerprint,
                       volume: wrongVolume ? UUID() : volume, freeBytes: 31)
        }, measure: { [self] action, phase in
          if phase == .before { duringMeasure?() }
          guard let value = phase == .before ? 100 : after else { return nil }
          return .init(operation: action.operation, offer: action.offer, index: action.index,
                       volume: action.volume, phase: phase, at: now, bytes: value)
        }, perform: { [self] action in
          actions.append(action.index)
          XCTAssertEqual(action.item, rows[1])
          XCTAssertEqual(action.volume, volume.uuidString)
          gone.insert(action.index)
          return loseConfirmation ? nil : action.operation
        })
      }
      let d = Desk(tools: tools)
      d.update(live)
      return d
    }

    func ask(_ desk: Desk, index: Int = 1) throws -> CacheReturnView {
      desk.receive(lookup, registration: "P")
      desk.settle()
      let view = try XCTUnwrap(desk.cacheReturn)
      XCTAssertEqual(view.folders?.map(\.state), [.moved, .moved])
      XCTAssertNil(view.question)
      desk.askSecond(for: lookup, on: view, index: index, expires: now.addingTimeInterval(10), registration: "P")
      desk.settle()
      return try XCTUnwrap(desk.cacheReturn)
    }
  }

  func testExplicitQuestionOnlyForSelectedMeasuredRow() throws {
    let w = try World()
    let d = w.desk()
    let view = try w.ask(d)
    print("rows", view.folders?.count ?? 0, "question", view.question?.key.index as Any, "actions", w.actions.count)
    XCTAssertEqual(view.question?.key.index, 1)
    XCTAssertTrue(w.actions.isEmpty && w.puts.isEmpty)
  }

  private func wire<T: Codable>(_ value: T) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
  }

  private func replies(_ w: World, _ view: CacheReturnView,
                       _ decision: CacheSecondReply.Choice = .approvePermanently) throws
    -> (answer: Request, status: Request, restore: Request, phone: CacheDecision) {
    let card = CacheOffer(id: w.offer, target: "T", revision: w.live.revision, project: "Demo", kind: "Test",
                          allocated: 800, lastChanged: nil, expires: w.now.addingTimeInterval(60), secondsLeft: 60)
    var phone = CacheDecision()
    phone.receive(offer: card, outcome: nil, now: 1)
    XCTAssertNotNil(phone.choose(card, approve: true, now: 2))
    phone.receive(offer: nil, outcome: .init(offer: card.id, state: .moved), now: 3, shared: true,
                  returned: try wire(view))
    let key = try XCTUnwrap(phone.secondQuestion(now: 4))
    var other = phone
    XCTAssertTrue(other.putBack(key.index))
    XCTAssertTrue(phone.chooseSecond(key, choice: decision, now: 4))
    let answer = try wire(XCTUnwrap(phone.takeReturnRequest(now: 5)))
    let status = try wire(XCTUnwrap(phone.returnRequest))
    XCTAssertEqual(status.second?.choice, .status)
    return (answer, status, try wire(XCTUnwrap(other.returnRequest)), phone)
  }

  private func send(_ desk: Desk, _ request: Request?, _ registration: String = "P") {
    desk.receive(request, registration: registration)
    desk.settle()
  }

  func testRestartAfterLostResultOnlyReadsOriginalDecision() throws {
    let w = try World()
    let d = w.desk()
    let pair = try replies(w, w.ask(d))
    send(d, pair.answer)
    XCTAssertEqual(d.cacheReturn?.secondResult?.state, .completed)
    XCTAssertEqual(d.cacheReturn?.secondResult?.deltaBytes, 10)
    XCTAssertEqual(d.cacheReturn?.folders?.map(\.state), [.moved, .unknown])
    send(d, pair.answer)
    let reopened = w.desk(supply: false)
    send(reopened, pair.answer)
    XCTAssertNil(reopened.cacheReturn)
    send(reopened, pair.status)
    let result = try wire(XCTUnwrap(reopened.cacheReturn))
    XCTAssertEqual(result.secondResult, d.cacheReturn?.secondResult)
    XCTAssertNil(result.question)
    var phone = CacheDecision(restoring: try wire(pair.phone.saved))
    phone.receive(offer: nil, outcome: nil, now: 7, shared: true, returned: result)
    XCTAssertEqual(phone.secondResult?.state, .completed)
    XCTAssertFalse(phone.canPutBack(1))
    XCTAssertTrue(phone.canPutBack(0))
    XCTAssertEqual(w.actions, [1])
    XCTAssertTrue(w.puts.isEmpty)
    let text = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
    for local in [w.root.lastPathComponent, "fingerprint-", "virtual", w.volume.uuidString, "registration"] {
      XCTAssertFalse(text.contains(local))
    }
  }

  func testNoSupplyLegacyUnmeasuredUnconfirmedOrOtherVolumeNoQuestion() throws {
    for mode in 0...4 {
      let w = try World(evidence: mode != 0)
      w.confirmed = mode != 1
      w.wrongVolume = mode == 2
      let d = w.desk(supply: mode != 3)
      XCTAssertNil(try w.ask(d, index: mode == 4 ? 0 : 1).question)
      XCTAssertTrue(w.actions.isEmpty && w.puts.isEmpty)
    }
  }

  func testRestoreFirstInvalidatesLateSecond() throws {
    let w = try World()
    let d = w.desk()
    let pair = try replies(w, w.ask(d))
    d.receive(pair.restore, registration: "P")
    send(d, pair.answer)
    send(d, pair.answer)
    XCTAssertEqual(d.cacheReturn?.folders?.map(\.state), [.moved, .putBack])
    XCTAssertNil(d.cacheReturn?.question)
    XCTAssertEqual(w.puts, [1])
    XCTAssertTrue(w.actions.isEmpty)
  }

  func testSecondFirstProtectsFromCompetingAndLateRestore() throws {
    let w = try World()
    let d = w.desk()
    let pair = try replies(w, w.ask(d))
    w.duringMeasure = { [weak d] in d?.receive(pair.restore, registration: "P") }
    send(d, pair.answer)
    send(d, pair.restore)
    send(d, pair.status)
    XCTAssertEqual(d.cacheReturn?.secondResult?.state, .completed)
    XCTAssertEqual(w.actions, [1])
    XCTAssertTrue(w.puts.isEmpty)
  }

  func testDeclineDoesNotBlockLaterExplicitRestore() throws {
    let w = try World()
    let d = w.desk()
    let pair = try replies(w, w.ask(d), .decline)
    send(d, pair.answer)
    XCTAssertEqual(d.cacheReturn?.secondResult?.state, .cancelled)
    let view = try XCTUnwrap(d.cacheReturn)
    var phone = pair.phone
    phone.receive(offer: nil, outcome: nil, now: 7, shared: true, returned: view)
    XCTAssertTrue(phone.putBack(1))
    send(d, phone.returnRequest)
    send(d, pair.answer)
    XCTAssertEqual(w.puts, [1])
    XCTAssertTrue(w.actions.isEmpty)
  }

  func testExpiryAndLookupBeforeDelayedApprovalAreReadOnly() throws {
    for expire in [true, false] {
      let w = try World()
      let d = w.desk()
      let pair = try replies(w, w.ask(d))
      if expire {
        w.now.addTimeInterval(7)
        XCTAssertEqual(d.cacheReturn?.question?.secondsLeft, 3)
        w.now.addTimeInterval(3)
      } else {
        send(d, pair.status)
      }
      send(d, pair.answer)
      XCTAssertNil(d.cacheReturn?.question)
      XCTAssertNil(d.cacheReturn?.secondResult)
      XCTAssertTrue(w.actions.isEmpty)
    }
  }

  func testStopAndResumeSessionReplacementOrRequestEndRejectOldAnswers() throws {
    for mode in 0...4 {
      let w = try World()
      let d = w.desk()
      let pair = try replies(w, w.ask(d))
      switch mode {
      case 0: d.update(nil)
      case 1: d.update(.init(registration: "Q", folders: w.live.folders))
      case 2: d.update(.init(registration: "P", folders: [:]))
      case 3: d.interruptReturns()
      default: send(d, nil)
      }
      d.update(w.live)
      send(d, pair.answer)
      send(d, pair.restore)
      XCTAssertNil(d.cacheReturn?.question)
      XCTAssertTrue(w.actions.isEmpty && w.puts.isEmpty)
    }
  }

  func testInterruptionDuringPreparationOrConfirmationCannotResurrectQuestion() throws {
    for early in [true, false] {
      let w = try World()
      let d = w.desk()
      let stop = { [weak d] in d?.interruptReturns(); return }
      if early {
        send(d, w.lookup)
        let view = try XCTUnwrap(d.cacheReturn)
        w.duringConfirm = stop
        d.askSecond(for: w.lookup, on: view, index: 1, expires: w.now.addingTimeInterval(10), registration: "P")
        d.settle()
      } else {
        let view = try w.ask(d)
        let pair = try replies(w, view)
        w.duringConfirm = stop
        send(d, pair.answer)
      }
      XCTAssertNil(d.cacheReturn)
      XCTAssertTrue(w.actions.isEmpty)
    }
  }

  func testWithdrawalOrRequestEndDuringMeasurementBlocksAction() throws {
    for mode in 0...2 {
      let w = try World()
      let d = w.desk()
      let pair = try replies(w, w.ask(d))
      let live = w.live
      w.duringMeasure = { [weak d] in
        switch mode {
        case 0: d?.update(nil); d?.update(live)
        case 1: d?.interruptReturns()
        default: d?.receive(nil as Request?, registration: "P")
        }
      }
      send(d, pair.answer)
      XCTAssertNil(d.cacheReturn)
      let reopened = w.desk()
      send(reopened, pair.answer)
      send(reopened, pair.status)
      XCTAssertEqual(reopened.cacheReturn?.secondResult?.state, .blocked)
      XCTAssertTrue(w.actions.isEmpty && w.puts.isEmpty)
    }
  }

  func testChangedVolumeAndProjectConfirmationBlockEffect() throws {
    for wrongVolume in [true, false] {
      let w = try World()
      let d = w.desk()
      let pair = try replies(w, w.ask(d))
      w.wrongVolume = wrongVolume
      w.confirmed = wrongVolume
      send(d, pair.answer)
      send(d, pair.answer)
      XCTAssertTrue(w.actions.isEmpty)
      if wrongVolume { XCTAssertEqual(d.cacheReturn?.secondResult?.state, .blocked) }
    }
  }

  func testMissingConfirmationAndMeasurementRemainDistinctFromZero() throws {
    for mode in 0...2 {
      let w = try World()
      w.loseConfirmation = mode == 0
      w.after = mode == 2 ? 100 : nil
      let d = w.desk()
      let pair = try replies(w, w.ask(d))
      send(d, pair.answer)
      let saved = w.desk()
      send(saved, pair.status)
      send(saved, pair.status)
      XCTAssertEqual(saved.cacheReturn?.secondResult?.state, mode == 0 ? .unknown : .completed)
      XCTAssertEqual(saved.cacheReturn?.secondResult?.deltaBytes, mode == 2 ? 0 : nil)
      XCTAssertEqual(w.actions, [1])
    }
  }

  func testPreviousLookCannotCancelNewQuestion() throws {
    let w = try World()
    let d = w.desk()
    let old = try replies(w, w.ask(d))
    d.interruptReturns()
    let view = try w.ask(d)
    let pair = try replies(w, view)
    send(d, old.answer)
    send(d, old.restore)
    send(d, old.status)
    XCTAssertEqual(d.cacheReturn?.question, view.question)
    send(d, pair.answer)
    XCTAssertEqual(w.actions, [1])
    XCTAssertTrue(w.puts.isEmpty)
  }

  func testConfirmationWithdrawnDuringSamplePreventsDispatch() throws {
    let w = try World()
    let d = w.desk()
    let pair = try replies(w, w.ask(d))
    w.duringMeasure = { [weak w] in w?.confirmed = false }
    send(d, pair.answer)
    XCTAssertNil(d.cacheReturn?.secondResult)
    w.confirmed = true
    send(d, pair.status)
    XCTAssertEqual(d.cacheReturn?.secondResult?.state, .blocked)
    XCTAssertTrue(w.actions.isEmpty)
  }

  func testWrongRegistrationAndWrongStatusRowCannotUseReceipt() throws {
    let w = try World()
    let d = w.desk()
    let pair = try replies(w, w.ask(d))
    send(d, pair.answer, "other")
    XCTAssertTrue(w.actions.isEmpty)
    send(d, pair.answer)
    XCTAssertEqual(w.actions, [1])
    var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(pair.status)) as? [String: Any])
    var second = try XCTUnwrap(obj["second"] as? [String: Any])
    var key = try XCTUnwrap(second["key"] as? [String: Any])
    key["index"] = 0
    second["key"] = key
    obj["second"] = second
    let other = w.desk()
    let wrong = try JSONDecoder().decode(Request.self, from: JSONSerialization.data(withJSONObject: obj))
    send(other, wrong)
    XCTAssertNil(other.cacheReturn?.secondResult)
    other.update(.init(registration: "other", folders: w.live.folders))
    send(other, pair.status, "other")
    XCTAssertNil(other.cacheReturn?.secondResult)
    XCTAssertNil(other.cacheReturn?.folders)
    XCTAssertEqual(w.actions, [1])
  }

  func testNewerLedgerRestoreWinsOverOtherDesksOpenQuestion() throws {
    let w = try World()
    let d = w.desk()
    let pair = try replies(w, w.ask(d))
    let next = w.desk()
    let other = try replies(w, w.ask(next))
    send(next, other.restore)
    send(d, pair.answer)
    XCTAssertNil(d.cacheReturn?.secondResult)
    XCTAssertEqual(d.cacheReturn?.folders?[1].state, .putBack)
    XCTAssertEqual(w.puts, [1])
    XCTAssertTrue(w.actions.isEmpty)
  }
  func testRefreshDoesNotLoseOneShotAnswerOrExtendDeadline() throws {
    let w = try World()
    let d = w.desk()
    let view = try w.ask(d)
    let pair = try replies(w, view)
    w.now.addTimeInterval(6)
    d.update(w.live)
    w.duringProbe = { [weak d] in
      XCTAssertEqual(d?.cacheReturn?.question?.secondsLeft, 4)
      d?.receive(pair.answer, registration: "P")
    }
    send(d, w.lookup)
    d.settle()
    XCTAssertEqual(d.cacheReturn?.secondResult?.state, .completed)
    XCTAssertEqual(w.actions, [1])
  }

  func testReplacingLookupDuringMeasurementInterruptsOriginal() throws {
    let w = try World()
    let d = w.desk()
    let pair = try replies(w, w.ask(d))
    let next = Request(offer: UUID(), target: "other", revision: w.live.revision)
    w.duringMeasure = { [weak d] in d?.receive(next, registration: "P") }
    send(d, pair.answer)
    XCTAssertNil(d.cacheReturn)
    XCTAssertTrue(w.actions.isEmpty)
    send(d, pair.status)
    XCTAssertEqual(d.cacheReturn?.secondResult?.state, .blocked)
  }

  func testDeskRestartCannotReconstructUnansweredQuestion() throws {
    let w = try World()
    let d = w.desk()
    let pair = try replies(w, w.ask(d))
    let fresh = w.desk()
    send(fresh, w.lookup)
    send(fresh, pair.answer)
    send(fresh, pair.status)
    XCTAssertNil(fresh.cacheReturn?.question)
    XCTAssertNil(fresh.cacheReturn?.secondResult)
    XCTAssertEqual(fresh.cacheReturn?.generation, 0)
    XCTAssertTrue(w.actions.isEmpty && w.puts.isEmpty)
  }
}
