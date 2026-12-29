import Foundation

/// Requests the lounge host answered with ok=false: a host older than this Mac that does not take that kind of
/// request. They leave the send queue, since sending them again to the same host is refused again, but they are kept
/// here, with a notice saying what happened and how to send them again, instead of being lost.
public struct HostRefusals: Equatable, Sendable {
  public private(set) var frames: [Data]

  public init(frames: [Data] = []) { self.frames = frames }

  /// Refused requests read back from disk. One still in the queue too was being moved when the app stopped; it stays
  /// in the queue only, is sent again, and comes back here if the host still refuses it.
  public init(frames: [Data], queued: [Data]) {
    let waiting = Set(queued.compactMap(Self.id))
    var seen = Set<String>()
    self.frames = frames.filter { frame in
      guard let id = Self.id(frame), !waiting.contains(id) else { return false }
      return seen.insert(id).inserted
    }
  }

  /// What the phone shows while something is refused: the phone cannot send it again, the Mac can.
  public var phoneNotice: String? {
    guard !frames.isEmpty else { return nil }
    return "Requests not received by the Mac host: \(frames.count). Messages and stop requests missing from the room were not processed. "
      + "Restart the latest Lounge host on your Mac, then select Retry in Lounge."
  }

  /// Requests that act on the ledger. The Mac stamps them with the host generation it is talking to, and a host
  /// serving another generation refuses them. The same list as `generation_bound` in lounge/schemas/host-frames.json.
  public static let generationBound: Set<String> = [
    "approval_decision", "proposal_decision", "correct", "cancel", "amend", "choose_recipient", "phone_confirm",
    "room_paste", "room_stop", "cache_work",
  ]

  /// Takes the acknowledged frame out of the queue, and keeps it here when the host refused it. An ack without ok
  /// comes from a host that took everything it acknowledged. Returns true for a request decided against an earlier
  /// ledger: it is dropped, since sending it again can never be right.
  @discardableResult
  public mutating func ack(_ ref: String, ok: Bool?, reason: String? = nil, queue: inout [Data]) -> Bool {
    let taken = queue.filter { Self.id($0) == ref }
    guard !taken.isEmpty else { return false }
    queue.removeAll { Self.id($0) == ref }
    if ok == false, reason == "old_generation" { return true }
    if ok == false, let first = taken.first, !frames.contains(where: { Self.id($0) == ref }) { frames.append(first) }
    return false
  }

  /// Shown when the cards of an earlier ledger leave the screen because the host now serves another one.
  public static let replacedNotice = "Lounge history changed. Previous cards were removed. Review the current cards."

  /// Shown when an earlier iPhone app answers a card: its answer cannot be matched to this ledger safely.
  public static let earlierPhoneNotice =
    "Your iPhone response was declined. Update MacLounge on your iPhone or choose on your Mac."

  /// Shown when the host refused a decision made before the ledger was moved or restored.
  public static let staleNotice = "This decision predates a move or restore of Lounge history. Review the card again."

  /// What the user reads while something is refused.
  public var notice: String? {
    guard !frames.isEmpty else { return nil }
    var kinds: [String] = []
    for frame in frames {
      let name = Self.name(Self.type(frame))
      if !kinds.contains(name) { kinds.append(name) }
    }
    return "Lounge could not accept these requests: \(kinds.joined(separator: ", ")) (total: \(frames.count)). The host may be out of date. "
      + "Restart the latest Lounge host, then select Retry. Each request is processed only once."
  }

  /// The refused frames, once, to queue again. They keep their ids, and the host keeps one copy per id.
  public mutating func retry() -> [Data] {
    defer { frames = [] }
    return frames
  }

  public static func id(_ frame: Data) -> String? { object(frame)?["id"] as? String }

  static func type(_ frame: Data) -> String { object(frame)?["type"] as? String ?? "" }

  private static func object(_ frame: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any]
  }

  static func name(_ type: String) -> String {
    switch type {
    case "room_post": "room message"
    case "room_handoff": "handoff request"
    case "room_paste": "pasted reply"
    case "room_stop": "stop task"
    case "phone_confirm": "iPhone confirmation"
    case "approval_decision", "proposal_decision": "decision"
    case "cancel": "cancel"
    case "amend": "edit"
    case "choose_recipient": "recipient selection"
    case "correct": "correction"
    case "event": "shared content"
    default: "request"
    }
  }
}
