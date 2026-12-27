import Darwin
import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

/// The Mac side of the iPhone's cache offer, with synthetic folders, a stand-in for the Trash and an injected clock only.
final class PhoneCacheDeskTests: XCTestCase {
  private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var now: Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); value += seconds; lock.unlock() }
  }

  private final class Trash: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var moved: [String] = []
    let folder: URL
    init(_ folder: URL) { self.folder = folder }
    func move(_ url: URL) throws -> URL {
      lock.lock(); defer { lock.unlock() }
      moved.append(url.path)
      let out = folder.appendingPathComponent(UUID().uuidString)
      try FileManager.default.moveItem(at: url, to: out)
      return out
    }
  }

  private let start = Date(timeIntervalSince1970: 1_894_665_600)
  private var root: URL!
  private var clock: Clock!
  private var trash: Trash!
  private var frees: [Int64] = []
  private let idle = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true })

  override func setUpWithError() throws {
    let temp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
      ?? FileManager.default.temporaryDirectory
    root = try XCTUnwrap(BuildCaches.realRoot(temp)).appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root.appendingPathComponent(".trash"), withIntermediateDirectories: true)
    clock = Clock(start)
    trash = Trash(root.appendingPathComponent(".trash"))
    frees = [1_000, 1_152]
  }

  override func tearDownWithError() throws {
    if let root { try FileManager.default.removeItem(at: root) }
  }

  private func cargo(_ project: String, bytes: Int) throws -> URL {
    let folder = root.appendingPathComponent(project)
    let home = folder.appendingPathComponent("target")
    try FileManager.default.createDirectory(at: home.appendingPathComponent("debug/.fingerprint"), withIntermediateDirectories: true)
    try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8).write(to: home.appendingPathComponent("CACHEDIR.TAG"))
    try Data("{}".utf8).write(to: home.appendingPathComponent(".rustc_info.json"))
    let target = home.appendingPathComponent("debug/incremental")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let file = target.appendingPathComponent("part.bin")
    try Data(repeating: 65, count: bytes).write(to: file)
    for item in [file, target] {
      try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(-3600)], ofItemAtPath: item.path)
    }
    return folder
  }

  /// Stands in for Orca naming the chosen project again just before a change.
  private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var allowing = true
    private(set) var asked: [String] = []
    var allows: Bool {
      get { lock.lock(); defer { lock.unlock() }; return allowing }
      set { lock.lock(); allowing = newValue; lock.unlock() }
    }
    func confirm(_ root: URL) -> Bool {
      lock.lock(); defer { lock.unlock() }
      asked.append(root.standardizedFileURL.path)
      return allowing
    }
  }

  private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var n: Int { lock.lock(); defer { lock.unlock() }; return value }
    func add() { lock.lock(); value += 1; lock.unlock() }
  }

  private var gate = Gate()
  private let putBacks = Count()

  private func desk(eligible: @escaping @Sendable (BuildCache) -> Bool = { _ in true }) -> PhoneCacheDesk {
    let clock = clock!, trash = trash!, gate = gate, putBacks = putBacks
    var frees = self.frees
    var io = ResultCleanup.RestoreIO.exclusive
    let write = io.putBack
    io.putBack = { putBacks.add(); return write($0) }
    let tools = PhoneCacheDesk.Tools(
      now: { clock.now }, activity: idle, ledger: CacheLedger(url: root.appendingPathComponent(".record/cache.json")),
      spent: SpentApprovals(url: root.appendingPathComponent(".record/spent.json")),
      free: { _ in frees.isEmpty ? nil : frees.removeFirst() }, restoreIO: io, mover: { try trash.move($0) },
      confirm: { gate.confirm($0) })
    return PhoneCacheDesk(tools: tools, eligible: eligible)
  }

  private func offered(_ desk: PhoneCacheDesk, _ live: PhoneCacheDesk.Live) -> CacheOffer? {
    desk.update(live)
    desk.searchIfNeeded()
    desk.settle()
    return desk.cacheOffer
  }

  private func answer(_ offer: CacheOffer, approve: Bool = true) -> CacheAnswer {
    CacheAnswer(offer: offer.id, target: offer.target, revision: offer.revision, approve: approve)
  }

  /// One cache, from a folder the user chose, never MacLounge's own; another registration's answer moves nothing; the
  /// answer moves it once, the same answer again and after a restart gets the same result and no second move.
  func testOneCacheFromAChosenFolderMovesOnceForTheSameAnswer() throws {
    let a = try cargo("Atlas", bytes: 4096)
    let own = try cargo("maclounge-poc", bytes: 65536)
    _ = try cargo("Unchosen", bytes: 131072)
    let live = PhoneCacheDesk.Live(registration: "P", folders: ["atlas": a.path, "own": own.path])
    let desk = desk(eligible: PhoneCacheDesk.eligible)
    let offer = try XCTUnwrap(offered(desk, live))
    XCTAssertEqual(offer.project, "Atlas")
    XCTAssertEqual(offer.kind, "Cargo · incremental build data")
    XCTAssertEqual(offer.expires, start.addingTimeInterval(600))
    XCTAssertEqual(offer.secondsLeft, 600)
    XCTAssertEqual(offer.revision, live.revision)
    XCTAssertTrue(trash.moved.isEmpty, "Nothing moves before the answer.")
    let encoded = String(decoding: try JSONEncoder().encode(offer), as: UTF8.self)
    XCTAssertFalse(encoded.contains(root.path), "No path leaves the Mac.")

    desk.receive(answer(offer), registration: "Q")
    desk.settle()
    XCTAssertNil(desk.cacheOutcome)
    XCTAssertTrue(trash.moved.isEmpty)

    desk.receive(answer(offer), registration: "P")
    XCTAssertEqual(desk.cacheOutcome?.state, .working)
    XCTAssertNil(desk.cacheOffer, "An answered offer is not shown again.")
    desk.settle()
    let moved = try XCTUnwrap(desk.cacheOutcome)
    XCTAssertEqual(moved.state, .moved)
    XCTAssertEqual(moved.planned, 1)
    XCTAssertEqual(moved.moved, 1)
    XCTAssertEqual(moved.freeBefore, 1_000)
    XCTAssertEqual(moved.freeAfter, 1_152)
    XCTAssertEqual(moved.folders, [.init(name: "target/debug/incremental", state: .moved)])
    XCTAssertEqual(trash.moved, [a.appendingPathComponent("target/debug/incremental").path])

    desk.receive(answer(offer), registration: "P")
    desk.settle()
    XCTAssertEqual(desk.cacheOutcome, moved)

    // A restart: a new desk with the same records reads the saved result back and moves nothing.
    let again = self.desk()
    again.update(live)
    again.receive(answer(offer), registration: "P")
    again.settle()
    XCTAssertEqual(again.cacheOutcome, moved)
    XCTAssertEqual(trash.moved.count, 1)
    // Changing what was answered gets no result.
    again.receive(answer(offer, approve: false), registration: "P")
    again.settle()
    XCTAssertEqual(again.cacheOutcome, moved, "The finished answer's result stays; the conflicting one is not taken.")
  }

  /// A withdrawn share or a changed choice takes the offer back at once; its answer then only reads a saved result,
  /// of which there is none, and nothing moves.
  func testWithdrawalOrAChangedChoiceTakesTheOfferBack() throws {
    let a = try cargo("Atlas", bytes: 4096)
    let b = try cargo("Birch", bytes: 1024)
    let live = PhoneCacheDesk.Live(registration: "P", folders: ["atlas": a.path])
    for change in [nil, PhoneCacheDesk.Live(registration: "P", folders: ["atlas": a.path, "birch": b.path]),
                   PhoneCacheDesk.Live(registration: "R", folders: ["atlas": a.path])] {
      let desk = desk()
      let offer = try XCTUnwrap(offered(desk, live))
      desk.update(change)
      XCTAssertNil(desk.cacheOffer)
      desk.update(live)
      XCTAssertNil(desk.cacheOffer, "A withdrawn offer does not come back.")
      desk.receive(answer(offer), registration: "P")
      desk.settle()
      XCTAssertEqual(desk.cacheOutcome?.state, .unknown)
      XCTAssertEqual(desk.cacheOutcome?.reason, "Your Mac has no result for this answer. Nothing more moves for it.")
      XCTAssertTrue(trash.moved.isEmpty)
      if change == nil {
        desk.update(nil)
        XCTAssertNil(desk.cacheOutcome, "Nothing is shown while sharing is off.")
      }
    }
  }

  /// Keep moves nothing; an answer after the time to decide, or after the cache changed, moves nothing and says why.
  func testKeepExpiryAndAChangedCacheMoveNothing() throws {
    let a = try cargo("Atlas", bytes: 4096)
    let live = PhoneCacheDesk.Live(registration: "P", folders: ["atlas": a.path])

    let keeping = desk()
    let kept = try XCTUnwrap(offered(keeping, live))
    keeping.receive(answer(kept, approve: false), registration: "P")
    keeping.settle()
    XCTAssertEqual(keeping.cacheOutcome, CacheOutcome(offer: kept.id, state: .kept))

    clock.advance(1000)
    let late = desk()
    let offer = try XCTUnwrap(offered(late, live))
    clock.advance(600)
    late.receive(answer(offer), registration: "P")
    late.settle()
    XCTAssertEqual(late.cacheOutcome?.state, .notMoved)
    XCTAssertEqual(late.cacheOutcome?.reason, "The time to decide had passed, so nothing moved.")

    clock.advance(1000)
    let changing = desk()
    let shown = try XCTUnwrap(offered(changing, live))
    XCTAssertEqual(shown.secondsLeft, 600)
    let target = a.appendingPathComponent("target/debug/incremental")
    let other = root.appendingPathComponent("swap")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    try Data(repeating: 65, count: 4096).write(to: other.appendingPathComponent("part.bin"))
    for item in [other.appendingPathComponent("part.bin"), other] {
      try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(-3600)], ofItemAtPath: item.path)
    }
    XCTAssertEqual(renamex_np(target.path, other.path, UInt32(RENAME_SWAP)), 0)
    changing.receive(answer(shown), registration: "P")
    changing.settle()
    XCTAssertEqual(changing.cacheOutcome?.state, .notMoved)
    XCTAssertTrue(trash.moved.isEmpty)
  }

  /// Nothing is looked for without a chosen folder, an empty look waits before the next one, and an offer is shown
  /// only until its time runs out.
  func testItLooksOnlyWhenItMayAndNotTooOften() throws {
    let desk = desk()
    desk.update(PhoneCacheDesk.Live(registration: "P", folders: [:]))
    desk.searchIfNeeded()
    desk.settle()
    XCTAssertNil(desk.cacheOffer)
    let empty = root.appendingPathComponent("Empty")
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    let live = PhoneCacheDesk.Live(registration: "P", folders: ["empty": empty.path])
    XCTAssertNil(offered(desk, live))
    try FileManager.default.removeItem(at: empty)
    _ = try cargo("Empty", bytes: 4096)
    XCTAssertNil(offered(desk, live), "An empty look waits before the next one.")
    clock.advance(PhoneCacheDesk.searchPause)
    let offer = try XCTUnwrap(offered(desk, live))
    clock.advance(599)
    XCTAssertEqual(desk.cacheOffer?.id, offer.id)
    XCTAssertEqual(desk.cacheOffer?.secondsLeft, 1)
    clock.advance(1)
    XCTAssertNil(desk.cacheOffer)
    // An answer that arrives after that is told it came too late, and nothing moves.
    desk.receive(answer(offer), registration: "P")
    desk.settle()
    XCTAssertEqual(desk.cacheOutcome?.state, .notMoved)
    XCTAssertEqual(desk.cacheOutcome?.reason, "The time to decide had passed, so nothing moved.")
    XCTAssertTrue(trash.moved.isEmpty)
  }

  /// MacLounge's and AgentCottage's own folders and CI work folders are never offered, nor a place that can't be read.
  func testProtectedFoldersAreNeverOffered() throws {
    for name in ["MacLounge", "agentcottage-main", "actions-runner/_work/x"] {
      let folder = try cargo(name, bytes: 4096)
      let cache = try XCTUnwrap(BuildCaches.discover(in: folder).first)
      XCTAssertFalse(PhoneCacheDesk.eligible(cache), name)
    }
    let fine = try XCTUnwrap(BuildCaches.discover(in: try cargo("Atlas", bytes: 4096)).first)
    XCTAssertTrue(PhoneCacheDesk.eligible(fine))
    let gone = BuildCache(home: root.path + "/Nowhere/target", project: root.path + "/Nowhere", tool: .cargo,
                          part: .incremental, items: [], folders: [])
    XCTAssertFalse(PhoneCacheDesk.eligible(gone))
  }

  /// The same choice gives the same revision after a restart; another choice gives another one.
  func testTheRevisionFollowsTheChoice() {
    let one = PhoneCacheDesk.Live(registration: "P", folders: ["a": "/x/A", "b": "/x/B"])
    XCTAssertEqual(one.revision, PhoneCacheDesk.Live(registration: "Q", folders: ["b": "/x/B", "a": "/x/A"]).revision)
    XCTAssertNotEqual(one.revision, PhoneCacheDesk.Live(registration: "P", folders: ["a": "/x/A"]).revision)
    XCTAssertNotEqual(one.revision, PhoneCacheDesk.Live(registration: "P", folders: ["a": "/x/A", "b": "/x/C"]).revision)
    XCTAssertLessThan(one.revision, 1 << 52)
    XCTAssertGreaterThanOrEqual(one.revision, 0)
  }

  /// What the iPhone is told for each way an answer can end, with each folder's own state and nothing assumed.
  func testEveryEndIsToldAsItIs() {
    let id = UUID()
    let rootURL = URL(fileURLWithPath: "/private/var/empty/A")
    let u = ResultReceipt.Moved(original: "/private/var/empty/A/.build/debug/U.build", trashed: "/t/U", fingerprint: "u")
    let rows = [PhoneCacheOffer.Recovery(original: u.original, move: u, state: .pending(.occupied)),
                PhoneCacheOffer.Recovery(original: "/private/var/empty/A/.build/debug/V.build", move: nil, state: .notMoved)]
    let partial = PhoneCacheDesk.outcome(id, .failure(.incomplete(.moveFailed, [Unrestored(item: u, why: .occupied)])),
                                         rows: rows, root: rootURL, moverCalled: true)
    XCTAssertEqual(partial.state, .partial)
    XCTAssertEqual(partial.folders, [.init(name: ".build/debug/U.build", state: .held, why: "Something else is in its place now."),
                                     .init(name: ".build/debug/V.build", state: .notMoved)])
    let back = PhoneCacheDesk.outcome(id, .failure(.moveFailed),
                                      rows: [.init(original: u.original, move: u, state: .restored)], root: rootURL,
                                      moverCalled: true)
    XCTAssertEqual(back.state, .notMoved)
    XCTAssertEqual(back.reason, "Moving failed part way, so your Mac put back the 1 folder that had moved. None of them is in the Trash.")
    XCTAssertEqual(back.folders?.map(\.state), [.putBack])
    XCTAssertEqual(PhoneCacheDesk.outcome(id, .failure(.changed), rows: nil, root: rootURL, moverCalled: true).state, .unknown,
                   "A refusal after the Trash was called is not taken for nothing moved.")
    XCTAssertEqual(PhoneCacheDesk.outcome(id, .failure(.changed), rows: nil, root: rootURL, moverCalled: false).state, .notMoved)
    XCTAssertEqual(PhoneCacheDesk.outcome(id, .failure(.alreadyUsed), rows: nil, root: rootURL, moverCalled: false).state, .unknown)
    XCTAssertEqual(PhoneCacheDesk.outcome(id, .failure(.notReady([])), rows: nil, root: rootURL, moverCalled: false).reason,
                   "The build files were in use or changed recently, so nothing moved.")
  }

  private func lookup(_ offer: CacheOffer, _ look: CacheReturnView? = nil, _ indices: [Int]? = nil) -> CacheReturnRequest {
    CacheReturnRequest(offer: offer.id, target: offer.target, revision: offer.revision,
                       choice: indices.flatMap { indices in
                         look.map { .init(look: $0.look, generation: $0.generation, indices: indices) }
                       })
  }

  private func moved(_ desk: PhoneCacheDesk, _ live: PhoneCacheDesk.Live) throws -> CacheOffer {
    let offer = try XCTUnwrap(offered(desk, live))
    desk.receive(answer(offer), registration: "P")
    desk.settle()
    XCTAssertEqual(desk.cacheOutcome?.state, .moved)
    return offer
  }

  private func look(_ desk: PhoneCacheDesk, _ request: CacheReturnRequest, as registration: String = "P") -> CacheReturnView? {
    desk.receive(request, registration: registration)
    desk.settle()
    return desk.cacheReturn
  }

  /// After a move the phone sees where its folders are by their place in the receipt, never a path. A folder chosen
  /// on the Mac's latest look comes back once; the same choice again, a lost reply or a restart only reads.
  func testAMovedFolderComesBackOnceFromItsReceipt() throws {
    let a = try cargo("Atlas", bytes: 4096)
    let live = PhoneCacheDesk.Live(registration: "P", folders: ["atlas": a.path])
    let desk = desk()
    let offer = try moved(desk, live)
    let home = a.appendingPathComponent("target/debug/incremental")
    XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
    XCTAssertNil(look(desk, lookup(offer), as: "Q"), "Another registration sees nothing.")
    let first = try XCTUnwrap(look(desk, lookup(offer)))
    XCTAssertEqual(first.offer, offer.id)
    XCTAssertEqual(first.generation, 0)
    XCTAssertFalse(first.inFlight)
    XCTAssertEqual(first.folders, [.init(name: "target/debug/incremental", state: .moved)])
    XCTAssertFalse(String(decoding: try JSONEncoder().encode(first), as: UTF8.self).contains(root.path))
    XCTAssertEqual(putBacks.n, 0, "Looking puts nothing back.")
    let choice = lookup(offer, first, [0])
    let after = try XCTUnwrap(look(desk, choice))
    XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("part.bin").path))
    XCTAssertEqual(putBacks.n, 1)
    XCTAssertEqual(after.generation, 1)
    XCTAssertEqual(after.folders, [.init(name: "target/debug/incremental", state: .putBack)])
    XCTAssertEqual(gate.asked, [a.standardizedFileURL.path, a.standardizedFileURL.path], "Orca is asked before the move and before the put back.")
    clock.advance(10)
    XCTAssertEqual(look(desk, choice), after, "The same choice again only reads.")
    let again = self.desk()
    again.update(live)
    let restarted = try XCTUnwrap(look(again, choice))
    XCTAssertEqual(restarted.folders, after.folders)
    XCTAssertEqual(restarted.generation, 1)
    XCTAssertNotEqual(restarted.look, first.look, "A restart is a new look.")
    XCTAssertNil(look(again, lookup(offer, restarted, [0])).flatMap { $0.folders?.first { $0.state == .moved } })
    XCTAssertEqual(putBacks.n, 1, "No second put back.")
    XCTAssertEqual(trash.moved.count, 1, "Nothing moves again.")
  }

  /// A choice made before sharing stopped, or before the choice of folders changed, puts nothing back when it comes
  /// back; while sharing is off nothing is shown or taken.
  func testAChoiceFromBeforeSharingStoppedPutsNothingBack() throws {
    let a = try cargo("Atlas", bytes: 4096)
    let live = PhoneCacheDesk.Live(registration: "P", folders: ["atlas": a.path])
    let desk = desk()
    let offer = try moved(desk, live)
    let first = try XCTUnwrap(look(desk, lookup(offer)))
    desk.update(nil)
    XCTAssertNil(desk.cacheReturn)
    XCTAssertNil(look(desk, lookup(offer, first, [0])))
    desk.update(live)
    clock.advance(10)
    let back = try XCTUnwrap(look(desk, lookup(offer, first, [0])))
    XCTAssertNotEqual(back.look, first.look)
    XCTAssertEqual(back.folders?.first?.state, .moved)
    XCTAssertEqual(putBacks.n, 0)
    let b = try cargo("Birch", bytes: 1024)
    desk.update(PhoneCacheDesk.Live(registration: "P", folders: ["atlas": a.path, "birch": b.path]))
    clock.advance(10)
    let changed = try XCTUnwrap(look(desk, lookup(offer, back, [0])))
    XCTAssertNil(changed.folders, "Another choice of folders shows nothing of the old one.")
    XCTAssertEqual(putBacks.n, 0)
  }

  /// Nothing moves out or comes back unless Orca names the chosen project again just before; a keep asks nothing.
  func testNothingMovesOrComesBackWithoutTheChosenProjectNamedAgain() throws {
    let a = try cargo("Atlas", bytes: 4096)
    let live = PhoneCacheDesk.Live(registration: "P", folders: ["atlas": a.path])
    gate.allows = false
    let refusing = desk()
    let offer = try XCTUnwrap(offered(refusing, live))
    refusing.receive(answer(offer), registration: "P")
    refusing.settle()
    XCTAssertEqual(refusing.cacheOutcome?.state, .notMoved)
    XCTAssertEqual(refusing.cacheOutcome?.reason,
                   "Your Mac could not confirm this is still the project you chose, so nothing moved.")
    XCTAssertTrue(trash.moved.isEmpty)
    XCTAssertEqual(gate.asked, [a.standardizedFileURL.path])

    gate = Gate()
    gate.allows = false
    clock.advance(1000)
    let keeping = desk()
    let kept = try XCTUnwrap(offered(keeping, live))
    keeping.receive(answer(kept, approve: false), registration: "P")
    keeping.settle()
    XCTAssertEqual(keeping.cacheOutcome?.state, .kept)
    XCTAssertTrue(gate.asked.isEmpty, "A keep changes nothing, so nothing is asked.")

    gate = Gate()
    clock.advance(1000)
    let desk = desk()
    let moving = try moved(desk, live)
    let first = try XCTUnwrap(look(desk, lookup(moving)))
    gate.allows = false
    let refused = try XCTUnwrap(look(desk, lookup(moving, first, [0])))
    XCTAssertNil(refused.folders)
    XCTAssertEqual(refused.reason, "Your Mac could not confirm this is still the project you chose, so nothing was put back.")
    XCTAssertEqual(putBacks.n, 0)
    clock.advance(10)
    XCTAssertEqual(look(desk, lookup(moving))?.folders?.first?.state, .moved, "Still in the Trash.")
  }
}
