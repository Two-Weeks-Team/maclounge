import Foundation

public enum LoungeValue: Codable, Equatable, Sendable {
  case text(String)
  case integer(Int)
  case number(Double)
  case flag(Bool)
  case list([Self])
  case object([String: Self])
  case null
  public init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() {
      self = .null
    } else if let b = try? value.decode(Bool.self) {
      self = .flag(b)
    } else if let n = try? value.decode(Int.self) {
      self = .integer(n)
    } else if let d = try? value.decode(Double.self) {
      self = .number(d)
    } else if let text = try? value.decode(String.self) {
      self = .text(text)
    } else if let list = try? value.decode([Self].self) {
      self = .list(list)
    } else {
      self = .object(try value.decode([String: Self].self))
    }
  }
  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .text(let x): try c.encode(x)
    case .integer(let x): try c.encode(x)
    case .number(let x): try c.encode(x)
    case .flag(let x): try c.encode(x)
    case .list(let x): try c.encode(x)
    case .object(let x): try c.encode(x)
    case .null: try c.encodeNil()
    }
  }
}

public struct DwellCollector {
  private var totals = [String: Int]()
  public private(set) var droppedApps = 0
  public private(set) var droppedFields = 0
  public init() {}
  public struct Page {
    public let url, title, app: String
    public let seconds: Int
  }
  public mutating func observe(
    app: String, allowed: Bool, secure: Bool, title: String, url: String?, seconds: Int
  ) -> Page? {
    guard allowed else {
      droppedApps += 1
      return nil
    }
    guard !secure else {
      droppedFields += 1
      return nil
    }
    guard let url, url.hasPrefix("https://") || url.hasPrefix("file://"), seconds > 0 else {
      return nil
    }
    let previous = totals[url, default: 0]
    totals[url] = previous + seconds
    guard previous < 120, previous + seconds >= 120 else { return nil }
    return Page(url: url, title: title, app: app, seconds: previous + seconds)
  }
}

public struct LoungeCard: Codable, Equatable, Sendable, Identifiable {
  public let id, kind, title, digest: String
  public let fields: [String: String]
  /// The host generation the card came from. A decision on it carries this one, so a card shown before the ledger
  /// was moved or restored can never act on the new one, even when the new ledger asks the same thing again.
  public var generation: String?
  /// The people a drafted reply may go to, as the event lists them, when the host asks who it is for. The user picks
  /// one by its place in this list; an empty or missing list offers no pick.
  public var candidates: [String]?
  /// For a receipt still inside its undo window: the approved request, and the wording it carries, so the user can
  /// change the wording. A change cancels the run and asks for approval of the new wording.
  public var request: String?
  public var wording: [String: String]?
  public init(
    id: String, kind: String, title: String, digest: String = "", fields: [String: String] = [:],
    candidates: [String]? = nil
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.digest = digest
    self.fields = fields
    self.candidates = candidates.flatMap { $0.count > 1 ? $0 : nil }
  }
}
extension LoungeCard {
  /// The most a card may take on the phone link, encoded.
  public static let phoneLimit = 1700

  /// Fields for a card that gathers several kept questions (the host's `items`): each keeps its own title, question,
  /// evidence and first draft under its number, so the Mac shows every one, not only the summary line.
  public static func itemFields(_ items: [[String: Any]]) -> [String: String] {
    var fields: [String: String] = [:]
    // Zero-padded to the widest number, so the Mac lists them in order however many there are.
    let width = max(2, String(items.count).count)
    for (n, item) in items.enumerated() {
      let digits = String(n + 1)
      let number = String(repeating: "0", count: width - digits.count) + digits
      fields[number + " Title"] = item["title"] as? String
      fields[number + " Question"] = item["question"] as? String
      fields[number + " Evidence"] = (item["evidence"] as? [[String: Any]])?.compactMap { $0["label"] as? String }
        .joined(separator: ", ")
      fields[number + " Draft"] = (item["drafts"] as? [String])?.first
    }
    return fields.filter { !$0.value.isEmpty }
  }

  /// What the phone gets: the card itself when it fits the link. A card with nothing to decide that is too long (a
  /// gathered card of many questions) goes as its title and a short line pointing to the Mac, keeping its id, kind,
  /// digest and generation, so it is never dropped. A card with a decision on it is never shortened: one that does not
  /// fit stays on the Mac, where its whole content is shown before anyone decides.
  public func forPhone(limit: Int = LoungeCard.phoneLimit) -> LoungeCard? {
    func fits(_ card: LoungeCard) -> Bool { ((try? JSONEncoder().encode(card))?.count ?? .max) <= limit }
    var card = self
    if card.wording != nil, !fits(card) {
      // Wording too long for the phone link: the phone still gets the receipt and its undo; the change is made on
      // the Mac.
      card.wording = nil
    }
    if fits(card) { return card }
    guard card.phoneChoices.isEmpty else { return nil }
    // The title already says how many; the line only says where to read each one.
    let gathered = fields.keys.contains { $0.hasSuffix(" Question") || $0.hasSuffix(" Title") }
    let line = gathered ? "Review each question, source and draft on your Mac." : "View the full details on your Mac."
    var short = LoungeCard(id: id, kind: kind, title: String(title.prefix(60)), digest: digest, fields: ["one_line": line])
    short.generation = generation
    return fits(short) ? short : nil
  }
}

extension LoungeCard {
  /// What a receipt update leaves on screen. Only a receipt inside its undo window can be cancelled;
  /// a stopped or unverified run stays visible so it never disappears without a reason.
  public static func receipt(id: String, state: String?, reason: String? = nil, undoUntil: String? = nil)
    -> LoungeCard?
  {
    switch state {
    case "pending_undo":
      return LoungeCard(id: id, kind: "receipt", title: "Approved", fields: ["undo_until": undoUntil ?? ""])
    case "blocked":
      let title =
        switch reason {
        case "duplicate": "Already completed. No duplicate action was taken."
        case "phone_unconfirmed": "Waiting for iPhone confirmation. Approve the new request to continue."
        default: "The content changed. Execution stopped."
        }
      return LoungeCard(id: id, kind: "notice", title: title)
    case "unknown":
      return LoungeCard(id: id, kind: "notice", title: "Check the result")
    default:
      return nil
    }
  }
  /// Choices a registered iPhone may send. Flow proposals need the comparison view on the Mac.
  /// What replaces a card when the ledger refused the decision made on it. It offers no choice, so neither device
  /// keeps waiting on an answer that will never come, and the reason shows on both.
  public static func refused(id: String) -> LoungeCard {
    LoungeCard(
      id: id, kind: "notice", title: "Decision not applied",
      fields: ["Reason": "This request expired or was already handled. Check the latest card."])
  }
  public var phoneChoices: [String] {
    switch kind {
    case "approval_request": return ["approve", "reject"]
    case "receipt" where request != nil && wording != nil: return ["cancel", "amend"]
    case "receipt": return ["cancel"]
    case "card" where (candidates?.count ?? 0) > 1: return ["choose"]
    default: return []
    }
  }
}

/// Picks what the desktop cat shows when Mac Agent and the lounge both have something to say.
/// Mac Agent work in progress always wins, and a lounge decision waiting for the user beats a finished agent
/// request. Otherwise a Mac Agent result and a lounge state take turns: the one that changed last shows, so a
/// result the user just asked for is not hidden behind an older lounge state, and the reverse.
public struct CatPhaseMixer: Sendable {
  public typealias Phase = AgentUpdate.Phase
  private var agent: Phase = .ready
  private var lounge: Phase?
  private var agentIsNewer = false

  public init() {}

  public mutating func phase(agent: Phase, lounge: Phase?) -> Phase {
    if agent != self.agent { agentIsNewer = true }
    if lounge != self.lounge { agentIsNewer = false }
    // Both changed in one look: the agent's own change is the one the user caused here.
    if agent != self.agent && lounge != self.lounge { agentIsNewer = agent != .ready }
    self.agent = agent
    self.lounge = lounge
    guard agent.available else { return agent }
    guard let lounge else { return agent }
    if agent == .ready || lounge == .review { return lounge }
    return agentIsNewer ? agent : lounge
  }
}

/// The host asks the phone that approved a run to confirm it once the cancel wait is over. The phone answers on its
/// own while it still holds that approval from this session; the answer is not a new approval.
public struct LoungeConfirm: Codable, Equatable, Sendable {
  public let requestID: String
  public let receiptID: String
  public let nonce: String
  public init(requestID: String, receiptID: String, nonce: String) {
    self.requestID = requestID
    self.receiptID = receiptID
    self.nonce = nonce
  }
}

/// Wording the user is changing on receipt cards, kept per card and ledger generation: a later receipt, or the same id
/// from a ledger that replaced the first, never shows earlier edits; the same card coming again keeps what was typed.
public struct LoungeEdits: Equatable, Sendable {
  private var byCard = [String: [String: String]]()
  public init() {}
  public static func key(_ card: LoungeCard) -> String { (card.generation ?? "") + "|" + card.id }
  public func value(_ key: String, in card: LoungeCard) -> String {
    byCard[Self.key(card)]?[key] ?? card.wording?[key] ?? ""
  }
  public mutating func set(_ value: String, _ key: String, in card: LoungeCard) {
    byCard[Self.key(card), default: [:]][key] = value
  }
  /// Only what differs from the approved wording: empty once the user puts the text back as it was, so no change is
  /// offered and nothing is sent.
  public func changes(in card: LoungeCard) -> [String: String] {
    guard let wording = card.wording else { return [:] }
    return (byCard[Self.key(card)] ?? [:]).filter { wording[$0.key] != nil && wording[$0.key] != $0.value }
  }
  /// Forget the edits of cards no longer shown.
  public mutating func keep(only cards: [LoungeCard]) {
    let shown = Set(cards.map(Self.key))
    byCard = byCard.filter { shown.contains($0.key) }
  }
}

/// What a card's fields are called on screen. The keys stay as the host sent them; only the label is shown.
public enum LoungeLabels {
  static let order = [
    "question", "one_line", "to", "subject", "title", "start", "end", "body", "description", "Draft", "Evidence",
    "rationale", "expires_at", "undo_until",
  ]
  public static func name(_ key: String) -> String {
    switch key {
    case "초안": "Draft"
    case "근거": "Evidence"
    case "이유": "Reason"
    case "to": "To"
    case "subject", "title": "Subject"
    case "body": "Body"
    case "description": "Description"
    case "start": "Start"
    case "end": "End"
    case "question": "Question"
    case "rationale": "Reason"
    case "one_line": "Summary"
    case "expires_at": "Approve by"
    case "undo_until": "Undo until"
    case "canvas_path": "Compare"
    default: StorageCleanup.label(key) ?? key
    }
  }
  /// Keys in the order a person reads a mail or an event: who, what, then the text and why.
  public static func sorted(_ keys: some Sequence<String>) -> [String] {
    keys.sorted { a, b in
      let (i, j) = (order.firstIndex(of: a) ?? order.count, order.firstIndex(of: b) ?? order.count)
      return i == j ? a < b : i < j
    }
  }
}

public struct LoungeReply: Codable, Equatable, Sendable {
  public let id, digest, choice: String
  /// The generation of the card the phone showed. An earlier phone app sends none.
  public let generation: String?
  /// For "choose": the place, in the card's candidates, of the person picked.
  public let pick: Int?
  /// For "amend": the changed wording.
  public let edited: [String: String]?
  public init(card: LoungeCard, choice: String, pick: Int? = nil, edited: [String: String]? = nil) {
    id = card.id
    digest = card.digest
    generation = card.generation
    self.choice = choice
    self.pick = pick
    self.edited = edited
  }

  /// Whether this reply answers the card the Mac shows now, not an earlier card with the same request.
  public func answers(_ card: LoungeCard) -> Bool {
    id == card.id && digest == card.digest && generation == card.generation
  }

  /// A reply to this card from a phone app too old to say which ledger its card came from. It cannot be told
  /// apart from a late answer to an earlier card, so it is not taken, and the Mac says why.
  public func fromEarlierApp(_ card: LoungeCard) -> Bool {
    id == card.id && digest == card.digest && generation == nil && card.generation != nil
  }
}

public enum LoungePrivacy {
  /// Redact before the first persistent copy, including offline spooling.
  public static func scrub(_ input: String) -> String {
    let masks = [
      ("email_address", #"(?i)[\w.%+-]+@[\w.-]+\.[a-z]{2,}"#),
      ("token", #"(?i)(?:sk-|ghp_|xox)[\w./+=-]+"#),
      ("resident", #"\b\d{6}-\d{7}\b"#),
      ("card", #"\b(?:\d[ -]?){15}\d\b"#),
      ("secret", #"[A-Za-z0-9+/=_-]{32,}"#),
      ("phone", #"\+?\d[\d ().-]{7,}\d"#),
    ]
    return masks.reduce(input) { text, rule in
      text.replacingOccurrences(
        of: rule.1, with: "[removed:\(rule.0)]", options: .regularExpression)
    }
  }
}

/// Gate both dwell events and focus totals before reading any page metadata.
public struct LoungeAXCollector {
  public private(set) var dwell = DwellCollector()
  private var elapsed = 0
  private var totals = [String: Int]()
  public init() {}

  public mutating func sample(
    app: String, allowed: Bool, seconds: Int,
    isSecure: () -> Bool, readPage: () -> (String, String?)
  ) -> DwellCollector.Page? {
    guard seconds > 0 else { return nil }
    elapsed += seconds
    let secure = allowed && isSecure()
    guard allowed && !secure else {
      return dwell.observe(
        app: app, allowed: allowed, secure: secure, title: "", url: nil, seconds: seconds)
    }
    totals[app, default: 0] += seconds
    let (title, url) = readPage()
    return dwell.observe(
      app: app, allowed: true, secure: false, title: title, url: url, seconds: seconds)
  }

  public mutating func takeSummary() -> [String: Int]? {
    guard elapsed >= 600 else { return nil }
    defer {
      elapsed = 0
      totals.removeAll()
    }
    return totals.isEmpty ? nil : totals
  }
}

/// Frames the Mac app keeps for the lounge host until it confirms them.
public enum LoungeSpool {
  /// Whether an earlier run left frames to send. It only reads: no folder or file is made.
  public static func hasPending(at file: URL) -> Bool {
    // FileManager reads the size now. URL resource values can be cached from an earlier look.
    let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
    return size > 0
  }
}

/// Which card each decision frame was sent for, and which cards the ledger refused. Kept on disk, so a refusal that
/// arrives after a restart, even for a frame the host already confirmed and the spool let go, still reaches the card
/// it was about and no other, and a refused card the host shows again keeps its notice on every later run.
public struct LoungeDecisions {
  public static let limit = 200
  private struct Saved: Codable {
    var pairs: [[String]]
    var refused: [String]
  }
  private var saved: Saved
  private let file: URL?

  public init(file: URL?) {
    self.file = file
    let data = file.flatMap { try? Data(contentsOf: $0) }
    if let data, let both = try? JSONDecoder().decode(Saved.self, from: data) {
      saved = both
    } else if let data, let pairs = try? JSONDecoder().decode([[String]].self, from: data) {
      saved = Saved(pairs: pairs, refused: [])
    } else {
      saved = Saved(pairs: [], refused: [])
    }
    saved.pairs = saved.pairs.filter { $0.count == 2 }
  }

  /// The decision a spooled frame carries: its frame ID and the card it decides.
  public static func decision(in frame: Data) -> (frame: String, card: String)? {
    guard let json = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
      let id = json["id"] as? String, let body = json["body"] as? [String: Any]
    else { return nil }
    let card: Any?
    switch json["type"] as? String {
    case "approval_decision": card = body["request_id"]
    case "cancel": card = body["receipt_id"]
    case "proposal_decision": card = body["proposal_id"]
    case "choose_recipient": card = body["verdict_id"]
    default: card = nil
    }
    guard let card = card as? String else { return nil }
    return (id, card)
  }

  public func card(for frame: String) -> String? { saved.pairs.first { $0[0] == frame }?[1] }

  /// Whether the ledger refused a decision on this card. Such a card offers no choice again.
  public func isRefused(_ card: String) -> Bool { saved.refused.contains(card) }

  public mutating func record(frame: String, card: String) {
    guard self.card(for: frame) == nil else { return }
    saved.pairs.append([frame, card])
    if saved.pairs.count > Self.limit { saved.pairs.removeFirst(saved.pairs.count - Self.limit) }
    save()
  }

  /// The card a refused frame was for. The card stays refused; the frame is not looked up again.
  public mutating func take(_ frame: String) -> String? {
    guard let i = saved.pairs.firstIndex(where: { $0[0] == frame }) else { return nil }
    let card = saved.pairs.remove(at: i)[1]
    if !saved.refused.contains(card) { saved.refused.append(card) }
    if saved.refused.count > Self.limit { saved.refused.removeFirst(saved.refused.count - Self.limit) }
    save()
    return card
  }

  /// A frame refused because it was decided against an earlier ledger. The card it named is not marked refused: the
  /// new ledger may ask the same thing again, and that card must keep its choices.
  public mutating func drop(_ frame: String) {
    let before = saved.pairs.count
    saved.pairs.removeAll { $0[0] == frame }
    if saved.pairs.count != before { save() }
  }

  /// The ledger settled this card, so no later refusal can be about a decision on it.
  public mutating func forget(card: String) {
    let before = (saved.pairs.count, saved.refused.count)
    saved.pairs.removeAll { $0[1] == card }
    saved.refused.removeAll { $0 == card }
    if (saved.pairs.count, saved.refused.count) != before { save() }
  }

  private func save() {
    guard let file, let data = try? JSONEncoder().encode(saved) else { return }
    try? data.write(to: file, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }
}

/// Read-only projection for the single AC04 document pilot. The trusted parent
/// supplies the appointments and delivers each child reply to its own request.
public struct TeamReceipt: Sendable {
  private struct Start: Decodable, Equatable, Sendable {
    let execution_id: String
    let started_at: Int64
  }

  private struct Effect: Decodable {
    let execution_id, observer: String
    let observed_at: Int64
  }

  private struct Reply: Decodable {
    let status: String
    let replay: Bool?
    let start: Start?
    let effect: Effect?
    let reason: String?
  }

  private let review: TeamCase
  private let original: Data
  private let generation, digest, executor, observer: String
  private var start: Start?
  private var state = "preparing"
  private var reason: String?
  private var lookup: Data?
  private var canSettleDecision = false

  /// Once a start proof could have left the host, a missing start receipt
  /// cannot tell us whether the writer ran.
  public enum Submission: Sendable { case update, revocation, confirmation }

  public init(prepare: Data, generation: String, executor: String, observer: String) throws {
    let review = try TeamCase.decode(prepare)
    guard review.action == "prepare", review.roleID == "owner",
      review.sourceDigest == RoomSync.sha256("2026-12-27"),
      review.targetDigest == RoomSync.sha256("Deadline 2026-12-22"),
      review.draftDigest == RoomSync.sha256("Deadline 2026-12-27"),
      !generation.isEmpty, !executor.isEmpty, !observer.isEmpty,
      Set([executor, observer, review.actorID]).count == 3
    else { throw TeamCase.WireError.invalid }
    let fields = try JSONSerialization.jsonObject(with: prepare)
    let sorted = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    self.review = review
    self.original = sorted
    self.digest = RoomSync.sha256(String(decoding: sorted, as: UTF8.self))
    self.generation = generation
    self.executor = executor
    self.observer = observer
  }

  /// Never retransmit a decision on reconnect. Keep the original operation
  /// and scope, and use a fresh request ID for this lookup.
  public mutating func statusRequest(expiresAt: String? = nil) throws -> Data {
    lookup = nil
    guard var fields = try JSONSerialization.jsonObject(with: original) as? [String: Any] else {
      throw TeamCase.WireError.invalid
    }
    fields["action"] = "status"
    fields["request_id"] = UUID().uuidString.lowercased()
    fields["expires_at"] = expiresAt ?? review.expiresAt
    let data = try JSONSerialization.data(withJSONObject: fields)
    _ = try TeamCase.decode(data)
    lookup = data
    return data
  }

  /// The parent binds this child pipe to the exact outstanding status request.
  /// Only the live decision session can attest an open revocation window.
  public mutating func receiveStatus(
    _ data: Data?, for request: Data, generation: String, canRevoke: Bool = false
  ) {
    guard lookup == request, self.generation == generation else { return }
    lookup = nil
    let stopped = state == "held" && canSettleDecision
    guard let data, let reply = try? JSONDecoder().decode(Reply.self, from: data),
      reply.replay != nil else { return receive(nil) }
    if reply.start != nil { return receive(data) }
    if state == "pending_undo", start == nil, canRevoke,
      reply.status == "pending_undo", reply.effect == nil { return }
    guard start == nil, canSettleDecision, stopped || state == "unknown"
    else { return receive(nil) }
    guard reply.effect == nil else { return }
    switch reply.status {
    // AC04 also answers denied/replay=false when the lookup itself failed.
    // Only a replay of the identical admitted status request disambiguates it.
    case "denied" where reply.replay == true, "cancelled":
      state = reply.status
    case "pending_undo" where canRevoke && !stopped:
      state = reply.status
    default: return
    }
    canSettleDecision = false
    reason = nil
  }

  /// A missing reply could conceal a committed start. Keep the execution ID
  /// across interruptions and never infer success from the save alone.
  public mutating func receive(_ data: Data?, after submission: Submission = .update) {
    guard !["verified", "denied", "cancelled"].contains(state) else { return }
    let prior = state
    let reply = data.flatMap { try? JSONDecoder().decode(Reply.self, from: $0) }
    if prior == "held", canSettleDecision, submission != .confirmation, reply?.start == nil {
      return  // Only a bound status lookup can settle a stopped review.
    }
    lookup = nil
    if submission == .confirmation {
      canSettleDecision = false
    } else if prior != "unknown" {
      canSettleDecision = prior == "awaiting_decision"
        || (prior == "pending_undo" && submission == .revocation)
    }
    state = "unknown"
    reason = "No other agent has read the file back to check it yet."
    guard let reply else { return }
    if let receipt = reply.start {
      guard receipt.execution_id == "team:" + review.operationID,
        receipt.started_at >= 0, start == nil || receipt == start, reply.replay != nil
      else { return }
      start = receipt
      if reply.status == "verified", let effect = reply.effect,
        effect.execution_id == receipt.execution_id, effect.observer == observer,
        effect.observed_at >= receipt.started_at
      {
        state = "verified"
        reason = nil
      } else if prior != "unknown", reply.status == "verifying", reply.effect == nil {
        state = "verifying"
      }
      return
    }
    guard start == nil, reply.effect == nil, prior != "unknown", submission != .confirmation else { return }
    switch reply.status {
    case "awaiting_decision" where prior == "preparing" && reply.replay == false:
      state = reply.status
      reason = nil
    case "pending_undo" where prior == "awaiting_decision" && reply.replay == false:
      state = reply.status
      reason = nil
    case "denied", "cancelled":
      state = reply.status
      reason = nil
    case "held":
      state = "held"
      // A local stop invalidates the pending challenge before it can be
      // submitted. A generic transport failure does not prove this.
      if prior == "pending_undo", ["disconnect", "late", "review_changed"].contains(reply.reason) {
        canSettleDecision = true
      }
      switch reply.reason {
      case "late": reason = "The confirmation window expired."
      case "disconnect", "connection": reason = "The paired connection was lost."
      case "version": reason = "The connected version does not match."
      default: reason = "Review the latest request and access before continuing."
      }
    default: break
    }
  }

  public var card: LoungeCard {
    let titles = [
      "preparing": "Checking access", "awaiting_decision": "Review the deadline",
      "pending_undo": "Approved · waiting for confirmation", "held": "On hold",
      "verifying": "Checking the saved document", "unknown": "Result unconfirmed",
      "verified": "Saved and verified", "cancelled": "Cancelled", "denied": "Declined",
    ]
    var fields = [
      "Target": review.targetID, "Version": String(review.revision),
      "Change": "2026-12-22 → 2026-12-27", "State": state == "preparing" ? "held" : state,
      "Executor": executor,
    ]
    fields["Reason"] = reason
    // Read-only, for the phone's "Decide by": AgentCottage refuses a decision sent at or after this time.
    if state == "awaiting_decision" { fields["expires_at"] = review.expiresAt }
    fields["Execution"] = start?.execution_id
    if state == "verified" {
      fields["Saved by"] = fields.removeValue(forKey: "Executor")
      fields["Read by"] = observer
    }
    var card = LoungeCard(id: "team:" + review.requestID, kind: "team.v1",
                          title: titles[state] ?? "On hold", digest: digest, fields: fields)
    card.generation = generation
    return card
  }
}
