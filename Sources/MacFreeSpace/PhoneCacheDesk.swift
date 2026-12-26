import CryptoKit
import Foundation
import MacLoungeKit

/// The Mac side of the one build cache offered to the registered iPhone.
///
/// The offer is made only inside a folder the user chose on that iPhone, only while the user shares disk space and
/// requests with it, and only when something asks for it (low disk space). The Mac keeps the approval: an answer moves
/// the cache only if it names the offer still shown, for the same registration and choice of folders, before its
/// time runs out, and the cache is still exactly what was shown. Each answer gets one result, saved with the cleanup
/// history, so the same answer sent again, also after a restart, gets that same result and never a second move.
public final class PhoneCacheDesk: @unchecked Sendable {
  /// What may be offered now.
  public struct Live: Equatable, Sendable {
    /// The registered iPhone, from the authenticated connection.
    public let registration: String
    /// The folders of the projects the user chose on that iPhone, by project ID.
    public let folders: [String: String]
    /// Changes with every change of that choice, and stays the same for the same choice after a restart.
    public let revision: Int

    public init(registration: String, folders: [String: String]) {
      self.registration = registration
      self.folders = folders
      revision = Self.revision(of: folders)
    }

    /// A stable number for a choice of folders: the same projects in the same places give the same number.
    public static func revision(of folders: [String: String]) -> Int {
      let text = folders.sorted { $0.key < $1.key }.map { $0.key + "\u{1F}" + $0.value }.joined(separator: "\u{1E}")
      let digest = SHA256.hash(data: Data(text.utf8))
      // 52 bits, so the number stays exact also where JSON numbers are read as doubles.
      return Int(digest.prefix(7).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } >> 4)
    }

    func scope(_ root: URL) -> PhoneCacheOffer.Scope? {
      let path = root.standardizedFileURL.path
      guard folders.values.contains(where: { URL(fileURLWithPath: $0).standardizedFileURL.path == path }) else {
        return nil
      }
      return PhoneCacheOffer.Scope(registration: registration, root: root, revision: revision)
    }
  }

  /// What reads and moves files. Tests give synthetic folders and a stand-in for the Trash.
  public struct Tools: @unchecked Sendable {
    public var now: @Sendable () -> Date
    public var activity: CacheActivity
    public var ledger: CacheLedger
    public var spent: SpentApprovals
    public var free: (URL) -> Int64?
    public var restoreIO: ResultCleanup.RestoreIO
    public var mover: ResultCleanup.Mover
    /// Asked just before anything moves out of or back into a chosen folder: whether it is still the project the user
    /// chose, as Orca names it now. Without an answer nothing changes there.
    public var confirm: @Sendable (URL) -> Bool

    public init(now: @escaping @Sendable () -> Date = Date.init, activity: CacheActivity = .system,
                ledger: CacheLedger = .standard, spent: SpentApprovals = CacheCleanup.spentStandard,
                free: @escaping (URL) -> Int64? = SimulatorCleanup.freeBytes,
                restoreIO: ResultCleanup.RestoreIO = .exclusive, mover: @escaping ResultCleanup.Mover = ResultCleanup.trash,
                confirm: @escaping @Sendable (URL) -> Bool = { _ in false }) {
      self.now = now
      self.activity = activity
      self.ledger = ledger
      self.spent = spent
      self.free = free
      self.restoreIO = restoreIO
      self.mover = mover
      self.confirm = confirm
    }
  }

  /// A failed or empty look waits this long before the next one; an offer lasts as long as its approval.
  public static let searchPause: TimeInterval = 15 * 60

  private let lock = NSLock()
  private let work = DispatchQueue(label: "org.maclounge.phone-cache", qos: .utility)
  private let tools: Tools
  private let eligible: @Sendable (BuildCache) -> Bool
  private var live: Live?
  private var offer: PhoneCacheOffer?
  private var outcome: CacheOutcome?
  /// The answer on this screen outranks historical lookups. A lookup itself never owns the screen.
  private var answeredHere = false
  private var busy: Set<UUID> = []
  private var searching = false
  private var searchedAt: Date?
  /// The latest look at a moved cache's folders, and its key: new whenever what may be shown changes.
  private var returned: CacheReturnView?
  private var look = UUID()
  private var returning = false
  private var lookedAt: Date?

  public init(tools: Tools = Tools(), eligible: @escaping @Sendable (BuildCache) -> Bool = PhoneCacheDesk.eligible) {
    self.tools = tools
    self.eligible = eligible
  }

  /// MacLounge's and AgentCottage's own folders and CI work folders are never offered, and neither is a cache whose
  /// place cannot be read.
  public static let eligible: @Sendable (BuildCache) -> Bool = { cache in
    guard let home = BuildCaches.realRoot(URL(fileURLWithPath: cache.home)) else { return false }
    let names = (home.path + "/" + URL(fileURLWithPath: cache.project).standardizedFileURL.path).lowercased()
      .split(separator: "/").map(String.init)
    let protected = ["maclounge", "agentcottage"]
    let ci = ["actions-runner", "_work", "maclounge-ci", "github-runner"]
    return !names.contains { name in protected.contains(where: name.contains) || ci.contains(name) }
  }

  /// With every poll: what may be offered now. Nil, another registration or another choice of folders takes the
  /// offer back at once, and the result of an earlier answer is no longer shown.
  public func update(_ live: Live?) {
    lock.lock(); defer { lock.unlock() }
    if live != self.live {
      self.live = live
      // Equal settings after a pause are a new look. Only the saved receipts survive it.
      look = UUID()
      offer = nil
      outcome = nil
      answeredHere = false
      searchedAt = nil
      returned = nil
      lookedAt = nil
    }
  }

  /// The offer to show on the iPhone now, while it can still be answered.
  public var cacheOffer: CacheOffer? {
    lock.lock(); defer { lock.unlock() }
    guard let offer, current(offer.scope) != nil else { return nil }
    let now = tools.now()
    // Past its time it is no longer shown, and is kept so a late answer is told it came too late.
    guard now < offer.expires else { return nil }
    return Self.card(offer, now: now)
  }

  /// What the Mac did with the latest answer, for the registration it came from.
  public var cacheOutcome: CacheOutcome? {
    lock.lock(); defer { lock.unlock() }
    return live == nil ? nil : outcome
  }

  /// Looks for the one cache to offer, in the background, when no offer or answer is under way and the last look was
  /// long enough ago.
  public func searchIfNeeded() {
    lock.lock()
    let now = tools.now()
    if let offer, now >= offer.expires { self.offer = nil }
    guard let live, !live.folders.isEmpty, offer == nil, busy.isEmpty, !searching,
          searchedAt.map({ now.timeIntervalSince($0) >= Self.searchPause }) ?? true else {
      lock.unlock()
      return
    }
    searching = true
    searchedAt = now
    let key = look
    lock.unlock()
    work.async { self.search(live, look: key) }
  }

  private func search(_ live: Live, look key: UUID) {
    let now = tools.now()
    var best: PhoneCacheOffer?
    for folder in live.folders.values.sorted() {
      guard lockedLive(key) != nil else { break }
      let root = URL(fileURLWithPath: folder)
      guard let scope = live.scope(root),
            let found = PhoneCacheOffer(scope: scope, now: now, activity: tools.activity, ledger: tools.ledger,
                                        eligible: eligible) else { continue }
      if best.map({ found.cache.allocated > $0.cache.allocated }) ?? true { best = found }
    }
    lock.lock(); defer { lock.unlock() }
    searching = false
    // A choice that changed while the folders were read takes the offer back before it is shown.
    guard let best, look == key, self.live == live, offer == nil, busy.isEmpty else { return }
    offer = best
    outcome = nil
    answeredHere = false
  }

  /// The user's answer from the registered iPhone. The answer to the offer shown starts the Mac's own check and move
  /// in the background; the same answer again gets the same result. Any other answer only reads a saved result.
  public func receive(_ answer: CacheAnswer?, registration: String) {
    guard let answer else { return }
    lock.lock()
    guard let live, live.registration == registration, !busy.contains(answer.offer),
          outcome.map({ $0.offer != answer.offer || !$0.isFinal }) ?? true else {
      lock.unlock()
      return
    }
    busy.insert(answer.offer)
    let key = look
    let shown = offer?.id == answer.offer ? offer : nil
    if shown != nil {
      // Never offered again, whatever the answer does.
      offer = nil
      answeredHere = true
      outcome = CacheOutcome(offer: answer.offer, state: .working)
    }
    lock.unlock()
    work.async {
      var result: CacheOutcome?
      defer {
        self.lock.lock(); defer { self.lock.unlock() }
        self.busy.remove(answer.offer)
        // A delayed answer cannot replace a newer decision or publish across a change of sharing.
        if self.look == key, let result, shown != nil || !self.answeredHere { self.outcome = result }
      }
      guard self.lockedLive(key) != nil else { return }
      if let shown {
        // A keep asks nothing. Confirmation may take long enough for sharing to stop and resume.
        let confirmed = !answer.approve || self.tools.confirm(shown.scope.root)
        guard self.lockedLive(key) != nil else { return }
        result = confirmed ? self.respond(shown, answer, look: key)
          : CacheOutcome(offer: answer.offer, state: .notMoved,
                         reason: "Your Mac could not confirm this is still the project you chose, so nothing moved.")
      } else {
        result = self.replay(answer, live: live, look: key)
      }
    }
  }

  /// A look at the folders of a moved cache is repeated at most this often; a choice on the latest look is taken at once.
  public static let lookupPause: TimeInterval = 5

  /// Where the folders of the phone's moved cache are now, for the registration that asked.
  public var cacheReturn: CacheReturnView? {
    lock.lock(); defer { lock.unlock() }
    return live == nil ? nil : returned
  }

  /// The phone's request to look up a moved cache, and to put chosen folders back. Only a choice made on the look
  /// shown now, for its number, is taken, and only once; anything else only reads, in the background.
  public func receive(_ request: CacheReturnRequest?, registration: String) {
    guard let request, request.choice.map({ $0.indices.count <= 64 }) ?? true else { return }
    lock.lock()
    let now = tools.now()
    guard let live, live.registration == registration, !returning, !busy.contains(request.offer) else {
      lock.unlock()
      return
    }
    let shown = returned.flatMap { $0.offer == request.offer && $0.folders != nil && !$0.inFlight ? $0 : nil }
    let take = request.choice.map { $0.look == look && $0.generation == shown?.generation } ?? false
    if !take, returned?.offer == request.offer, let lookedAt, now >= lookedAt,
       now.timeIntervalSince(lookedAt) < Self.lookupPause {
      lock.unlock()
      return
    }
    returning = true
    lookedAt = now
    let key = look
    lock.unlock()
    work.async { self.resolve(request, take: take, registration: registration, live: live, look: key) }
  }

  private func resolve(_ request: CacheReturnRequest, take: Bool, registration: String, live: Live, look key: UUID) {
    let back = PhoneCacheReturn(offer: request.offer, target: request.target, revision: request.revision)
    var choice: PhoneCacheReturn.Choice?
    var refused = false
    if take, let chosen = request.choice {
      // The same check as before a move: the receipt's folder must still be the project the user chose.
      if let record = try? tools.ledger.read(),
         let source = PhoneCacheOffer.returnSource(in: record, id: request.offer, target: request.target,
                                                   revision: request.revision, registration: registration),
         tools.confirm(source.scope.root) {
        choice = .init(generation: chosen.generation, indices: chosen.indices)
      } else {
        refused = true
      }
    }
    // Every check reads the live choice now, not the one the request came with.
    let snapshot = back.resolve(registration: registration, current: { self.lockedLive(key) }, ledger: tools.ledger,
                                io: tools.restoreIO, choice: choice)
    let view: CacheReturnView
    if let snapshot, !refused {
      view = CacheReturnView(offer: request.offer, look: key, generation: snapshot.generation,
                             inFlight: snapshot.inFlight, folders: snapshot.folders)
    } else {
      view = CacheReturnView(offer: request.offer, look: key, generation: snapshot?.generation ?? 0,
                             inFlight: snapshot?.inFlight ?? false, folders: nil,
                             reason: refused ? "Your Mac could not confirm this is still the project you chose, so nothing was put back."
                                             : "Your Mac can’t show these folders now. Nothing is put back.")
    }
    lock.lock(); defer { lock.unlock() }
    returning = false
    // Shown only for the look it was made on; a look older than the one shown never replaces it.
    guard self.live?.registration == registration, look == key else { return }
    if let old = returned, old.offer == view.offer, old.folders != nil, view.folders != nil,
       view.generation < old.generation || (view.generation == old.generation && view.inFlight && !old.inFlight) {
      return
    }
    returned = view
  }

  private func lockedLive(_ key: UUID) -> Live? {
    lock.lock(); defer { lock.unlock() }
    return look == key ? live : nil
  }

  /// Waits for the background look and answers in progress. For tests.
  public func settle() { work.sync {} }

  private func current(_ scope: PhoneCacheOffer.Scope) -> PhoneCacheOffer.Scope? {
    guard let live, live.registration == scope.registration, live.revision == scope.revision,
          let now = live.scope(scope.root), now == scope else { return nil }
    return now
  }

  private func lockedCurrent(_ scope: PhoneCacheOffer.Scope, look key: UUID) -> PhoneCacheOffer.Scope? {
    lock.lock(); defer { lock.unlock() }
    return look == key ? current(scope) : nil
  }

  private func respond(_ offer: PhoneCacheOffer, _ answer: CacheAnswer, look key: UUID) -> CacheOutcome {
    var rows: [PhoneCacheOffer.Recovery]?
    var calls = 0
    let mover = tools.mover
    let result = offer.respond(id: answer.offer, target: answer.target, registration: offer.scope.registration,
                               revision: answer.revision, approve: answer.approve,
                               current: { self.lockedCurrent(offer.scope, look: key) }, now: tools.now,
                               activity: tools.activity, ledger: tools.ledger, spent: tools.spent, free: tools.free,
                               restoreIO: tools.restoreIO, recovery: { rows = $0 }, mover: { url in
      // The final eligibility callback also runs outside the lock.
      guard self.lockedCurrent(offer.scope, look: key) != nil else { throw ResultCleanup.Held.changed }
      calls += 1
      return try mover(url)
    })
    return Self.outcome(answer.offer, result, rows: rows, root: offer.scope.root, moverCalled: calls > 0)
  }

  /// An answer to an offer this Mac no longer holds, such as one sent again after a restart: only its saved result.
  private func replay(_ answer: CacheAnswer, live: Live, look key: UUID) -> CacheOutcome {
    var changed = false
    for folder in live.folders.values.sorted() {
      let root = URL(fileURLWithPath: folder)
      guard let scope = live.scope(root) else { continue }
      var rows: [PhoneCacheOffer.Recovery]?
      let found = PhoneCacheOffer.replay(id: answer.offer, target: answer.target, registration: live.registration,
                                         revision: answer.revision, approve: answer.approve,
                                         current: { self.lockedCurrent(scope, look: key) }, ledger: tools.ledger,
                                         recovery: { rows = $0 })
      switch found {
      case nil: return Self.unknown(answer.offer, "Your Mac has no result for this answer. Nothing more moves for it.")
      case .failure(.changed)?: changed = true
      case let result?: return Self.outcome(answer.offer, result, rows: rows, root: root, moverCalled: true)
      }
    }
    return Self.unknown(answer.offer, changed
      ? "Your Mac can’t show this result: what you chose on this iPhone changed since."
      : "Your Mac has no result for this answer. Nothing more moves for it.")
  }

  private static func unknown(_ offer: UUID, _ reason: String) -> CacheOutcome {
    CacheOutcome(offer: offer, state: .unknown, reason: reason)
  }

  static func card(_ offer: PhoneCacheOffer, now: Date) -> CacheOffer {
    let cache = offer.cache
    let tool = switch cache.tool {
    case .cargo: "Cargo"
    case .swiftPM: "Swift Package Manager"
    case .xcode: "Xcode"
    }
    let part = switch cache.part {
    case .incremental: "incremental build data"
    case .dependencies: "built dependencies"
    case .buildScripts: "build script output"
    case .intermediates: "intermediate build files"
    case .index: "code index"
    case .moduleCache: "module cache"
    case .packageDownloads: "downloaded packages"
    }
    return CacheOffer(id: offer.id, target: offer.target, revision: offer.scope.revision,
                      project: offer.scope.root.standardizedFileURL.lastPathComponent, kind: tool + " · " + part,
                      allocated: cache.allocated, lastChanged: cache.modified == .distantPast ? nil : cache.modified,
                      expires: offer.expires, secondsLeft: max(0, offer.expires.timeIntervalSince(now)))
  }

  /// The name of a folder inside the chosen folder, without the path to it.
  static func name(_ path: String, root: URL) -> String {
    let base = (BuildCaches.realRoot(root) ?? root.standardizedFileURL).path
    for prefix in [base, root.standardizedFileURL.path] where path.hasPrefix(prefix + "/") {
      return String(path.dropFirst(prefix.count + 1))
    }
    return URL(fileURLWithPath: path).lastPathComponent
  }

  static func outcome(_ id: UUID, _ result: Result<CacheReceipt?, ResultCleanup.Held>,
                      rows: [PhoneCacheOffer.Recovery]?, root: URL, moverCalled: Bool) -> CacheOutcome {
    let folders = rows.map { $0.map { folder($0, root: root) } }
    switch result {
    case let .success(receipt?):
      return CacheOutcome(offer: id, state: .moved, planned: receipt.planned.count, moved: receipt.moved.count,
                          freeBefore: receipt.freeBefore, freeAfter: receipt.freeAfter, at: receipt.at,
                          folders: receipt.moved.map { .init(name: name($0.original, root: root), state: .moved) })
    case .success(nil):
      return CacheOutcome(offer: id, state: .kept)
    case let .failure(held):
      let away = folders?.contains { [.moved, .held, .unknown].contains($0.state) } ?? false
      if case .incomplete = held {
        return CacheOutcome(offer: id, state: .partial,
                            reason: "Some folders moved, and not all of them could go back. Each one says where it is.",
                            folders: folders)
      }
      if away {
        return CacheOutcome(offer: id, state: .partial,
                            reason: "Moving stopped part way. Each folder says where it is.", folders: folders)
      }
      // A refusal after something moved is not a refusal before anything did.
      if moverCalled, folders == nil, [.changed, .unreadable, .alreadyUsed].contains(held) {
        return unknown(id, "Your Mac started moving the build files but can’t confirm what happened.")
      }
      let reason: String
      switch held {
      case .expired: reason = "The time to decide had passed, so nothing moved."
      case .changed: reason = "The build files changed after they were shown, or what you chose on this iPhone changed, so nothing moved."
      case .gone: reason = "The build files are no longer there."
      case .notReady: reason = "The build files were in use or changed recently, so nothing moved."
      case .wrongFolder: reason = "The build files are not in the folder you chose, so nothing moved."
      case .moveFailed: reason = folders == nil ? "Moving failed, so nothing moved." : "Moving failed, and what had moved was put back."
      case .unreadable: reason = "Your Mac could not read or save its cleanup record, so nothing moved."
      case .alreadyUsed: return unknown(id, "This answer was already used. Your Mac has no result for it.")
      case .incomplete: reason = ""
      }
      return CacheOutcome(offer: id, state: .notMoved, reason: reason, folders: folders)
    }
  }

  static func folder(_ row: PhoneCacheOffer.Recovery, root: URL) -> CacheOutcome.Folder {
    let name = name(row.original, root: root)
    switch row.state {
    case .notMoved: return .init(name: name, state: .notMoved)
    case .moved: return .init(name: name, state: .moved)
    case .restored: return .init(name: name, state: .putBack)
    case let .pending(why): return .init(name: name, state: .held, why: Self.why(why))
    case let .unknown(why): return .init(name: name, state: .unknown, why: why.map(Self.why))
    }
  }

  static func why(_ why: Unrestored.Why) -> String {
    switch why {
    case .occupied: "Something else is in its place now."
    case .missing: "It is no longer where it was moved."
    case .replaced: "What is there now is not what moved."
    case .failed: "It could not be put back."
    }
  }
}
