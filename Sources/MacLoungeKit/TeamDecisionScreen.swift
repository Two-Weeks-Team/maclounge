import Foundation

/// What the iPhone's living room shows for one team.v1 card: the line in the notice spot, and the decision screen
/// behind its Review button. Only values the card carries are shown; a missing value leaves its line out.
public struct TeamDecisionScreen: Equatable, Sendable {
  public enum Phase: String, Equatable, Sendable {
    case deciding, cannotDecide, expired, undoWindow, confirmed, onHold, checking, unconfirmed, saved, declined,
      cancelled, changed, disconnected, gone
    /// Not a card: the one question whether the Mac sends cards and requests to this iPhone at all.
    case sharing
  }

  /// The choices the card allows. The raw values are the ones `PhoneLink.chooseTeam` sends.
  public enum Action: String, Equatable, Sendable { case reject, approve, revoke }

  public struct Change: Equatable, Sendable {
    public let from, to: String
    public init(from: String, to: String) {
      self.from = from
      self.to = to
    }
  }

  public struct Drawer: Equatable, Sendable {
    public let label, value: String
    public init(label: String, value: String) {
      self.label = label
      self.value = value
    }
  }

  public let phase: Phase
  /// The card's own title, such as "Review the deadline".
  public let headline: String
  public let target: String?
  public let change: Change?
  public let version: String?
  /// Only when it adds something the TV does not say: the deadline, or that the change has not started.
  public let drawer: Drawer?
  /// Sentences for the board: what happened and what the user can do, each from a card value or the state's meaning.
  public let message: [String]
  public let actions: [Action]
  public let footnote: String?
  /// For the room's notice spot. Nil when nothing should be announced there.
  public let notice: String?
  /// What the cat says in the room about this card, beside the fishing wand: only while the user can still act on
  /// it. A finished, held, passed or changed request leaves the room quiet; its result shows on the open board.
  public var catLine: String? {
    switch phase {
    case .deciding: "A request needs your decision."
    case .cannotDecide: "A request came that can’t be decided on this iPhone."
    case .undoWindow: "You approved it. You can still undo it."
    case .sharing: "Your Mac asks whether to send its requests here."
    default: nil
    }
  }
  /// When a waiting decision can no longer be made, so the room changes then even if no new card arrives.
  public let deadline: Date?

  /// Whether two cards are the same request: the same card in the same connection, for the same file, change and
  /// version. Its state may differ; anything else is a request the user has not reviewed.
  public static func sameRequest(_ a: LoungeCard, _ b: LoungeCard) -> Bool {
    a.kind == "team.v1" && b.kind == "team.v1" && a.id == b.id && a.generation == b.generation
      && ["Target", "Change", "Version"].allSatisfy { a.fields[$0] == b.fields[$0] }
  }

  /// Why this iPhone can't send a choice on the card, or nil when it can. With `allows`, the only place the
  /// conditions are written: `PhoneLink.chooseTeam` sends nothing they refuse, and the board offers nothing they refuse.
  public static func refusal(for card: LoungeCard) -> String? {
    guard card.kind == "team.v1", card.id.hasPrefix("team:"), !card.digest.isEmpty, card.generation?.isEmpty == false
    else { return "This request is incomplete, so it can’t be decided on this iPhone." }
    guard card.fields["Target"] == "schedule.md" else {
      return "This iPhone can decide only on changes to schedule.md."
    }
    guard let revision = Int(card.fields["Version"] ?? ""), revision > 0, card.fields["Change"]?.isEmpty == false else {
      return "This request doesn’t say what would change, so it can’t be decided on this iPhone."
    }
    return nil
  }

  /// Whether the card's time to decide is over: the same test the board shows "The time to decide has passed" by.
  /// AgentCottage refuses a choice after it, so none is offered or sent.
  public static func passed(_ card: LoungeCard, now: Date = Date()) -> Bool {
    guard let text = card.fields["expires_at"]?.trimmingCharacters(in: .whitespacesAndNewlines),
          let deadline = instant(text) else { return false }
    return deadline <= now
  }

  /// Whether this iPhone may send the choice on the card. `confirmed`: this iPhone already sent the confirmation of
  /// its approval. AgentCottage asks for it only after the undo time, and refuses an undo received after that time
  /// (`Ledger::cancel`, "too late"), so Undo is no longer offered or sent.
  public static func allows(_ action: Action, on card: LoungeCard, confirmed: Bool = false, now: Date = Date()) -> Bool {
    guard refusal(for: card) == nil else { return false }
    switch (card.fields["State"], action) {
    case ("awaiting_decision", .approve), ("awaiting_decision", .reject): return !passed(card, now: now)
    case ("pending_undo", .revoke): return !confirmed
    default: return false
    }
  }

  /// The one question whether this iPhone receives the Mac's requests and updates. Receive is `approve`,
  /// Don't Receive is `reject`; the answer only changes what the Mac sends, never what runs.
  public static func sharingQuestion(live: Bool = true) -> TeamDecisionScreen {
    guard live else {
      return TeamDecisionScreen(
        phase: .sharing, headline: "Receive requests from your Mac?", drawer: nil,
        message: ["Reconnect to your Mac to choose whether to receive requests and updates."],
        actions: [], notice: nil)
    }
    return TeamDecisionScreen(
      phase: .sharing, headline: "Receive requests from your Mac?",
      drawer: Drawer(label: "Comes here", value: "Requests, updates"),
      message: ["Your Mac can send its agents’ requests and updates to this iPhone.",
                "Nothing runs until you approve a request.",
                "You can change this later in Settings on this iPhone or in Lounge on your Mac."],
      actions: [.reject, .approve], notice: "Receive requests from your Mac?")
  }

  private init(phase: Phase, headline: String, drawer: Drawer?, message: [String], actions: [Action], notice: String?) {
    self.phase = phase
    self.headline = headline
    target = nil
    change = nil
    version = nil
    self.drawer = drawer
    self.message = message
    self.actions = actions
    footnote = nil
    self.notice = notice
    deadline = nil
  }

  /// - Parameters:
  ///   - card: the card the Mac sends now, or nil.
  ///   - opened: the latest card of the request the user opened with Review, kept while the connection is lost.
  ///   - approved: whether this screen sent the user's approval of that request.
  ///   - confirmed: whether this iPhone sent the confirmation of that approval to the Mac, for the card shown.
  ///   - live: whether the iPhone is connected to the Mac now.
  ///   - sending: whether a choice on this card is on its way to the Mac.
  public init(
    card: LoungeCard?, opened: LoungeCard? = nil, approved: Bool = false, confirmed: Bool = false, live: Bool,
    sending: Bool,
    timeZone: TimeZone = .current, locale: Locale = .current, now: Date = Date()
  ) {
    let card = card?.kind == "team.v1" ? card : nil
    let shown = card ?? (live ? nil : opened)
    let fields = shown?.fields ?? [:]
    func value(_ key: String) -> String? {
      guard let text = fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
      return text
    }
    let target = value("Target")
    self.target = target
    change = value("Change").flatMap { Self.change($0, locale: locale, now: now) }
    version = value("Version").map { "Version " + $0 }
    let file = target ?? "the file"
    guard live else {
      phase = .disconnected
      headline = "Not connected to your Mac"
      drawer = nil
      let state = value("State")
      if confirmed, state == "pending_undo" {
        message = ["Your iPhone confirmed your approval, so your Mac may have started the change.",
                   "This iPhone can’t tell whether it did."]
      } else if state == "pending_undo" || (approved && state == "awaiting_decision") {
        // AgentCottage starts the change only when this iPhone confirms the approval after the undo time
        // (PhoneLink.confirmation answers only on a live connection); the phone cannot know if it did.
        message = ["Undo can’t be sent until your iPhone reconnects.",
                   "Your Mac starts the change only after this iPhone confirms it at the end of the undo time. "
                     + "This iPhone can’t tell whether that happened."]
      } else {
        message = ["Choices can’t be sent until your iPhone reconnects."]
      }
      actions = []
      footnote = nil
      notice = nil
      deadline = nil
      return
    }
    guard let card else {
      phase = .gone
      headline = "No request is waiting"
      drawer = nil
      message = ["Your Mac no longer shows this request."]
      actions = []
      footnote = nil
      notice = nil
      deadline = nil
      return
    }
    if let opened, !Self.sameRequest(card, opened) {
      phase = .changed
      headline = "This request changed"
      drawer = nil
      message = ["Your Mac now shows a different request. Go back to the room and review it there."]
      actions = []
      footnote = nil
      notice = nil
      deadline = nil
      return
    }
    notice = card.title
    let reason = value("Reason")
    let unchanged = "Nothing in \(file) was changed."
    var lines: [String] = []
    var choices: [Action] = []
    var note: String?
    var shelf: Drawer?
    var stage: Phase
    var decideBy: Date?
    switch value("State") {
    case "awaiting_decision":
      let deadline = value("expires_at").flatMap(Self.instant)
      let shownTime = value("expires_at").flatMap { Self.time($0, timeZone: timeZone, locale: locale, now: now) }
      if let deadline, deadline <= now {
        // AgentCottage refuses a decision sent at or after this time.
        stage = .expired
        shelf = shownTime.map { Drawer(label: "Ended", value: $0) }
        lines = ["This request can no longer be approved.", unchanged]
      } else if let refusal = Self.refusal(for: card) {
        // A request this iPhone can't answer is said as it is, without choices that would send nothing.
        stage = .cannotDecide
        decideBy = deadline
        shelf = shownTime.map { Drawer(label: "Decide by", value: $0) }
        lines = [refusal, unchanged]
      } else {
        stage = .deciding
        decideBy = deadline
        shelf = shownTime.map { Drawer(label: "Decide by", value: $0) }
        lines = ["Only \(file) changes. Nothing changes until you approve."]
        choices = [.reject, .approve]
        note = "After you approve, you can undo for 10 seconds."
      }
    case "pending_undo" where confirmed:
      // The undo time is over and the approval went out: the Mac may already be making the change.
      stage = .confirmed
      shelf = Drawer(label: "Status", value: "Confirmed")
      lines = ["Your iPhone confirmed your approval, so your Mac may have started the change.",
               "It is not known yet whether \(file) changed."]
    case "pending_undo":
      stage = .undoWindow
      shelf = Drawer(label: "Status", value: "Not started")
      lines = ["Nothing has changed on your Mac yet. Undo stops it."]
      choices = [.revoke]
    case "verifying":
      stage = .checking
      lines = ["Your Mac started the change."]
      if let executor = value("Executor") { lines.append("\(executor) is making it.") }
      lines.append("No other agent has read \(file) back to check it yet.")
    case "unknown":
      stage = .unconfirmed
      lines = ["It is not known yet whether \(file) changed."]
      if let reason { lines.append(reason) }
    case "verified":
      stage = .saved
      if let saver = value("Saved by") { lines.append("\(saver) saved the change.") }
      if let reader = value("Read by") { lines.append("\(reader), a different agent, read \(file) again and found it.") }
    case "denied":
      stage = .declined
      lines = [unchanged]
    case "cancelled":
      stage = .cancelled
      lines = [unchanged]
    default:
      // On hold comes only before anything started (LoungeBridge keeps a started change out of "held").
      stage = .onHold
      lines = [reason ?? "Your Mac stopped this request for now.", unchanged]
    }
    headline = stage == .expired ? "The time to decide has passed" : card.title
    choices = choices.filter { Self.allows($0, on: card, confirmed: confirmed, now: now) }
    if sending, !choices.isEmpty {
      choices = []
      note = nil
      lines.append("Sending your choice to your Mac…")
    }
    phase = stage
    deadline = decideBy
    drawer = shelf
    message = lines
    actions = choices
    footnote = note
  }

  static func instant(_ text: String) -> Date? {
    let parse = ISO8601DateFormatter()
    parse.formatOptions = [.withInternetDateTime]
    return text.hasSuffix("Z") ? parse.date(from: text) : nil
  }

  /// "2026-12-22 → 2026-12-27" as two calendar dates. They are dates, not instants, so no time zone moves them.
  static func change(_ text: String, locale: Locale, now: Date) -> Change? {
    let parts = text.components(separatedBy: "→").map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let parse = DateFormatter()
    parse.calendar = utc
    parse.timeZone = utc.timeZone
    parse.locale = Locale(identifier: "en_US_POSIX")
    parse.dateFormat = "yyyy-MM-dd"
    guard let from = parse.date(from: parts[0]), let to = parse.date(from: parts[1]),
      parse.string(from: from) == parts[0], parse.string(from: to) == parts[1]
    else {
      // Not two dates: shown as written, unless it looks like a machine value.
      return parts.contains(where: { $0.contains("T") && $0.contains(":") }) ? nil : Change(from: parts[0], to: parts[1])
    }
    let show = DateFormatter()
    show.calendar = utc
    show.timeZone = utc.timeZone
    show.locale = locale
    let year = utc.component(.year, from: now)
    let sameYear = utc.component(.year, from: from) == year && utc.component(.year, from: to) == year
    show.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yMMMd")
    return Change(from: show.string(from: from), to: show.string(from: to))
  }

  /// A wire time such as 2026-12-25T08:07:00Z, in this device's time zone. Today's time shows alone.
  static func time(_ text: String, timeZone: TimeZone, locale: Locale, now: Date) -> String? {
    let parse = ISO8601DateFormatter()
    parse.formatOptions = [.withInternetDateTime]
    guard text.hasSuffix("Z"), let date = parse.date(from: text) else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let show = DateFormatter()
    show.calendar = calendar
    show.timeZone = timeZone
    show.locale = locale
    show.setLocalizedDateFormatFromTemplate(calendar.isDate(date, inSameDayAs: now) ? "jmm" : "MMMdjmm")
    // The narrow space some locales put before AM and PM reads the same; keep it searchable as a plain space.
    return show.string(from: date).replacingOccurrences(of: "\u{202F}", with: " ")
  }
}
