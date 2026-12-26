import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

/// Only the synthetic ledger and fixture are written. The mover merely counts and returns an imaginary URL.
final class PhoneCacheDeskPauseTests: XCTestCase {
  private enum Step { case search, confirm, beforeMove, afterMove, lastCheck }
  private enum Change: CaseIterable {
    case steady, refresh, pause, change, reselect, switchPhone
    var continued: Bool { self == .steady || self == .refresh }
  }

  private final class Gate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    let step: Step
    // Only the desk's serial worker writes. Tests read after settle().
    var visits = 0
    var checks = 0
    var moves = 0
    var timedOut = false

    init(_ step: Step) { self.step = step }

    func stop(_ here: Step) {
      guard here == step else { return }
      visits += 1
      if visits == 1 {
        entered.signal()
        timedOut = resume.wait(timeout: .now() + 10) != .success
      }
    }
  }

  private struct Fixture {
    let gate: Gate
    let desk: PhoneCacheDesk
    let tools: PhoneCacheDesk.Tools
    let live: PhoneCacheDesk.Live
    let ledger: CacheLedger
    let part: URL

    init(_ step: Step, allow: Bool = true) throws {
      let now = Date(timeIntervalSince1970: 1_894_665_600)
      let root = try XCTUnwrap(BuildCaches.realRoot(FileManager.default.temporaryDirectory))
        .appendingPathComponent(UUID().uuidString)
      let project = root.appendingPathComponent("Sample")
      let home = project.appendingPathComponent("target")
      let target = home.appendingPathComponent("debug/incremental")
      let file = target.appendingPathComponent("part.bin")
      try FileManager.default.createDirectory(at: home.appendingPathComponent("debug/.fingerprint"),
                                               withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
      try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8).write(to: home.appendingPathComponent("CACHEDIR.TAG"))
      try Data("{}".utf8).write(to: home.appendingPathComponent(".rustc_info.json"))
      try Data(repeating: 65, count: 4096).write(to: file)
      for item in [file, target] {
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: item.path)
      }
      part = file
      live = .init(registration: "P", folders: ["A": project.path])
      ledger = CacheLedger(url: root.appendingPathComponent("record.json"))
      let pause = Gate(step)
      gate = pause
      let idle = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true })
      let io = ResultCleanup.RestoreIO(probe: { _, _ in .matching }, putBack: { _ in XCTFail("No restore"); return false })
      tools = PhoneCacheDesk.Tools(now: { now }, activity: idle, ledger: ledger,
        spent: SpentApprovals(url: root.appendingPathComponent("spent.json")),
        free: { _ in pause.stop(pause.moves == 0 ? .beforeMove : .afterMove); return 100 },
        restoreIO: io, mover: { _ in
          pause.moves += 1
          return root.appendingPathComponent("imaginary")
        }, confirm: { _ in pause.stop(.confirm); return allow })
      desk = PhoneCacheDesk(tools: tools, eligible: { _ in
        pause.checks += 1
        // For this one-folder offer: search, initial check, revalidation, last check.
        pause.stop(pause.checks == 4 ? .lastCheck : .search)
        return true
      })
      desk.update(live)
    }

    func interrupt(_ change: Change) throws {
      XCTAssertEqual(gate.entered.wait(timeout: .now() + 10), .success)
      switch change {
      case .steady: break
      case .refresh: desk.update(.init(registration: "P", folders: live.folders))
      case .pause: desk.update(nil); desk.update(live)
      case .change: desk.update(.init(registration: "P", folders: [:]))
      case .reselect: desk.update(.init(registration: "P", folders: [:])); desk.update(live)
      case .switchPhone: desk.update(.init(registration: "Q", folders: live.folders)); desk.update(live)
      }
      gate.resume.signal()
      desk.settle()
      XCTAssertFalse(gate.timedOut)
      XCTAssertEqual(try Data(contentsOf: part), Data(repeating: 65, count: 4096))
      print("pause", gate.step, change, "offer", desk.cacheOffer != nil, "moves", gate.moves,
            "outcome", desk.cacheOutcome?.state.rawValue ?? "none")
    }

    func offer() throws -> CacheAnswer {
      desk.searchIfNeeded()
      desk.settle()
      let card = try XCTUnwrap(desk.cacheOffer)
      return CacheAnswer(offer: card.id, target: card.target, revision: card.revision, approve: true)
    }

    func send(_ answer: CacheAnswer) { desk.receive(answer, registration: "P") }
  }

  func testSearchMustBelongToOneContinuousChoice() throws {
    for change in Change.allCases {
      let f = try Fixture(.search)
      f.desk.searchIfNeeded()
      try f.interrupt(change)
      XCTAssertEqual(f.desk.cacheOffer != nil, change.continued, "\(change)")
      XCTAssertEqual(f.gate.moves, 0)
      if !change.continued {
        f.desk.update(f.live)
        f.desk.searchIfNeeded()
        f.desk.settle()
        XCTAssertNotNil(f.desk.cacheOffer)
        XCTAssertGreaterThan(f.gate.visits, 1, "a fresh search is needed")
      }
    }
  }

  func testConfirmationMustBelongToOneContinuousChoice() throws {
    for change in Change.allCases {
      let f = try Fixture(.confirm)
      let answer = try f.offer()
      f.send(answer)
      try f.interrupt(change)
      XCTAssertEqual(f.gate.moves, change.continued ? 1 : 0, "\(change)")
      XCTAssertEqual(try f.ledger.read().cleaned.count, change.continued ? 1 : 0)
      XCTAssertEqual(f.desk.cacheOutcome?.state, change.continued ? .moved : nil)
      XCTAssertNil(f.desk.cacheOffer)
    }
  }

  func testOldAnswerCannotMoveAfterLiveStateReturnsDuringRecheck() throws {
    for step in [Step.beforeMove, .lastCheck] {
      let f = try Fixture(step)
      f.send(try f.offer())
      try f.interrupt(.pause)
      XCTAssertEqual(f.gate.moves, 0)
      XCTAssertTrue(try f.ledger.read().cleaned.isEmpty)
      XCTAssertNil(f.desk.cacheOutcome)
    }
  }

  func testObsoleteRefusalDoesNotReplaceResumedScreen() throws {
    let f = try Fixture(.confirm, allow: false)
    f.send(try f.offer())
    try f.interrupt(.pause)
    XCTAssertNil(f.desk.cacheOutcome)
    XCTAssertEqual(f.gate.moves, 0)
  }

  func testOnlyFreshAnswerMovesAndOldRetryCannotReplaceItsResult() throws {
    let f = try Fixture(.confirm)
    let old = try f.offer()
    f.send(old)
    try f.interrupt(.pause)
    XCTAssertEqual(f.gate.moves, 0)
    f.send(old)
    f.desk.settle()
    XCTAssertEqual(f.desk.cacheOutcome?.state, .unknown)
    let fresh = try f.offer()
    XCTAssertNotEqual(old.offer, fresh.offer)
    XCTAssertEqual(old.target, fresh.target)
    f.send(fresh)
    f.send(fresh)
    f.desk.settle()
    let result = try XCTUnwrap(f.desk.cacheOutcome)
    XCTAssertEqual(result.offer, fresh.offer)
    XCTAssertEqual(result.state, .moved)
    f.send(old)
    f.desk.settle()
    XCTAssertEqual(f.desk.cacheOutcome, result)
    XCTAssertEqual(f.gate.moves, 1)
    XCTAssertEqual(try f.ledger.read().cleaned.count, 1)
  }

  func testUnrelatedRetryDoesNotHideTheLatestResult() throws {
    let f = try Fixture(.confirm)
    let fresh = try f.offer()
    f.send(fresh)
    try f.interrupt(.steady)
    let result = try XCTUnwrap(f.desk.cacheOutcome)
    XCTAssertEqual(result.state, .moved)
    f.send(CacheAnswer(offer: UUID(), target: fresh.target, revision: fresh.revision, approve: true))
    f.desk.settle()
    XCTAssertEqual(f.desk.cacheOutcome, result)
    XCTAssertEqual(f.gate.moves, 1)
  }

  func testRestartCanLookUpMoreThanOneSavedDecision() throws {
    let f = try Fixture(.confirm)
    let moved = try f.offer()
    f.send(moved)
    try f.interrupt(.steady)
    let receipt = try XCTUnwrap(f.desk.cacheOutcome)
    XCTAssertEqual(receipt.state, .moved)
    f.desk.update(nil)
    f.desk.update(f.live)
    let second = try f.offer()
    let kept = CacheAnswer(offer: second.offer, target: second.target, revision: second.revision, approve: false)
    f.send(kept)
    f.desk.settle()
    XCTAssertEqual(f.desk.cacheOutcome?.state, .kept)
    f.send(moved)
    f.desk.settle()
    XCTAssertEqual(f.desk.cacheOutcome?.offer, kept.offer, "An older receipt cannot cover the new answer.")

    let again = PhoneCacheDesk(tools: f.tools)
    again.update(f.live)
    for answer in [kept, moved] {
      again.receive(answer, registration: "P")
      again.settle()
      XCTAssertEqual(again.cacheOutcome?.offer, answer.offer)
    }
    XCTAssertEqual(again.cacheOutcome, receipt)
    XCTAssertEqual(f.gate.moves, 1)
    XCTAssertEqual(try f.ledger.read().cleaned.count, 1)
  }

  func testSavedMoveCanStillBeReadAfterSharingResumes() throws {
    for step in [Step.confirm, .afterMove] {
      let f = try Fixture(step)
      let answer = try f.offer()
      f.send(answer)
      try f.interrupt(step == .confirm ? .steady : .pause)
      if step == .afterMove { XCTAssertNil(f.desk.cacheOutcome) }
      let original = f.desk.cacheOutcome
      f.desk.update(nil)
      XCTAssertNil(f.desk.cacheOutcome)
      f.desk.update(f.live)
      f.send(answer)
      f.desk.settle()
      XCTAssertEqual(f.desk.cacheOutcome?.state, .moved)
      XCTAssertEqual(f.desk.cacheOutcome?.offer, answer.offer)
      if let original { XCTAssertEqual(f.desk.cacheOutcome, original) }
      XCTAssertEqual(f.gate.moves, 1)
      XCTAssertEqual(try f.ledger.read().cleaned.count, 1)
    }
  }
}
