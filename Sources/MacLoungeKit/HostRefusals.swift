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
    return "Mac의 라운지 호스트가 요청 \(frames.count)건을 받지 않았어요. 방에 보이지 않는 메시지나 중단은 처리되지 않았어요. "
      + "Mac에서 Lounge 호스트를 최신 버전으로 다시 시작한 뒤 라운지 창의 ‘다시 보내기’를 누르세요."
  }

  /// Takes the acknowledged frame out of the queue, and keeps it here when the host refused it. An ack without ok
  /// comes from a host that took everything it acknowledged.
  public mutating func ack(_ ref: String, ok: Bool?, queue: inout [Data]) {
    let taken = queue.filter { Self.id($0) == ref }
    guard !taken.isEmpty else { return }
    queue.removeAll { Self.id($0) == ref }
    if ok == false, let first = taken.first, !frames.contains(where: { Self.id($0) == ref }) { frames.append(first) }
  }

  /// What the user reads while something is refused.
  public var notice: String? {
    guard !frames.isEmpty else { return nil }
    var kinds: [String] = []
    for frame in frames {
      let name = Self.name(Self.type(frame))
      if !kinds.contains(name) { kinds.append(name) }
    }
    return "라운지 호스트가 \(kinds.joined(separator: ", ")) \(frames.count)건을 받지 않았어요. 호스트가 이 Mac보다 이전 버전일 수 있어요. "
      + "Lounge 호스트를 최신 버전으로 다시 시작한 뒤 ‘다시 보내기’를 누르세요. 같은 요청은 한 번만 처리돼요."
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
    case "room_post": "방 메시지"
    case "room_handoff": "전달문 요청"
    case "room_paste": "붙여넣은 답"
    case "room_stop": "과제 중단"
    case "phone_confirm": "iPhone 확인"
    case "approval_decision", "proposal_decision": "결정"
    case "cancel": "취소"
    case "correct": "정정"
    case "event": "공유한 내용"
    default: "요청"
    }
  }
}
