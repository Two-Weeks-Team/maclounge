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

    private let bindings: [String: String]

    /// Evaluate after applying the settings in this reply. Even a re-selection of exactly
    /// the same folders cannot answer a prompt from before the change.
    public static func current(registration: String, folders: ProjectReadingKeeper.CacheFolders,
                               diskShared: Bool, sharing: PhoneSharing, reply: PhoneStatus? = nil) -> Self? {
      guard diskShared, sharing.sends, reply?.sharingAnswer == nil, reply?.projectAnswer == nil else { return nil }
      let live = Self(registration: registration, folders: folders)
      return live.folders.isEmpty ? nil : live
    }

    /// Require the current keeper's proof in the app. The phone revision still describes folders only.
    public init(registration: String, folders: ProjectReadingKeeper.CacheFolders) {
      let matches = !registration.isEmpty && registration == folders.registration
      self.registration = registration
      self.folders = matches ? folders.paths : [:]
      bindings = matches ? folders.bindings : [:]
      revision = Self.revision(of: self.folders)
    }

    // Unbound fixtures and legacy receipts cannot stand in for an authenticated choice.
    init(registration: String, folders: [String: String]) {
      bindings = [:]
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
      let matches = folders.filter { URL(fileURLWithPath: $0.value).standardizedFileURL.path.utf8.elementsEqual(path.utf8) }
      guard matches.count == 1, let id = matches.first?.key else { return nil }
      return PhoneCacheOffer.Scope(registration: registration, root: root, revision: revision,
                                   projectBinding: bindings[id])
    }
  }

  /// D3 is opt-in. The host must measure and act conditionally on the exact approved object.
  public struct SecondIO {
    public typealias Action = PhoneCacheSecondChoice.Action
    public let readVolume: CacheReceipt.VolumeReader
    public let measure: (Action, PhoneCacheSecondChoice.Phase) -> PhoneCacheSecondChoice.Sample?
    public let perform: (Action) -> UUID?

    public init(readVolume: @escaping CacheReceipt.VolumeReader,
                measure: @escaping (Action, PhoneCacheSecondChoice.Phase) -> PhoneCacheSecondChoice.Sample?,
                perform: @escaping (Action) -> UUID?) {
      self.readVolume = readVolume
      self.measure = measure
      self.perform = perform
    }
  }

  /// An offer as this Mac saved it just before the iPhone can see it. Local only: no paths leave the Mac.
  public struct Proposal: Sendable {
    public let offer: UUID
    public let scope: PhoneCacheOffer.Scope
    public let target: String
    public let cache: BuildCache
    /// The proposal's own saved number and time. A later task pins these; it never works them out afterwards.
    public let stamp: CacheHostStamp

    // The local pin must precede the C7 fact. A team lookup may leave the desk
    // only when that same look has passed its last check and owns the card.
    typealias Handoff = @Sendable (@escaping @Sendable () -> Void) -> Void
    var onAdoption: (@Sendable (@escaping Handoff) -> Void)?
    var isCurrent: (@Sendable () -> Bool)?
  }

  /// What reads and moves files. Tests give synthetic folders and a stand-in for the Trash.
  public struct Tools: @unchecked Sendable {
    public var now: @Sendable () -> Date
    public var activity: CacheActivity
    public var ledger: CacheLedger
    public var spent: SpentApprovals
    public var free: (URL) -> Int64?
    public var restoreIO: ResultCleanup.RestoreIO
    public var second: SecondIO?
    public var survey: CacheSurvey?
    /// No C7 survey or observation unless the local trial host is installed.
    public var trial: CacheTrialLink?
    /// Local lookup only. Return nil unless the current executor, grants and exact
    /// item aliases still match a committed C5 close. Never send these inputs to the phone.
    public var closedRow: (@Sendable (UUID, PhoneCacheOffer.Scope, String, BuildCache) -> CacheMoveBridge.PlanRow?)?
    /// Called once per offer, before the card can be shown, only when the ledger saved its proposal number. It cannot
    /// hold, change or answer the offer. Without a saved number it is not called, so C5 holds for that offer.
    public var proposed: (@Sendable (Proposal) -> Void)?
    /// What the agents on this Mac did for a finished answer, from their own records. Local lookup only; nil when
    /// nothing can be stood behind. It never changes the result or what moves.
    public var team: (@Sendable (UUID) -> CacheTeamNote?)?
    // Clear the local link under the desk lock. No sends or callbacks into the desk.
    var resetTeam: (@Sendable () -> Void)?
    /// Reads the moved object before and after a move, on the same volume, for the receipt only. Separate from D3:
    /// with no second choice the reading still stays with the receipt and grants nothing.
    public var volume: CacheReceipt.VolumeReader?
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
  /// Chosen folders the latest look left out only because of the user's confirmed recent activity there.
  private var kept: [String] = []
  private var outcome: CacheOutcome?
  /// The answer on this screen outranks historical lookups. A lookup itself never owns the screen.
  private var answeredHere = false
  private var busy: Set<UUID> = []
  private var searching = false
  private var notification: (id: UUID, send: Proposal.Handoff)?
  private var searchedAt: Date?
  /// The latest look at a moved cache's folders, and its key: new whenever what may be shown changes.
  private var returned: CacheReturnView?
  private var look = UUID()
  private var returnLook = UUID()
  private var returning = false
  private var answeringSecond: CacheReturnRequest?
  private var preparing: (id: UUID, request: CacheReturnRequest)?
  private struct Pending {
    let request: CacheReturnRequest
    let gate: CacheSecondGate
    let choice: PhoneCacheSecondChoice
  }
  private var pending: Pending?
  private var lookedAt: Date?

  public init(tools: Tools = Tools(), eligible: @escaping @Sendable (BuildCache) -> Bool = PhoneCacheDesk.eligible) {
    self.tools = tools
    self.eligible = eligible
  }

  /// MacLounge's and AgentCottage's own folders and CI work folders are never offered, and neither is a cache whose
  /// place cannot be read.
  public static let eligible: @Sendable (BuildCache) -> Bool = { cache in
    guard let home = BuildCaches.realRoot(URL(fileURLWithPath: cache.home)) else { return false }
    return unprotected(home: home.path, project: cache.project)
  }

  static func unprotected(home: String, project: String) -> Bool {
    let names = (home + "/" + URL(fileURLWithPath: project, isDirectory: true).standardizedFileURL.path).lowercased()
      .split(separator: "/").map(String.init)
    let protected = ["maclounge", "agentcottage"]
    let ci = ["actions-runner", "_work", "maclounge-ci", "github-runner"]
    return !names.contains { name in protected.contains(where: name.contains) || ci.contains(name) }
  }

  /// With every poll: what may be offered now. Nil, another registration or another choice of folders takes the
  /// offer back at once, and the result of an earlier answer is no longer shown.
  public func update(_ live: Live?) {
    lock.lock(); defer { lock.unlock() }
    tools.survey?.update(live)
    if live != self.live {
      tools.resetTeam?()
      self.live = live
      // Equal settings after a pause are a new look. Only the saved receipts survive it.
      notification = nil
      look = UUID()
      offer = nil
      kept = []
      outcome = nil
      answeredHere = false
      searchedAt = nil
      resetReturns()
    }
  }

  /// The offer to show on the iPhone now, while it can still be answered.
  public var cacheOffer: CacheOffer? {
    lock.lock(); defer { lock.unlock() }
    guard let offer, notification?.id != offer.id, current(offer.scope) != nil else { return nil }
    let now = tools.now()
    // Past its time it is no longer shown, and is kept so a late answer is told it came too late.
    guard now < offer.expires else { return nil }
    return Self.card(offer, now: now, kept: kept)
  }

  /// Internal checks compare only the receipt. They must not consume the next phone explanation.
  var receiptOutcome: CacheOutcome? {
    lock.lock()
    defer { lock.unlock() }
    return live == nil ? nil : outcome
  }

  /// Outbound poll only. Read the single-use explanation outside the lock.
  public var cacheOutcome: CacheOutcome? {
    let shown = receiptOutcome
    guard let shown, shown.isFinal, let lookup = tools.team else { return shown }
    return shown.with(team: lookup(shown.offer))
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
    notification = nil
    searchedAt = now
    let key = look, session = returnLook
    lock.unlock()
    work.async { self.search(live, look: key, session: session) }
  }

  private func search(_ live: Live, look key: UUID, session: UUID) {
    defer {
      lock.withLock {
        if notification?.id != offer?.id { notification = nil }
        searching = false
      }
    }
    let now = tools.now()
    let trial: CacheTrialLink.Search?
    if let link = tools.trial {
      switch link.enrollment(live.registration) {
      case .ordinary: trial = nil
      case .participating:
        guard let survey = tools.survey else { link.held(.authority); return }
        trial = CacheTrialLink.Search(link: link, live: live, survey: survey, at: now, now: tools.now,
                                      selected: { self.lockedLive(key) == live })
      case nil: link.held(.enrollment); return
      }
    } else { trial = nil }

    var best: PhoneCacheOffer?
    var keptHere: [String] = []
    var checks: [(CacheSurvey.Ticket, [CacheCandidate])] = []
    func finish(asked: PhoneCacheOffer?) {
      for (ticket, rows) in checks {
        tools.survey?.finish(rows, ticket: ticket, asked: asked) {
          self.lockedCurrent(ticket.selection, look: key) != nil
        }
      }
    }
    func valid() -> Bool {
      if let trial {
        if let best, !eligible(best.cache) { trial.fail(.changed); return false }
        return trial.valid(best)
      }
      if let link = tools.trial, link.enrollment(live.registration) != .ordinary {
        link.held(.enrollment)
        return false
      }
      return true
    }
    var published: PhoneCacheOffer?
    defer {
      if let trial {
        // An invalidated C7 look must never attach an unpublished card to C6.
        finish(asked: published)
        if let reason = trial.failure { trial.link.held(reason) }
      }
    }
    for folder in live.folders.values.sorted() {
      guard lockedLive(key) != nil, trial?.failure == nil else { break }
      let root = URL(fileURLWithPath: folder)
      guard let scope = live.scope(root) else { trial?.fail(.authority); continue }
      let ticket = tools.survey?.begin(scope, at: now)
      let audit = ticket != nil || trial != nil ? CacheScan.Audit() : nil
      let look = CacheScan.$audit.withValue(audit) {
        PhoneCacheOffer.look(scope: scope, now: now, activity: tools.activity, ledger: tools.ledger, trial: trial,
                             observed: { rows in
          if let ticket, audit?.complete == true { checks.append((ticket, rows)) }
        }, eligible: eligible)
      }
      if look.keptByActivity { keptHere.append(root.standardizedFileURL.lastPathComponent) }
      guard let found = look.offer else { continue }
      if best.map({ found.cache.allocated > $0.cache.allocated }) ?? true { best = found }
    }
    guard valid() else { return }
    if trial == nil { finish(asked: best) }
    if best != nil, lockedLive(key) != nil { best?.proposed = tools.ledger.stampProposal(at: now) }
    guard let best else { return }
    if let trial {
      // Leave room for C4's successful completion and a readable through number.
      guard let stamp = best.proposed, stamp.sequence < Int.max - 1 else { trial.fail(.stamp); return }
      guard valid() else { return }
    }
    // Keep the local copy before saving the trial. Do not contact the team here.
    if let stamp = best.proposed {
      var proposal = Proposal(offer: best.id, scope: best.scope, target: best.target, cache: best.cache, stamp: stamp)
      proposal.isCurrent = { [weak self, id = best.id] in
        guard let self else { return false }
        let now = self.tools.now()
        return self.lock.withLock {
          guard self.look == key, self.returnLook == session, let offer = self.offer else { return false }
          return offer.id == id && now < offer.expires
        }
      }
      proposal.onAdoption = { [weak self, id = best.id] send in
        guard let self else { return }
        let adopted = self.lock.withLock {
          guard self.look == key, self.returnLook == session else { return false }
          if self.offer?.id == id { return self.notification == nil }
          if self.searching && self.notification == nil { self.notification = (id, send) }
          return false
        }
        if adopted { send({}) }
      }
      tools.proposed?(proposal)
      if let trial {
        guard valid(), trial.save(proposal, for: best, ledger: tools.ledger) else { return }
      }
    }
    guard valid() else { return }
    let notify: Proposal.Handoff? = lock.withLock {
      guard look == key, self.live == live, offer == nil, busy.isEmpty else { trial?.fail(.unpublished); return nil }
      offer = best
      published = best
      kept = keptHere.sorted()
      outcome = nil
      answeredHere = false
      guard returnLook == session, notification?.id == best.id else { notification = nil; return nil }
      return notification?.send
    }
    // A queued handoff finishes after the local send or refusal, never after waiting
    // for a reply. A late completion cannot release a different card.
    notify? { [weak self, id = best.id] in
      guard let self else { return }
      self.lock.withLock { if self.notification?.id == id { self.notification = nil } }
    }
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
    guard live != nil, let view = returned else { return nil }
    guard let question = pending?.gate.question(current: view, now: tools.now()) else {
      pending = nil
      return view
    }
    return CacheReturnView(offer: view.offer, look: view.look, generation: view.generation,
                           inFlight: view.inFlight, folders: view.folders, question: question)
  }

  /// One authenticated reply from the registered iPhone. What it changed about sharing and the chosen folders applies
  /// first, so a cache answer or return request in the same reply is judged by the newest choice, never by the one the
  /// Mac sent before it.
  public func receive(_ answer: CacheAnswer?, _ request: CacheReturnRequest?, live: Live?, registration: String) {
    update(live)
    receive(answer, registration: registration)
    receive(request, registration: registration)
  }

  /// Call at disconnect or session replacement, including reauthentication with unchanged settings.
  public func interruptReturns() {
    lock.lock(); defer { lock.unlock() }
    resetReturns()
  }

  private func resetReturns() {
    returnLook = UUID()
    returned = nil
    lookedAt = nil
    cancelQuestion()
  }

  private func cancelQuestion() {
    preparing = nil
    pending?.gate.invalidate()
    pending = nil
  }

  /// An explicit Mac invitation on a settled lookup. Neither a poll nor a replay creates one.
  public func askSecond(for request: CacheReturnRequest, on view: CacheReturnView, index: Int,
                        expires: Date, registration: String) {
    lock.lock(); defer { lock.unlock() }
    guard let io = tools.second, live?.registration == registration, !registration.isEmpty,
          preparing == nil, !returning, answeringSecond == nil, pending == nil,
          view == returned, view.look == returnLook, view.offer == request.offer,
          !view.inFlight, let folders = view.folders, folders.indices.contains(index),
          folders[index].state == .moved, request.choice == nil, request.second == nil else { return }
    let id = UUID()
    preparing = (id, request)
    work.async {
      let question = self.prepare(request, view, index, expires, registration, io)
      self.lock.lock(); defer { self.lock.unlock() }
      guard self.returnLook == view.look, self.preparing?.id == id else { return }
      self.preparing = nil
      if self.returned == view { self.pending = question }
    }
  }

  private func prepare(_ request: CacheReturnRequest, _ view: CacheReturnView, _ index: Int,
                       _ expires: Date, _ registration: String, _ io: SecondIO) -> Pending? {
    let start = tools.now()
    guard start < expires, returnLive(view.look) != nil, let record = try? tools.ledger.read(),
          let source = PhoneCacheOffer.returnSource(in: record, id: request.offer, target: request.target,
                                                    revision: request.revision, registration: registration),
          source.receipt.moved.indices.contains(index),
          returnLive(view.look)?.scope(source.scope.root) == source.scope,
          tools.confirm(source.scope.root), returnLive(view.look) != nil else { return nil }
    let item = source.receipt.moved[index]
    guard let volume = record.currentMoveVolume(offer: request.offer, target: request.target,
            revision: request.revision, registration: registration, index: index, item: item, read: io.readVolume),
          let choice = PhoneCacheSecondChoice(
            offer: request.offer, target: request.target, revision: request.revision,
            generation: view.generation, index: index, registration: registration, expires: expires,
            ledger: tools.ledger, current: { [weak self] in self?.returnLive(view.look) },
            now: tools.now, io: tools.restoreIO, verifiedVolume: { id, row, moved in
              // After its own durable claim the row is in flight. Recheck the pinned object directly.
              guard id == request.offer, row == index, moved == item,
                    let reading = io.readVolume(item.trashed), reading.matches(item.trashed, item),
                    reading.volume == volume else { return nil }
              return volume.uuidString
            }),
          let gate = CacheSecondGate(decision: choice.id, request: request, view: view, index: index,
                                     now: start, expires: expires) else { return nil }
    return Pending(request: request, gate: gate, choice: choice)
  }

  private func returnLive(_ key: UUID) -> Live? {
    lock.lock(); defer { lock.unlock() }
    return returnLook == key ? live : nil
  }

  /// Accept a D2 choice on this look or a separate answer on the retained D3 question.
  /// A nil request from this registration ends the lookup. No answer is recovered from disk.
  public func receive(_ request: CacheReturnRequest?, registration: String) {
    lock.lock(); defer { lock.unlock() }
    guard let live, live.registration == registration else { return }
    guard let request else {
      if returned != nil || returning || answeringSecond != nil { resetReturns() }
      return
    }
    let now = tools.now()
    let key = returnLook
    if let active = answeringSecond {
      // Replacing the lookup interrupts the old request. A competing decision cannot replace it.
      if request.choice == nil, request.second == nil, active != request { resetReturns() }
      return
    }
    guard !busy.contains(request.offer) else { return }
    // A replay for another look must not dismiss a newer question. Only a status for
    // this exact decision retires it (including status arriving before the answer).
    if pending != nil || preparing != nil {
      if let choice = request.choice {
        guard choice.look == key, choice.generation == returned?.generation,
              request.offer == returned?.offer else { return }
      }
      if let reply = request.second {
        guard pending?.gate.question(current: returned, now: now)?.key == reply.key else { return }
      }
    }
    if let reply = request.second, reply.choice != .status {
      // A single-use answer may arrive during a read-only refresh. Queue behind that read.
      guard let pending, let answer = pending.gate.take(request, current: returned, now: now) else { return }
      self.pending = nil
      answeringSecond = pending.request
      work.async {
        self.answer(pending.choice, request, registration, key, approve: answer == .approvePermanently)
        self.resolve(request, take: false, registration: registration, look: key, answered: true)
      }
      return
    }
    if let original = pending?.request ?? preparing?.request, original != request { cancelQuestion() }
    guard !returning, request.choice.map({ $0.indices.count <= 64 }) ?? true else { return }
    let shown = returned.flatMap { $0.offer == request.offer && $0.folders != nil && !$0.inFlight ? $0 : nil }
    let take = request.choice.map { $0.look == key && $0.generation == shown?.generation } ?? false
    if !take, request.second == nil, returned?.offer == request.offer, let lookedAt, now >= lookedAt,
       now.timeIntervalSince(lookedAt) < Self.lookupPause { return }
    returning = true
    lookedAt = now
    work.async { self.resolve(request, take: take, registration: registration, look: key) }
  }

  private func answer(_ choice: PhoneCacheSecondChoice, _ request: CacheReturnRequest,
                      _ registration: String, _ key: UUID, approve: Bool) {
    guard let io = tools.second, returnLive(key) != nil, let record = try? tools.ledger.read(),
          let source = PhoneCacheOffer.returnSource(in: record, id: request.offer, target: request.target,
                                                    revision: request.revision, registration: registration),
          tools.confirm(source.scope.root), returnLive(key)?.scope(source.scope.root) == source.scope else { return }
    _ = choice.decide(id: choice.id, registration: registration, approve: approve, measure: { action, phase in
      let sample = io.measure(action, phase)
      // The project may have been detached during sampling. Refuse before ready() rechecks the item.
      if phase == .before {
        guard self.returnLive(key) != nil, self.tools.confirm(source.scope.root),
              self.returnLive(key)?.scope(source.scope.root) == source.scope else { return nil }
      }
      return sample
    }, perform: { action in
      guard self.returnLive(key) != nil else { return nil }
      return io.perform(action)
    })
  }

  private func resolve(_ request: CacheReturnRequest, take: Bool, registration: String, look key: UUID,
                       answered: Bool = false) {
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
    let snapshot = back.resolve(registration: registration, current: { self.returnLive(key) }, ledger: tools.ledger,
                                io: tools.restoreIO, choice: choice, now: tools.now)
    let view: CacheReturnView
    if let snapshot, !refused {
      var result: CacheSecondResult?
      if let id = request.second?.key, id.offer == request.offer, id.generation >= 0,
         id.generation < snapshot.generation, snapshot.folders.indices.contains(id.index),
         let saved = snapshot.secondChoices[id.decision],
         let state = CacheSecondResult.State(rawValue: saved.state.rawValue),
         let record = try? tools.ledger.read(),
         let source = PhoneCacheOffer.returnSource(in: record, id: request.offer, target: request.target,
                                                   revision: request.revision, registration: registration),
         let row = source.receipt.measurement(offer: id.offer, index: id.index),
         row.after.volume.uuidString == saved.volume, tools.confirm(source.scope.root) {
        result = CacheSecondResult(matching: id, decision: saved.decision, offer: saved.offer,
                                   index: saved.index, state: state, verifiedDeltaBytes: saved.deltaBytes)
      }
      view = CacheReturnView(offer: request.offer, look: key, generation: snapshot.generation,
                             inFlight: snapshot.inFlight, folders: snapshot.folders, secondResult: result)
    } else {
      view = CacheReturnView(offer: request.offer, look: key, generation: snapshot?.generation ?? 0,
                             inFlight: snapshot?.inFlight ?? false, folders: nil,
                             reason: refused ? "Your Mac could not confirm this is still the project you chose, so nothing was put back."
                                             : "Your Mac can’t show these folders now. Nothing is put back.")
    }
    lock.lock(); defer { lock.unlock() }
    if answered { answeringSecond = nil } else { returning = false }
    // Shown only for the look it was made on; a look older than the one shown never replaces it.
    guard self.live?.registration == registration, returnLook == key else { return }
    if let old = returned, old.offer == view.offer, old.folders != nil, view.folders != nil,
       view.generation < old.generation || (view.generation == old.generation && view.inFlight && !old.inFlight) {
      return
    }
    if let pending, pending.gate.question(current: view, now: tools.now()) == nil { self.pending = nil }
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

  // C5 evidence only. A missing or stale close must not change C4's decision.
  static func pendingRow(_ answer: CacheAnswer, offer: UUID, scope: PhoneCacheOffer.Scope,
                         target: String, count: Int, current: () -> Bool,
                         lookup: () -> CacheMoveBridge.PlanRow?) -> CacheMoveBridge.PlanRow? {
    guard answer.approve, answer.offer == offer, answer.target == target,
          answer.revision == scope.revision, current(), let row = lookup(), current(),
          row.offer == offer, row.index >= 0, row.index < count,
          row.selection == CacheMoveBridge.selectionKey(offer: offer, scope: scope, target: target, index: row.index)
    else { return nil }
    return row
  }

  private func respond(_ offer: PhoneCacheOffer, _ answer: CacheAnswer, look key: UUID) -> CacheOutcome {
    var rows: [PhoneCacheOffer.Recovery]?
    var calls = 0
    let mover = tools.mover
    // Capture once on the live offer, before C4 consumes the answer. Replay never binds.
    var pending = offer
    if let lookup = tools.closedRow {
      pending.closedPlan = Self.pendingRow(answer, offer: offer.id, scope: offer.scope,
        target: offer.target, count: offer.cache.folders.count,
        current: { self.lockedCurrent(offer.scope, look: key) != nil },
        lookup: { lookup(offer.id, offer.scope, offer.target, offer.cache) })
    }
    let result = pending.respond(id: answer.offer, target: answer.target, registration: offer.scope.registration,
                               revision: answer.revision, approve: answer.approve,
                               current: { self.lockedCurrent(offer.scope, look: key) }, now: tools.now,
                               activity: tools.activity, ledger: tools.ledger, spent: tools.spent, free: tools.free,
                               readVolume: tools.second?.readVolume ?? tools.volume, restoreIO: tools.restoreIO,
                               recovery: { rows = $0 }, mover: { url in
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

  static func card(_ offer: PhoneCacheOffer, now: Date, kept: [String] = []) -> CacheOffer {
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
                      expires: offer.expires, secondsLeft: max(0, offer.expires.timeIntervalSince(now)),
                      keptByActivity: kept.isEmpty ? nil : kept)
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
      // Each sentence says only what the rows show: a folder seen in the Trash, one seen back in its place, one whose
      // place is not known, and one that never moved.
      let states = folders?.map(\.state) ?? []
      let inTrash = states.filter { $0 == .moved || $0 == .held }.count
      let back = states.filter { $0 == .putBack }.count
      let unknownRows = states.filter { $0 == .unknown }.count
      if inTrash > 0 {
        let reason: String
        if case .incomplete = held {
          reason = "Some folders moved, and not all of them could go back. Each one says where it is."
        } else {
          reason = "Moving stopped part way. Each folder says where it is."
        }
        return CacheOutcome(offer: id, state: .partial, reason: reason, folders: folders)
      }
      if unknownRows > 0 {
        // Where the folder is was not seen: this says neither that it moved nor that it stayed.
        let reason = "Your Mac can’t confirm where \(Self.count(unknownRows)) " + (unknownRows == 1 ? "is" : "are")
          + " now, so it moves nothing more for this answer."
          + (back > 0 ? " It put back \(Self.count(back)) that had moved." : "")
        return CacheOutcome(offer: id, state: .unknown, reason: reason, folders: folders)
      }
      // A refusal after something moved is not a refusal before anything did.
      if moverCalled, folders == nil, [.changed, .unreadable, .alreadyUsed].contains(held) {
        return unknown(id, "Your Mac started moving the build files but can’t confirm what happened.")
      }
      if back > 0 {
        // Something moved, and every folder that moved was seen back in its place.
        let cause: String
        switch held {
        case .expired: cause = "The time to decide ran out while the folders were moving"
        case .changed: cause = "The build files changed while they were moving"
        case .gone: cause = "Some build files were no longer there"
        case .notReady: cause = "The build files came into use while they were moving"
        case .wrongFolder: cause = "The build files were no longer in the folder you chose"
        case .moveFailed: cause = "Moving failed part way"
        case .unreadable: cause = "Your Mac could not save its cleanup record"
        case .alreadyUsed, .incomplete: cause = "Moving stopped"
        }
        return CacheOutcome(offer: id, state: .notMoved,
                            reason: cause + ", so your Mac put back the \(Self.count(back)) that had moved. "
                              + "None of them is in the Trash.",
                            folders: folders)
      }
      let reason: String
      switch held {
      case .expired: reason = "The time to decide had passed, so nothing moved."
      case .changed: reason = "The build files changed after they were shown, or what you chose on this iPhone changed, so nothing moved."
      case .gone: reason = "The build files are no longer there."
      case .notReady: reason = "The build files were in use or changed recently, so nothing moved."
      case .wrongFolder: reason = "The build files are not in the folder you chose, so nothing moved."
      case .moveFailed: reason = "Moving failed, so nothing moved."
      case .unreadable: reason = "Your Mac could not read or save its cleanup record, so nothing moved."
      case .alreadyUsed: return unknown(id, "This answer was already used. Your Mac has no result for it.")
      case .incomplete: reason = ""
      }
      return CacheOutcome(offer: id, state: .notMoved, reason: reason, folders: folders)
    }
  }

  /// "1 folder" or "3 folders".
  static func count(_ n: Int) -> String { n == 1 ? "1 folder" : "\(n) folders" }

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
