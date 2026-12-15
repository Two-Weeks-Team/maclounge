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
  public init(
    id: String, kind: String, title: String, digest: String = "", fields: [String: String] = [:]
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.digest = digest
    self.fields = fields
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
      return LoungeCard(id: id, kind: "receipt", title: "승인됨", fields: ["undo_until": undoUntil ?? ""])
    case "blocked":
      let title = reason == "duplicate" ? "같은 작업이 이미 실행되어 다시 하지 않았어요" : "내용이 바뀌어 실행을 멈췄어요"
      return LoungeCard(id: id, kind: "notice", title: title)
    case "unknown":
      return LoungeCard(id: id, kind: "notice", title: "실행 결과를 확인해 주세요")
    default:
      return nil
    }
  }
  /// Choices a registered iPhone may send. Flow proposals need the comparison view on the Mac.
  /// What replaces a card when the ledger refused the decision made on it. It offers no choice, so neither device
  /// keeps waiting on an answer that will never come, and the reason shows on both.
  public static func refused(id: String) -> LoungeCard {
    LoungeCard(
      id: id, kind: "notice", title: "이 결정은 반영되지 않았어요",
      fields: ["이유": "만료됐거나 이미 처리된 요청이에요. 최신 카드를 확인해 주세요."])
  }
  public var phoneChoices: [String] {
    switch kind {
    case "approval_request": return ["approve", "reject"]
    case "receipt": return ["cancel"]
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

public struct LoungeReply: Codable, Equatable, Sendable {
  public let id, digest, choice: String
  public init(card: LoungeCard, choice: String) {
    id = card.id
    digest = card.digest
    self.choice = choice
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
