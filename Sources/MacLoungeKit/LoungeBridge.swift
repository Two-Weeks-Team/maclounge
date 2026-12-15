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
