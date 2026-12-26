import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

/// One authenticated reply can carry a change of sharing or of the chosen projects together with a cache answer.
/// Only synthetic folders and a synthetic ledger are written; the mover counts and returns an imaginary URL.
final class PhoneCacheDeskReplyTests: XCTestCase {
  private final class Counter: @unchecked Sendable { var moves = 0 }

  private struct Fixture {
    let desk: PhoneCacheDesk
    let live: PhoneCacheDesk.Live
    let ledger: CacheLedger
    let counter = Counter()

    /// One Cargo build cache in each project, larger in each later one. Held names have a confirmed activity line.
    init(projects: [String] = ["Sample"], held: Set<String> = []) throws {
      let now = Date(timeIntervalSince1970: 1_894_665_600)
      let root = try XCTUnwrap(BuildCaches.realRoot(FileManager.default.temporaryDirectory))
        .appendingPathComponent(UUID().uuidString)
      var folders: [String: String] = [:]
      for (index, name) in projects.enumerated() {
        let project = root.appendingPathComponent(name)
        let home = project.appendingPathComponent("target")
        let target = home.appendingPathComponent("debug/incremental")
        let file = target.appendingPathComponent("part.bin")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("debug/.fingerprint"),
                                                 withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8).write(to: home.appendingPathComponent("CACHEDIR.TAG"))
        try Data("{}".utf8).write(to: home.appendingPathComponent(".rustc_info.json"))
        try Data(repeating: 65, count: 4096 * (index + 1)).write(to: file)
        for item in [file, target] {
          try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: item.path)
        }
        folders["p\(index)"] = project.path
      }
      live = .init(registration: "P", folders: folders)
      ledger = CacheLedger(url: root.appendingPathComponent("record.json"))
      let counter = self.counter
      let activity = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true },
                                   confirmedActivity: { held.contains($0.lastPathComponent) })
      let io = ResultCleanup.RestoreIO(probe: { _, _ in .matching }, putBack: { _ in XCTFail("No restore"); return false })
      desk = PhoneCacheDesk(tools: .init(now: { now }, activity: activity, ledger: ledger,
        spent: SpentApprovals(url: root.appendingPathComponent("spent.json")), free: { _ in 100 },
        restoreIO: io, mover: { _ in
          counter.moves += 1
          return root.appendingPathComponent("imaginary")
        }, confirm: { _ in true }), eligible: { _ in true })
      desk.update(live)
    }

    func offer() throws -> CacheOffer {
      desk.searchIfNeeded()
      desk.settle()
      return try XCTUnwrap(desk.cacheOffer)
    }

    func approve(_ card: CacheOffer) -> CacheAnswer {
      CacheAnswer(offer: card.id, target: card.target, revision: card.revision, approve: true)
    }
  }

  func testAnUnchangedReplyMovesOnce() throws {
    let f = try Fixture()
    f.desk.receive(f.approve(try f.offer()), nil, live: f.live, registration: "P")
    f.desk.settle()
    XCTAssertEqual(f.counter.moves, 1)
    XCTAssertEqual(f.desk.cacheOutcome?.state, .moved)
  }

  func testSharingStoppedInTheSameReplyMovesNothing() throws {
    let f = try Fixture()
    f.desk.receive(f.approve(try f.offer()), nil, live: nil, registration: "P")
    f.desk.settle()
    XCTAssertEqual(f.counter.moves, 0)
    XCTAssertNil(f.desk.cacheOutcome)
    XCTAssertNil(f.desk.cacheOffer)
    XCTAssertTrue(try f.ledger.read().cleaned.isEmpty)
  }

  func testProjectLeftOutInTheSameReplyMovesNothing() throws {
    let f = try Fixture()
    let answer = f.approve(try f.offer())
    f.desk.receive(answer, nil, live: .init(registration: "P", folders: [:]), registration: "P")
    f.desk.settle()
    XCTAssertEqual(f.counter.moves, 0)
    XCTAssertNotEqual(f.desk.cacheOutcome?.state, .moved)
    XCTAssertTrue(try f.ledger.read().cleaned.isEmpty)
  }

  /// The Mac's watcher ends the offer when sharing is turned off; turned on again before the next poll, the earlier
  /// answer is still from before the pause.
  func testAPauseOnTheMacBetweenPollsMovesNothing() throws {
    let f = try Fixture()
    let answer = f.approve(try f.offer())
    f.desk.update(nil)
    f.desk.receive(answer, nil, live: f.live, registration: "P")
    f.desk.settle()
    XCTAssertEqual(f.counter.moves, 0)
    XCTAssertNotEqual(f.desk.cacheOutcome?.state, .moved)
  }

  func testConfirmedActivityNarrowsTheOfferAndTheIPhoneIsToldWhere() throws {
    // Birch has the larger cache, but the user confirmed recent activity there.
    let f = try Fixture(projects: ["Atlas", "Birch"], held: ["Birch"])
    let card = try f.offer()
    XCTAssertEqual(card.project, "Atlas")
    XCTAssertEqual(card.keptByActivity, ["Birch"])
    let sent = try JSONDecoder().decode(CacheOffer.self, from: JSONEncoder().encode(card))
    XCTAssertEqual(sent.keptByActivity, ["Birch"])

    // Without a confirmed line nothing is said about activity, and the larger cache is offered.
    let plain = try Fixture(projects: ["Atlas", "Birch"])
    let other = try plain.offer()
    XCTAssertEqual(other.project, "Birch")
    XCTAssertNil(other.keptByActivity)

    // Everything held: nothing is offered.
    let all = try Fixture(projects: ["Atlas"], held: ["Atlas"])
    all.desk.searchIfNeeded()
    all.desk.settle()
    XCTAssertNil(all.desk.cacheOffer)
    XCTAssertEqual(all.counter.moves, 0)
  }

  /// An older Mac's offer has no such field; an older iPhone ignores it.
  func testAnOfferWithoutTheFieldStillDecodes() throws {
    let card = CacheOffer(id: UUID(), target: "t", revision: 1, project: "Atlas", kind: "Cargo", allocated: 1,
                          lastChanged: nil, expires: Date(timeIntervalSince1970: 10), secondsLeft: 1)
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(card)) as? [String: Any])
    XCTAssertNil(json["keptByActivity"])
    json["keptByActivity"] = nil
    let decoded = try JSONDecoder().decode(CacheOffer.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertNil(decoded.keptByActivity)
  }
}
