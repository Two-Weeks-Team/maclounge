import Foundation

/// One build cache the Mac offers to move to the Trash, as the iPhone shows it. The Mac keeps the approval itself and
/// checks the cache again before anything moves; the iPhone gets only what it shows and the IDs it answers with. No
/// path leaves the Mac.
public struct CacheOffer: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  /// The Mac's digest of exactly what was shown, sent back with the answer.
  public let target: String
  /// The choice of folders the offer was made for. An answer for another revision moves nothing.
  public let revision: Int
  /// The name of the folder the user chose on this iPhone.
  public let project: String
  /// What the build tool keeps there, such as "Cargo · incremental build data".
  public let kind: String
  /// What it takes on disk now, in bytes. Moving it to the Trash frees nothing until the Trash is emptied.
  public let allocated: Int64
  public let lastChanged: Date?
  /// When the Mac stops taking an answer.
  public let expires: Date
  /// Seconds left when the Mac sent it. The iPhone counts from when it arrived, so a clock that differs does not keep
  /// the choice open after the Mac stopped taking it.
  public let secondsLeft: Double
  /// The names of chosen folders where a cache was not offered only because the user confirmed recent activity in
  /// that project, for this registration. Older Macs omit it. A folder not named here says nothing about activity.
  public let keptByActivity: [String]?
  public var experience: CacheTeamNote?

  public init(id: UUID, target: String, revision: Int, project: String, kind: String, allocated: Int64,
              lastChanged: Date?, expires: Date, secondsLeft: Double, keptByActivity: [String]? = nil) {
    self.id = id
    self.target = target
    self.revision = revision
    self.project = project
    self.kind = kind
    self.allocated = allocated
    self.lastChanged = lastChanged
    self.expires = expires
    self.secondsLeft = secondsLeft
    self.keptByActivity = keptByActivity
  }
}

/// The user's choice on one offer: move it to the Trash, or keep it. Sent until the Mac's outcome names the offer.
public struct CacheAnswer: Codable, Equatable, Sendable {
  public let offer: UUID
  public let target: String
  public let revision: Int
  public let approve: Bool

  public init(offer: UUID, target: String, revision: Int, approve: Bool) {
    self.offer = offer
    self.target = target
    self.revision = revision
    self.approve = approve
  }
}

/// What the Mac did with an answer, from its own record. Measurements the Mac did not take are left out.
public struct CacheOutcome: Codable, Equatable, Sendable {
  public enum State: String, Codable, Sendable {
    /// The Mac took the answer and is checking the cache again and moving it.
    case working
    case moved
    /// The user chose to keep it. Nothing moved.
    case kept
    /// Nothing moved; `reason` says why.
    case notMoved
    /// Some folders moved and not all of them went back. Each folder says where it is.
    case partial
    /// The Mac has no result it can vouch for. Nothing more is moved for this answer.
    case unknown
  }

  public struct Folder: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case notMoved, moved, putBack, held, unknown }
    /// The folder's place inside the chosen folder, such as "target/debug/incremental".
    public let name: String
    public let state: State
    public let why: String?

    public init(name: String, state: State, why: String? = nil) {
      self.name = name
      self.state = state
      self.why = why
    }
  }

  public let offer: UUID
  public let state: State
  public let reason: String?
  public let planned: Int?
  public let moved: Int?
  public let freeBefore: Int64?
  public let freeAfter: Int64?
  public let at: Date?
  public let folders: [Folder]?
  /// The agents' part, kept apart from the person's answer. Absent when the Mac has nothing it can stand behind.
  public let team: CacheTeamNote?

  public init(offer: UUID, state: State, reason: String? = nil, planned: Int? = nil, moved: Int? = nil,
              freeBefore: Int64? = nil, freeAfter: Int64? = nil, at: Date? = nil, folders: [Folder]? = nil,
              team: CacheTeamNote? = nil) {
    self.offer = offer
    self.state = state
    self.reason = reason
    self.planned = planned
    self.moved = moved
    self.freeBefore = freeBefore
    self.freeAfter = freeAfter
    self.at = at
    self.folders = folders
    self.team = team
  }

  public func with(team: CacheTeamNote?) -> CacheOutcome {
    CacheOutcome(offer: offer, state: state, reason: reason, planned: planned, moved: moved, freeBefore: freeBefore,
                 freeAfter: freeAfter, at: at, folders: folders, team: team)
  }

  public var isFinal: Bool { state != .working }

  /// What the cat says about it in the room, from what the folders show and nothing more.
  public var catLine: String { Self.catLine(state, folders: folders) }

  static func catLine(_ state: State, folders: [Folder]?) -> String {
    switch state {
    case .working: "I’m checking the build files again and moving them."
    case .moved: "I moved the build files to the Trash."
    case .kept: "I kept the build files."
    case .notMoved:
      folders?.contains { $0.state == .putBack } == true
        ? "I put back the build files that had moved." : "The build files didn’t move."
    case .partial: "Some build files are still in the Trash."
    case .unknown: "I can’t tell what happened to the build files."
    }
  }

  /// What a result whose folders can't be shown now still tells: how many folders the Mac reported in each state,
  /// what is not known, and what can still happen. No folder or project name.
  static func summary(_ state: State, _ rows: [Folder]) -> String {
    let inTrash = rows.filter { $0.state == .moved || $0.state == .held }.count
    let back = rows.filter { $0.state == .putBack }.count
    let unknown = rows.filter { $0.state == .unknown }.count
    let stayed = rows.filter { $0.state == .notMoved }.count
    var counts: [String] = []
    if inTrash > 0 { counts.append("\(inTrash) still in the Trash") }
    if back > 0 { counts.append("\(back) put back") }
    if unknown > 0 { counts.append("\(unknown) not known") }
    if stayed > 0 { counts.append("\(stayed) not moved") }
    var sentences: [String] = []
    switch state {
    case .partial: sentences.append("Moving stopped part way.")
    case .unknown: sentences.append("Your Mac can’t confirm where every folder is.")
    default: sentences.append(back > 0 ? "Moving stopped, and what had moved was put back." : "Nothing moved.")
    }
    sentences.append("Your Mac’s result counted \(rows.count == 1 ? "1 folder" : "\(rows.count) folders"): "
                     + counts.joined(separator: ", ") + ".")
    if unknown > 0 { sentences.append("Where \(unknown == 1 ? "that one is" : "those are") isn’t known.") }
    if inTrash > 0 {
      sentences.append("Folders in the Trash stay there until they are put back or the Trash is emptied.")
    }
    sentences.append("Nothing more happens for this answer.")
    sentences.append("Folder names aren’t shown again, because this iPhone can’t confirm their project now.")
    return sentences.joined(separator: " ")
  }

  // A changed project or a pending setting can also end delivery. Only the missing
  // final reply and the end of retransmission are known, including on older phones.
  fileprivate static let stoppedAnswer = "No final result came back. This iPhone won’t resend that answer."

  /// Sentences for the result board, each from a value the Mac sent.
  public func lines(bytes: (Int64) -> String) -> [String] {
    var lines: [String] = []
    switch state {
    case .working: lines.append("Your Mac is checking the build files again before it moves them.")
    case .moved:
      if let moved, let planned { lines.append("Moved to the Trash: \(moved) of \(planned) \(planned == 1 ? "folder" : "folders").") }
      else { lines.append("Moved to the Trash.") }
    case .kept: lines.append("Kept. Nothing moved.")
    case .notMoved, .partial, .unknown: break
    }
    if let reason {
      let oldNotice = "Sharing stopped before your Mac said what happened. Nothing more is sent for this answer."
      lines.append(state == .unknown && reason == oldNotice ? Self.stoppedAnswer : reason)
    }
    if let freeBefore, let freeAfter {
      lines.append("Free space before: \(bytes(freeBefore)). After: \(bytes(freeAfter)).")
    }
    if state == .moved { lines.append("Moving files to the Trash alone doesn’t free space.") }
    return lines
  }
}

extension CacheOutcome.Folder.State {
  public var title: String {
    switch self {
    case .notMoved: "Not moved"
    case .moved: "In the Trash"
    case .putBack: "Put back"
    case .held: "Still in the Trash"
    case .unknown: "Not known"
    }
  }
}

/// One position on one Mac look. The decision ID belongs to the separate, retained Mac question.
/// Use the corresponding return folder's display label. No locations, volume IDs or registration data here.
public struct CacheSecondKey: Codable, Equatable, Sendable {
  public let decision: UUID
  public let offer: UUID
  public let look: UUID
  public let generation: Int
  public let index: Int

  fileprivate func matches(_ view: CacheReturnView) -> Bool {
    guard decision != offer, offer == view.offer, look == view.look, generation == view.generation,
          generation >= 0, generation < Int.max, !view.inFlight, view.reason == nil,
          let folders = view.folders, folders.indices.contains(index) else { return false }
    return folders[index].state == .moved
  }
}

public struct CacheSecondQuestion: Codable, Equatable, Sendable {
  public let key: CacheSecondKey
  public let secondsLeft: TimeInterval
}

public struct CacheSecondReply: Codable, Equatable, Sendable {
  public enum Choice: String, Codable, Sendable { case status, decline, approvePermanently }
  public let key: CacheSecondKey
  public let choice: Choice
}

public struct CacheSecondResult: Codable, Equatable, Sendable {
  public enum State: String, Codable, Sendable { case cancelled, expired, blocked, unknown, completed }
  public let key: CacheSecondKey
  public let state: State
  private let change: Int64?
  public var deltaBytes: Int64? { state == .completed ? change : nil }

  /// Supply the original Mac outcome fields and its validated deltaBytes, never the move size.
  public init?(matching key: CacheSecondKey, decision: UUID, offer: UUID, index: Int,
               state: State, verifiedDeltaBytes: Int64?) {
    guard key.decision == decision, key.offer == offer, key.index == index else { return nil }
    self.init(key: key, state: state, verifiedDeltaBytes: verifiedDeltaBytes)
  }

  init(key: CacheSecondKey, state: State, verifiedDeltaBytes: Int64? = nil) {
    self.key = key
    self.state = state
    change = state == .completed ? verifiedDeltaBytes : nil
  }
}

/// Mac only. Retain alongside the verified PhoneCacheSecondChoice on the same serialized desk.
/// Invalidate on disconnect, loss of scope or a competing choice. Never recreate from a reply.
public final class CacheSecondGate {
  private let key: CacheSecondKey
  private let target: String
  private let revision: Int
  private let folder: CacheOutcome.Folder
  private let start: Date
  private let expires: Date
  private var open = true

  public init?(decision: UUID, request: CacheReturnRequest, view: CacheReturnView,
               index: Int, now: Date, expires: Date) {
    let key = CacheSecondKey(decision: decision, offer: request.offer, look: view.look,
                             generation: view.generation, index: index)
    guard request.choice == nil, request.second == nil, now < expires, key.matches(view),
          let folders = view.folders else { return nil }
    folder = folders[index]
    self.key = key
    target = request.target
    revision = request.revision
    start = now
    self.expires = expires
  }

  public func invalidate() { open = false }

  public func question(current: CacheReturnView?, now: Date) -> CacheSecondQuestion? {
    guard open, let current, key.matches(current), current.folders?[key.index] == folder,
          now >= start, now < expires,
          expires.timeIntervalSince(now).isFinite else {
      invalidate()
      return nil
    }
    return CacheSecondQuestion(key: key, secondsLeft: expires.timeIntervalSince(now))
  }

  /// Route only an explicit answer to the retained Mac object. Its authorization and ledger checks still apply.
  public func take(_ request: CacheReturnRequest, current: CacheReturnView?, now: Date) -> CacheSecondReply.Choice? {
    guard question(current: current, now: now) != nil else { return nil }
    guard request.offer == key.offer, request.target == target, request.revision == revision,
          request.choice == nil else { invalidate(); return nil }
    guard let reply = request.second, reply.key == key else { return nil }
    invalidate()
    return reply.choice == .status ? nil : reply.choice
  }
}

/// The iPhone asks where each folder of one moved cache is now, and may ask to put chosen ones back. It names the
/// answer that moved them and places in the Mac's receipt, never a path.
public struct CacheReturnRequest: Codable, Equatable, Sendable {
  public struct Choice: Codable, Equatable, Sendable {
    /// The Mac's look it was chosen on. A choice made before sharing stopped, before a restart or before another
    /// choice of folders names an older look and puts nothing back.
    public let look: UUID
    /// The number of put-backs that look showed. Each number puts back once, whatever is sent again.
    public let generation: Int
    /// Places in the receipt, from 0.
    public let indices: [Int]

    public init(look: UUID, generation: Int, indices: [Int]) {
      self.look = look
      self.generation = generation
      self.indices = indices
    }
  }

  public let offer: UUID
  public let target: String
  public let revision: Int
  /// When both choice and second are nil this only asks where the folders are now.
  public let choice: Choice?
  public let second: CacheSecondReply?

  public init(offer: UUID, target: String, revision: Int, choice: Choice? = nil) {
    self.offer = offer
    self.target = target
    self.revision = revision
    self.choice = choice
    second = nil
  }

  fileprivate init(_ current: CacheDecision.Returning, second: CacheSecondReply) {
    offer = current.offer
    target = current.target
    revision = current.revision
    choice = nil
    self.second = second
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    offer = try c.decode(UUID.self, forKey: .offer)
    target = try c.decode(String.self, forKey: .target)
    revision = try c.decode(Int.self, forKey: .revision)
    choice = try c.decodeIfPresent(Choice.self, forKey: .choice)
    second = try c.decodeIfPresent(CacheSecondReply.self, forKey: .second)
    guard choice == nil || second == nil else {
      throw DecodingError.dataCorruptedError(forKey: .second, in: c, debugDescription: "Conflicting cache choices")
    }
  }
}

/// Where each folder of one moved cache is now, from the Mac's own receipt and a fresh look, in the receipt's order.
public struct CacheReturnView: Codable, Equatable, Sendable {
  public let offer: UUID
  /// New whenever what may be shown changes on the Mac, and with every start of the app.
  public let look: UUID
  /// Counts the put-backs of this receipt. A choice names the number it was made on.
  public let generation: Int
  /// A put back started and was not recorded as finished. Nothing more is put back from this receipt until it is.
  public let inFlight: Bool
  /// Nil when the Mac can't show them now; `reason` says why. Nothing is put back then.
  public let folders: [CacheOutcome.Folder]?
  public let reason: String?

  public let question: CacheSecondQuestion?
  public let secondResult: CacheSecondResult?

  public init(offer: UUID, look: UUID, generation: Int, inFlight: Bool, folders: [CacheOutcome.Folder]?,
              reason: String? = nil, question: CacheSecondQuestion? = nil,
              secondResult: CacheSecondResult? = nil) {
    self.question = question
    self.secondResult = secondResult
    self.offer = offer
    self.look = look
    self.generation = generation
    self.inFlight = inFlight
    self.folders = folders
    self.reason = reason
  }
}

/// The iPhone side of a cache offer: the offer the Mac shows now, and the user's answer until the Mac's final outcome
/// for it. An answer is given once per offer and never for an offer that is gone or past its time.
public struct CacheDecision: Equatable, Sendable {
  /// Local continuity proof for a queued answer, never a grant or part of PhoneStatus.
  public struct Scope: Codable, Equatable, Sendable {
    private let revision: UUID
    private let question: UUID
    private let projects: [String]

    public init(revision: UUID, question: ProjectQuestion) {
      self.revision = revision
      self.question = question.id
      projects = question.reading.sorted()
    }
  }

  public var scope: Scope?

  /// What a relaunch keeps: the answer still on its way, and the latest outcome.
  public struct Saved: Codable, Equatable, Sendable {
    public var answer: CacheAnswer?
    public var outcome: CacheOutcome?
    public var scope: Scope?
    public var returning: Returning?
    public init(answer: CacheAnswer? = nil, outcome: CacheOutcome? = nil, returning: Returning? = nil) {
      self.answer = answer
      self.outcome = outcome
      self.returning = returning
    }
  }

  /// The answer that moved a cache, kept so its folders can be looked up and put back, with a put back on its way.
  public struct Returning: Codable, Equatable, Sendable {
    public let offer: UUID
    public let target: String
    public let revision: Int
    public var choice: CacheReturnRequest.Choice?
    public fileprivate(set) var secondResult: CacheSecondResult?
  }

  public private(set) var offer: CacheOffer?
  /// When the time to answer the shown offer ends on this iPhone's clock: when its first card arrived plus the time it
  /// gave, moved earlier by a later card that gives less, never later.
  private var deadline: TimeInterval?
  /// Sent with every status until the Mac's final outcome names its offer.
  public private(set) var answer: CacheAnswer?
  // The receipt survives a relaunch or a change of project. Its visibility does not.
  private var recorded: CacheOutcome?
  private var visibleMove: UUID?
  // Incomplete moves have no D2 receipt to revalidate. Only the uninterrupted
  // answer and its current Mac result can show these names. Never persist this.
  private var recoveryAnswer: CacheAnswer?
  // Any result with folder rows that is not a confirmed move: partial, put back, or not known.
  private var hasRecovery: Bool {
    recorded.map { $0.state != .moved && $0.folders != nil } ?? false
  }

  public var outcome: CacheOutcome? {
    guard let saved = recorded else { return nil }
    if saved.state == .moved && saved.offer != visibleMove { return nil }
    guard hasRecovery, saved.offer != recoveryAnswer?.offer else { return saved }
    return CacheOutcome(offer: saved.offer, state: saved.state,
                        reason: CacheOutcome.summary(saved.state, saved.folders ?? []))
  }

  /// What the cat says about the result shown, from the Mac's saved rows even when their names are hidden.
  public var catLine: String? {
    guard let shown = outcome, let saved = recorded else { return nil }
    return CacheOutcome.catLine(shown.state, folders: saved.folders)
  }

  /// The moved cache whose folders are looked up, and the put back still on its way.
  public private(set) var returning: Returning?
  /// The Mac's latest look at those folders.
  public private(set) var returned: CacheReturnView?

  public init(restoring saved: Saved = Saved()) {
    scope = saved.scope
    answer = saved.answer
    recorded = saved.outcome?.with(team: nil)
    if !hasRecovery { returning = saved.returning }
  }

  public var saved: Saved {
    var snapshot = Saved(answer: answer, outcome: recorded?.with(team: nil), returning: returning)
    if answer != nil || returning?.choice != nil { snapshot.scope = scope }
    return snapshot
  }

  /// Sent with every status while a moved cache's folders are shown or a put back is on its way.
  public var returnRequest: CacheReturnRequest? {
    guard let current = returning else { return nil }
    if secondShared, let result = current.secondResult, result.state == .unknown {
      return CacheReturnRequest(current, second: .init(key: result.key, choice: .status))
    }
    return CacheReturnRequest(offer: current.offer, target: current.target, revision: current.revision, choice: current.choice)
  }

  /// The deadline and unsent choice exist only for the uninterrupted authenticated exchange.
  private var secondDeadline: TimeInterval?
  private var queuedSecond: CacheSecondReply?
  private var dismissedSecond: UUID?
  private var secondShared = false
  public var secondResult: CacheSecondResult? { returning?.secondResult }

  /// Dismissal, postponement and transport interruption are not decisions.
  public mutating func dismissSecond() {
    if let id = returned?.question?.key.decision { dismissedSecond = id }
    secondDeadline = nil
    queuedSecond = nil
  }

  private func availableSecond(now: TimeInterval) -> CacheSecondKey? {
    guard secondShared, let deadline = secondDeadline, now < deadline,
          let view = returned, let key = view.question?.key, key.matches(view),
          key.decision != dismissedSecond, key.decision != secondResult?.key.decision,
          answer == nil, returning?.offer == key.offer, outcome?.offer == key.offer, outcome?.state == .moved,
          canChooseRow(key.index) else { return nil }
    return key
  }

  public func secondQuestion(now: TimeInterval) -> CacheSecondKey? {
    queuedSecond == nil ? availableSecond(now: now) : nil
  }

  /// For display only. Use the same monotonic deadline as the choice, even if a later poll allows longer.
  public func secondTimeRemaining(for key: CacheSecondKey, now: TimeInterval) -> TimeInterval? {
    guard now.isFinite, now >= 0, secondQuestion(now: now) == key, let secondDeadline else { return nil }
    let remaining = secondDeadline - now
    return remaining.isFinite && remaining > 0 ? remaining : nil
  }

  @discardableResult
  public mutating func chooseSecond(_ key: CacheSecondKey, choice: CacheSecondReply.Choice,
                                    now: TimeInterval) -> Bool {
    guard choice != .status, secondQuestion(now: now) == key else { return false }
    queuedSecond = CacheSecondReply(key: key, choice: choice)
    return true
  }

  /// Use once when forming the next authenticated status, after receiving its poll.
  /// A lost frame can only lead to a lookup, even if no operation was recorded.
  public mutating func takeReturnRequest(now: TimeInterval) -> CacheReturnRequest? {
    guard let reply = queuedSecond else { return returnRequest }
    let valid = availableSecond(now: now) == reply.key
    dismissSecond()
    guard valid, let current = returning else { return returnRequest }
    returning?.secondResult = CacheSecondResult(key: reply.key, state: .unknown)
    return CacheReturnRequest(current, second: reply)
  }

  private mutating func receiveSecond(_ view: CacheReturnView, now: TimeInterval) {
    if secondShared, let result = view.secondResult, let pending = secondResult,
       pending.state == .unknown, pending.key == result.key, result.key.offer == view.offer,
       view.generation > result.key.generation, !view.inFlight, view.reason == nil,
       let folders = view.folders, folders.indices.contains(result.key.index),
       result.state != .completed || folders[result.key.index].state == .unknown {
      returning?.secondResult = result
    }
    guard secondShared, let question = view.question, view.secondResult == nil,
          question.key.matches(view), question.secondsLeft.isFinite, question.secondsLeft > 0,
          now.isFinite, (now + question.secondsLeft).isFinite else {
      dismissSecond()
      return
    }
    if returned?.question?.key != question.key || returned?.folders != view.folders { dismissSecond() }
    let end = now + question.secondsLeft
    secondDeadline = min(secondDeadline ?? end, end)
  }

  private func canChooseRow(_ index: Int) -> Bool {
    guard recorded?.state != .moved || visibleMove == recorded?.offer,
          let returning, returning.choice == nil, let view = returned, view.offer == returning.offer, !view.inFlight,
          let folders = view.folders, folders.indices.contains(index), folders[index].state == .moved else { return false }
    guard let result = secondResult else { return true }
    return result.state != .unknown && view.generation > result.key.generation
      && !(result.state == .completed && result.key.index == index)
  }

  /// Whether this folder can be put back now: the Mac's latest look shows it in the Trash and nothing is under way.
  public func canPutBack(_ index: Int) -> Bool {
    queuedSecond == nil && canChooseRow(index)
  }

  /// One folder as the Mac's look showed it when Put Back was tapped. Confirming puts back only this, on that look.
  public struct PutBackRow: Equatable, Sendable {
    public let offer: UUID
    public let look: UUID
    public let generation: Int
    public let index: Int
    public let folder: CacheOutcome.Folder
  }

  /// The folder a Put Back would be asked for now, as the Mac's latest look shows it.
  public func putBackRow(_ index: Int) -> PutBackRow? {
    guard canPutBack(index), let view = returned, let folders = view.folders else { return nil }
    return PutBackRow(offer: view.offer, look: view.look, generation: view.generation, index: index,
                      folder: folders[index])
  }

  /// Whether the Mac's latest look still shows that folder the same way and it can be put back now.
  public func stillShows(_ row: PutBackRow) -> Bool { putBackRow(row.index) == row }

  /// Puts back the folder confirmed, only while the look it was confirmed on is still the latest one.
  @discardableResult
  public mutating func putBack(_ row: PutBackRow) -> Bool { stillShows(row) && putBack(row.index) }

  /// Records the choice to put one folder back, on the Mac's latest look. False when it can't be chosen now.
  @discardableResult
  public mutating func putBack(_ index: Int) -> Bool {
    guard canPutBack(index), let view = returned else { return false }
    dismissSecond()
    returning?.choice = .init(look: view.look, generation: view.generation, indices: [index])
    return true
  }

  public mutating func receive(offer: CacheOffer?, outcome: CacheOutcome?, now: TimeInterval, shared: Bool? = nil,
                               returned view: CacheReturnView? = nil) {
    if let offer {
      let end = now + offer.secondsLeft
      deadline = offer.id == self.offer?.id ? min(deadline ?? end, end) : end
    } else {
      deadline = nil
    }
    self.offer = offer
    secondShared = shared == true
    if !secondShared { recoveryAnswer = nil }
    if let offer, let current = recoveryAnswer,
       offer.id != current.offer || offer.target != current.target || offer.revision != current.revision {
      recoveryAnswer = nil
    }
    let activeMove = answer?.offer ?? visibleMove
    visibleMove = nil
    if !secondShared || view == nil || view?.offer != returning?.offer { dismissSecond() }
    if recorded?.team != nil { recorded = recorded?.with(team: nil) }
    if shared == false {
      // Sharing stopped: nothing chosen before goes on to the Mac, now or when it comes back, and nothing is guessed.
      if let answer {
        if answer.approve {
          returning = Returning(offer: answer.offer, target: answer.target, revision: answer.revision, choice: nil)
        }
        recorded = CacheOutcome(offer: answer.offer, state: .unknown,
                                reason: CacheOutcome.stoppedAnswer)
        self.answer = nil
      }
      returning?.choice = nil
      returned = nil
      return
    }
    if let outcome {
      // Only the outcome of what this iPhone answered counts; a newer one for the same answer replaces it.
      if let answer, outcome.offer == answer.offer {
        recorded = outcome.with(team: nil)
        if outcome.isFinal {
          if outcome.state == .moved, answer.approve {
            returning = Returning(offer: answer.offer, target: answer.target, revision: answer.revision, choice: nil)
          }
          self.answer = nil
        }
      } else if answer == nil, recorded?.offer == outcome.offer, recorded?.state != .moved, !hasRecovery {
        recorded = outcome.with(team: nil)
      }
    }
    if hasRecovery {
      if outcome != recorded { recoveryAnswer = nil }
      // A look or queued choice for an earlier success cannot describe these rows.
      dismissSecond()
      returned = nil
      returning = nil
      return
    }
    // A late report after an unknown final answer can refine the summary, not reopen its rows.
    if answer == nil { recoveryAnswer = nil }
    // A saved move can be shown on its original response or on a matching, current lookup.
    // Never fall back to its old rows when the Mac cannot confirm this project.
    if let saved = recorded, saved.state == .moved {
      if let view, view.offer == saved.offer {
        guard let rows = view.folders, !rows.isEmpty, view.reason == nil,
              saved.folders == nil || rows.map(\.name) == saved.folders?.map(\.name) else {
          dismissSecond()
          returned = nil
          returning?.choice = nil
          return
        }
        visibleMove = saved.offer
      } else if activeMove == saved.offer, outcome?.offer == saved.offer, outcome?.state == .moved,
                outcome?.folders?.map(\.name) == saved.folders?.map(\.name) {
        visibleMove = saved.offer
      }
    }
    // An older look, or an unfinished one of the same number, never replaces a newer one.
    let stale = if let view, let old = returned {
      old.offer == view.offer && old.look == view.look && old.folders != nil && view.folders != nil
        && (view.generation < old.generation || (view.generation == old.generation && view.inFlight && !old.inFlight))
    } else { false }
    // The original move can explain itself until we have a look for this receipt.
    // After that, only a current, settled look at the moved row supports the note.
    let supportsNote = if let view {
      !stale && view.offer == recorded?.offer && !view.inFlight && view.folders?.first?.state == .moved
    } else {
      returned?.offer != recorded?.offer
    }
    if secondShared, supportsNote, let saved = recorded, saved.state == .moved, visibleMove == saved.offer,
       let outcome, outcome.state == .moved, saved.with(team: nil) == outcome.with(team: nil),
       saved.planned == 1, saved.moved == 1, saved.folders?.count == 1, saved.folders?.first?.state == .moved {
      recorded = saved.with(team: outcome.team)
    }
    guard let view, let current = returning, view.offer == current.offer else { return }
    if stale {
      // D2 may keep showing its settled look, but never send a queued irreversible answer on it.
      dismissSecond()
    } else {
      receiveSecond(view, now: now)
      returned = view
    }
    // The choice ends once a newer look shows it handled, or when its look is gone or shows nothing.
    if let choice = current.choice,
       view.look != choice.look || view.folders == nil || view.generation > choice.generation {
      returning?.choice = nil
    }
    // A result already read ends the lookup once nothing more is on its way.
    if recorded == nil, answer == nil, returning?.choice == nil, secondResult?.state != .unknown {
      returning = nil
      returned = nil
    }
  }

  /// Whether the user can still answer this offer: it is the one the Mac shows now, for the same cache and choice of
  /// folders, it was not answered, and its time has not run out. The time left changes with every card, so only what
  /// was decided on is compared.
  public func canAnswer(_ offer: CacheOffer, now: TimeInterval) -> Bool {
    guard queuedSecond == nil, secondResult?.state != .unknown,
          let current = self.offer, current.id == offer.id, current.target == offer.target,
          current.revision == offer.revision, let deadline, answer == nil, outcome?.offer != offer.id else { return false }
    return now < deadline
  }

  /// The user read the final outcome: it is not told again. One still under way stays.
  public mutating func forgetOutcome() {
    guard answer == nil, secondResult?.state != .unknown else { return }
    dismissSecond()
    recorded = nil
    if returning?.choice == nil {
      returning = nil
      returned = nil
    }
  }

  /// Records the user's choice on the offer as shown. Nil when it can no longer be answered.
  @discardableResult
  public mutating func choose(_ offer: CacheOffer, approve: Bool, now: TimeInterval) -> CacheAnswer? {
    guard canAnswer(offer, now: now) else { return nil }
    let answer = CacheAnswer(offer: offer.id, target: offer.target, revision: offer.revision, approve: approve)
    self.answer = answer
    recoveryAnswer = approve ? answer : nil
    recorded = nil
    return answer
  }
}
