import CryptoKit
import Foundation

/// Rooms shown on both devices. The Mac holds every line the lounge host sent; the phone keeps a copy it fills in
/// order, one small frame per poll. Only devices that both say "rooms/2" use this; others keep the one-card path.
public enum RoomSync {
  public static let capability = "rooms/2"
  /// Lines in one frame, before the session cipher. The whole poll must stay under `Wire.maximumBodyLength`.
  public static let frameBudget = 3_000
  /// A line longer than this travels in pieces and is shown only once every piece arrived and its hash matches.
  public static let pieceBytes = 2_000
  /// Lines a phone keeps per room.
  public static let keep = 200
  /// Lines a new phone gets of a room's history.
  public static let snapshotLines = 30
  /// A room's promises and tasks, once encoded. A longer list is cut to the promises the room follows first.
  public static let infoBudget = 3_000

  public static func supported(_ capabilities: [String]?) -> Bool {
    capabilities?.contains(capability) == true
  }

  static func sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}

/// One message in a room, as the host numbered it. `label` says how an answer arrived.
public struct RoomLine: Codable, Equatable, Sendable, Identifiable {
  public let seq: Int
  public let author: String
  public var displayAuthor: String {
    switch author {
    case "나": "Me"
    case "라운지": "Lounge"
    default: author
    }
  }
  public var displayLabel: String {
    label.replacingOccurrences(of: "사용자 전달", with: "Manual handoff")
      .replacingOccurrences(of: "이전 판본", with: "Previous version")
      .replacingOccurrences(of: "중계", with: "Relay")
  }
  public let text: String
  public let label: String
  /// Set on a piece of a long line: which piece, of how many, and the hash of the whole text.
  public let part: Int?
  public let parts: Int?
  public let sha256: String?

  public var id: Int { seq }

  public init(
    seq: Int, author: String, text: String, label: String = "", part: Int? = nil, parts: Int? = nil,
    sha256: String? = nil
  ) {
    self.seq = seq
    self.author = author
    self.text = text
    self.label = label
    self.part = part
    self.parts = parts
    self.sha256 = sha256
  }

  /// The pieces this line travels in. A short line is one piece: itself.
  func pieces() -> [RoomLine] {
    guard text.utf8.count > RoomSync.pieceBytes else { return [self] }
    var chunks: [String] = []
    var current = ""
    for ch in text {
      if (current + String(ch)).utf8.count > RoomSync.pieceBytes {
        chunks.append(current)
        current = ""
      }
      current.append(ch)
    }
    chunks.append(current)
    let hash = RoomSync.sha256(text)
    return chunks.enumerated().map {
      RoomLine(
        seq: seq, author: author, text: $0.element, label: label, part: $0.offset, parts: chunks.count, sha256: hash)
    }
  }
}

/// What a room shows besides its lines: the promises it can follow and each task's state with the next step.
public struct RoomInfo: Codable, Equatable, Sendable {
  public struct Goal: Codable, Equatable, Sendable, Identifiable {
    public let key: String
    public let title: String
    public let revision: Int?
    public let followed: Bool
    public var id: String { key }
    public init(key: String, title: String, revision: Int?, followed: Bool) {
      self.key = key
      self.title = title
      self.revision = revision
      self.followed = followed
    }
  }
  public struct Task: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let app: String
    public let goal: String
    public let revision: Int
    public let state: String
    public let next: String

    /// Older hosts use localized strings as task identifiers. Preserve the wire values.
    public var displayNext: String {
      switch next {
      case "전달문 복사": "Copy Handoff"
      case "답 붙여넣기 또는 중단": "Paste Reply or Stop"
      case "새 판본으로 다시 요청": "Request the latest version"
      case "앱 응답 기다림": "Wait for the app to reply"
      case "다시 공유": "Share again"
      default: next
      }
    }

    public var displayState: String {
      switch state {
      case "직접 전달 대기": "Awaiting handoff"
      case "사용자 전달 중": "Waiting for reply"
      case "중단됨": "Stopped"
      case "이전 판본 과제": "Previous version"
      case "답변 도착": "Reply received"
      case "중계 공유됨": "Shared via relay"
      case "중계 확인 필요": "Check relay"
      case "앱에 보냄": "Sent to app"
      case "앱 호출 확인 필요": "Check app connection"
      default: state
      }
    }
    public init(id: String, app: String, goal: String, revision: Int, state: String, next: String) {
      self.id = id
      self.app = app
      self.goal = goal
      self.revision = revision
      self.state = state
      self.next = next
    }
  }
  public let goals: [Goal]
  public let tasks: [Task]
  /// Promises left out to fit the frame. The Mac window lists them.
  public let more: Int?
  public init(goals: [Goal], tasks: [Task], more: Int? = nil) {
    self.goals = goals
    self.tasks = tasks
    self.more = more
  }

  /// The info cut to `budget` bytes: other promises go first, then the oldest tasks, then followed promises.
  public func fitted(_ budget: Int = RoomSync.infoBudget) -> RoomInfo {
    func size(_ info: RoomInfo) -> Int { (try? JSONEncoder().encode(info).count) ?? .max }
    var goals = self.goals
    var tasks = self.tasks
    var cut: RoomInfo { RoomInfo(goals: goals, tasks: tasks, more: self.goals.count > goals.count ? self.goals.count - goals.count + (more ?? 0) : more) }
    while size(cut) > budget, let i = goals.lastIndex(where: { !$0.followed }) { goals.remove(at: i) }
    while size(cut) > budget, !tasks.isEmpty { tasks.removeLast() }
    while size(cut) > budget, !goals.isEmpty { goals.removeLast() }
    return cut
  }

  var digest: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys  // The same info gives the same digest on both devices.
    return RoomSync.sha256(String(decoding: (try? encoder.encode(self)) ?? Data(), as: UTF8.self))
  }

  /// The promise a new message is about, before the user picks: the room's only followed one. Otherwise none, so the
  /// user chooses and nothing goes out on a guess.
  public var preselected: String? {
    let followed = goals.filter(\.followed)
    return followed.count == 1 ? followed[0].key : nil
  }

  /// Where a message about this promise goes, at the revision shown now. Nil when the room no longer offers it.
  public func address(_ goal: String?, mentions: [String] = [], team: Bool = false) -> RoomAddress? {
    guard let item = goals.first(where: { $0.key == goal }), let revision = item.revision else { return nil }
    return RoomAddress(goal: item.key, revision: revision, mentions: mentions, team: team)
  }
}

/// Who a message is for. Nil apps means the room's rule (ChatGPT first).
public struct RoomAddress: Codable, Equatable, Sendable {
  public let goal: String
  /// The revision the user saw when choosing. The host makes no task if the promise changed since.
  public let revision: Int
  public let mentions: [String]
  public let team: Bool
  public init(goal: String, revision: Int, mentions: [String] = [], team: Bool = false) {
    self.goal = goal
    self.revision = revision
    self.mentions = mentions
    self.team = team
  }
}

public struct RoomFrame: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable {
    /// Mac to phone: the room starts over from `base`; earlier lines are gone.
    case snapshot
    /// Mac to phone: lines after the ones the phone confirmed.
    case delta
    /// Either way: confirmations only.
    case ack
    /// Phone to Mac: something the user wrote in a room.
    case post
    /// Phone to Mac: copy a task's handoff, carry back an answer, or stop the task.
    case task
    /// Mac to phone: the handoff text the phone asked for.
    case handoff
  }

  public let v: Int
  /// The Mac's run. A phone holding another run's copy starts over.
  public let sessionID: String
  public let kind: Kind
  public let roomID: String?
  public let name: String?
  public let base: Int?
  public let lines: [RoomLine]?
  /// Phone to Mac: the last line received in order, per room, and pieces received of the next one.
  public let acks: [String: Int]?
  public let pieces: [String: Int]?
  /// Phone to Mac: what the user wrote, under its own ID so a resend posts once.
  public let messageID: String?
  public let text: String?
  /// Mac to phone: posts the Mac took, by ID.
  public let confirmed: [String]?
  /// Mac to phone: the room's promises and tasks, sent until the phone confirms this exact version.
  public let info: RoomInfo?
  /// Phone to Mac: the version of each room's info the phone holds.
  public let infos: [String: String]?
  /// Phone to Mac: which promise a post is about and who it is for.
  public let address: RoomAddress?
  /// The task a task or handoff frame is about.
  public let taskID: String?
  /// Phone to Mac: what to do with the task.
  public let action: RoomTaskAction?
  /// Phone to Mac: the handoffs the phone holds, so the Mac stops sending them.
  public let handoffs: [String]?
  /// Mac to phone: the ledger change this run follows, such as a replaced ledger or something the user forgot. A phone
  /// that has not seen it drops what it wrote before, which was about rooms as they were.
  public let reset: String?

  public init(
    sessionID: String, kind: Kind, roomID: String? = nil, name: String? = nil, base: Int? = nil,
    lines: [RoomLine]? = nil, acks: [String: Int]? = nil, pieces: [String: Int]? = nil, messageID: String? = nil,
    text: String? = nil, confirmed: [String]? = nil, info: RoomInfo? = nil, infos: [String: String]? = nil,
    address: RoomAddress? = nil, taskID: String? = nil, action: RoomTaskAction? = nil, handoffs: [String]? = nil,
    reset: String? = nil
  ) {
    v = 2
    self.sessionID = sessionID
    self.kind = kind
    self.roomID = roomID
    self.name = name
    self.base = base
    self.lines = lines
    self.acks = acks
    self.pieces = pieces
    self.messageID = messageID
    self.text = text
    self.confirmed = confirmed
    self.info = info
    self.infos = infos
    self.address = address
    self.taskID = taskID
    self.action = action
    self.handoffs = handoffs
    self.reset = reset
  }
}

/// What the user does with a task from the phone, the same three steps the Mac window offers.
public enum RoomTaskAction: String, Codable, Sendable {
  case handoff, paste, stop

  /// The longest answer the phone carries back, and the longest handoff the Mac sends to the phone.
  public static let longest = 6_000

  /// Whether the task's next step allows this action now.
  public func fits(_ task: RoomInfo.Task) -> Bool {
    switch self {
    case .handoff: task.displayNext == "Copy Handoff"
    case .paste, .stop: task.displayNext == "Paste Reply or Stop"
    }
  }
}

/// The Mac side: every room line from the host, and what the phone confirmed in this session.
public struct RoomOutbox: Equatable, Sendable {
  public struct Room: Equatable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public var lines: [RoomLine]
    /// Everything the host sent, for the Mac window. The phone gets `phoneInfo`, cut to fit one frame.
    public var info: RoomInfo?
    public var latest: Int { lines.last?.seq ?? 0 }
    var phoneInfo: RoomInfo? { info?.fitted() }
  }

  public let sessionID: String
  /// Set when this run starts over because the ledger changed under it; see `RoomFrame.reset`.
  public let reset: String?
  public private(set) var rooms: [Room] = []
  /// Whether the phone answered under this run. Until it does, a run with no rooms still tells it to start over.
  private var joined = false
  private var acked: [String: Int] = [:]
  private var piecesSeen: [String: Int] = [:]
  private var infoSeen: [String: String] = [:]
  /// The room served last, so a room that cannot make progress never holds up the others.
  private var turn = 0
  private var confirmations: [String] = []
  private var taken: [String] = []
  /// Handoff texts the phone asked for and does not hold yet, oldest first.
  private var handoffs: [(room: String, task: String, text: String?)] = []

  public static func == (a: RoomOutbox, b: RoomOutbox) -> Bool {
    a.sessionID == b.sessionID && a.reset == b.reset && a.joined == b.joined && a.rooms == b.rooms
      && a.acked == b.acked && a.piecesSeen == b.piecesSeen
      && a.infoSeen == b.infoSeen && a.turn == b.turn && a.confirmations == b.confirmations && a.taken == b.taken
      && a.handoffs.map(\.task) == b.handoffs.map(\.task)
  }

  /// The handoff text for a task the phone asked to copy. A text too long for one frame goes as none, and the phone
  /// says to copy it on the Mac.
  public mutating func handoff(roomID: String, task: String, text: String) {
    handoffs.removeAll { $0.task == task }
    handoffs.append((roomID, task, text.utf8.count <= RoomTaskAction.longest ? text : nil))
  }

  public init(sessionID: String = UUID().uuidString, reset: String? = nil) {
    self.sessionID = sessionID
    self.reset = reset
  }

  /// A line from the host. The host numbers lines per room, so a replay of the same line changes nothing.
  public mutating func add(roomID: String, name: String, line: RoomLine) {
    if let i = rooms.firstIndex(where: { $0.id == roomID }) {
      rooms[i].name = name
      guard !rooms[i].lines.contains(where: { $0.seq == line.seq }) else { return }
      rooms[i].lines.append(line)
      rooms[i].lines.sort { $0.seq < $1.seq }
    } else {
      rooms.append(Room(id: roomID, name: name, lines: [line]))
    }
  }

  /// The room's promises and tasks from the host.
  public mutating func update(roomID: String, name: String, info: RoomInfo) {
    if let i = rooms.firstIndex(where: { $0.id == roomID }) {
      rooms[i].name = name
      rooms[i].info = info
    } else {
      rooms.append(Room(id: roomID, name: name, lines: [], info: info))
    }
  }

  /// What the phone sent: confirmations of lines, and a post to forward. Returns the post the first time it is seen.
  public mutating func receive(_ frame: RoomFrame) -> RoomFrame? {
    guard frame.v == 2 else { return nil }
    joined = frame.sessionID == sessionID
    guard joined else {
      // A phone that relaunched, or still holds another run's copy, holds nothing of this run: every room starts over.
      // Its posts wait until it has this run's ID, so nothing it wrote is taken twice across runs.
      acked = [:]
      piecesSeen = [:]
      infoSeen = [:]
      handoffs = []
      return nil
    }
    // The phone says what it holds now, whole. A phone that relaunched with nothing gets each room again.
    acked = frame.acks ?? [:]
    piecesSeen = frame.pieces ?? [:]
    infoSeen = frame.infos ?? [:]
    let held = Set(frame.handoffs ?? [])
    handoffs.removeAll { held.contains($0.task) }
    guard let id = frame.messageID, let room = frame.roomID, rooms.contains(where: { $0.id == room }) else { return nil }
    // Checked against the room as this run shows it now: a post about a promise that moved on, or a step the task no
    // longer takes, was decided on a room that is gone, such as one of a ledger the host has since replaced.
    let info = rooms.first(where: { $0.id == room })?.info
    switch frame.kind {
    case .post:
      guard let text = frame.text, !text.isEmpty, text.count <= 2000, let address = frame.address,
        info?.goals.contains(where: { $0.key == address.goal && $0.revision == address.revision }) == true
      else { return nil }
    case .task:
      guard let task = frame.taskID, let action = frame.action,
        info?.tasks.first(where: { $0.id == task }).map(action.fits) == true
      else { return nil }
      if action == .paste {
        guard let text = frame.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          text.utf8.count <= RoomTaskAction.longest
        else { return nil }
      }
    default:
      return nil
    }
    if !confirmations.contains(id) { confirmations.append(id) }
    guard !taken.contains(id) else { return nil }
    taken.append(id)
    if taken.count > 500 { taken.removeFirst(taken.count - 500) }
    return frame
  }

  /// The next frame for the phone, or nil when it holds everything.
  public mutating func next() -> RoomFrame? {
    let confirmed = confirmations.isEmpty ? nil : confirmations
    confirmations = []
    // The user waits for a handoff they asked for: it goes before room lines.
    if let first = handoffs.first {
      return RoomFrame(
        sessionID: sessionID, kind: .handoff, roomID: first.room, text: first.text, confirmed: confirmed,
        taskID: first.task, reset: reset)
    }
    // Rooms take turns, so a large or stuck room never keeps the others waiting.
    let order = rooms.indices.map { (turn + $0) % max(rooms.count, 1) }
    for index in order {
      let room = rooms[index]
      turn = (index + 1) % rooms.count
      let have = acked[room.id]
      if have == nil {
        // A phone that has nothing of this room in this session starts from its recent lines, until it confirms.
        let start = room.lines.suffix(RoomSync.snapshotLines).first?.seq ?? 1
        let lines = fill(
          room.lines.filter { $0.seq >= start }, room: room.id, next: start, budget: RoomSync.frameBudget - infoBytes(room))
        if lines.isEmpty && room.phoneInfo == nil { continue }
        return RoomFrame(
          sessionID: sessionID, kind: .snapshot, roomID: room.id, name: room.name, base: start - 1, lines: lines,
          confirmed: confirmed, info: room.phoneInfo, reset: reset)
      }
      if let info = room.phoneInfo, have != nil, infoSeen[room.id] != info.digest, have! >= room.latest {
        return RoomFrame(
          sessionID: sessionID, kind: .delta, roomID: room.id, name: room.name, lines: [], confirmed: confirmed,
          info: info, reset: reset)
      }
      guard let have, have < room.latest else { continue }
      let sendsInfo = infoSeen[room.id] != room.phoneInfo?.digest
      let lines = fill(
        room.lines.filter { $0.seq > have }, room: room.id, next: have + 1,
        budget: RoomSync.frameBudget - (sendsInfo ? infoBytes(room) : 0))
      if lines.isEmpty { continue }
      return RoomFrame(
        sessionID: sessionID, kind: .delta, roomID: room.id, name: room.name, lines: lines, confirmed: confirmed,
        info: infoSeen[room.id] == room.phoneInfo?.digest ? nil : room.phoneInfo, reset: reset)
    }
    // A run with nothing to send still tells a phone holding another run's rooms to drop them.
    guard confirmed != nil || !joined else { return nil }
    return RoomFrame(sessionID: sessionID, kind: .ack, confirmed: confirmed, reset: reset)
  }

  /// Whole lines up to the frame budget, or the next missing piece of a long line.
  private func infoBytes(_ room: Room) -> Int {
    room.phoneInfo.flatMap { try? JSONEncoder().encode($0).count } ?? 0
  }

  private func fill(_ lines: [RoomLine], room: String, next: Int, budget: Int) -> [RoomLine] {
    var out: [RoomLine] = []
    var size = 0
    for line in lines {
      let pieces = line.pieces()
      if pieces.count > 1 {
        if !out.isEmpty { break }
        let seen = line.seq == next ? (piecesSeen[room] ?? 0) : 0
        return seen < pieces.count ? [pieces[seen]] : []
      }
      let bytes = (try? JSONEncoder().encode(line).count) ?? RoomSync.frameBudget
      if size + bytes > budget, !out.isEmpty { break }
      out.append(line)
      size += bytes
    }
    return out
  }
}

/// The phone side: rooms filled strictly in order. A gap waits for the missing line; a repeat changes nothing.
public struct RoomInbox: Equatable, Sendable {
  public struct Room: Equatable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public var lines: [RoomLine]
    /// The last line held in order.
    public var through: Int
    public var info: RoomInfo?
    var early: [Int: RoomLine] = [:]
    var parts: [RoomLine] = []
  }

  public private(set) var sessionID: String?
  /// The last ledger change this phone followed; see `RoomFrame.reset`.
  public private(set) var reset: String?
  public private(set) var rooms: [Room] = []
  /// What the user wrote that the Mac has not confirmed. Sent one at a time until it is.
  public private(set) var outgoing: [RoomFrame] = []
  /// Handoff texts received, by task. Nil text: too long for the phone, copy it on the Mac.
  public private(set) var handoffs: [String: String?] = [:]

  public init() {}

  public mutating func apply(_ frame: RoomFrame) {
    guard frame.v == 2 else { return }
    if frame.sessionID != sessionID {
      // Another Mac run: what the phone holds may not match it any more. Unsent posts go again under the new run,
      // unless the ledger changed: they were about rooms as they were.
      sessionID = frame.sessionID
      rooms = []
      if let next = frame.reset, next != reset {
        reset = next
        outgoing = []
      }
      outgoing = outgoing.map {
        RoomFrame(
          sessionID: frame.sessionID, kind: $0.kind, roomID: $0.roomID, messageID: $0.messageID, text: $0.text,
          address: $0.address, taskID: $0.taskID, action: $0.action)
      }
      handoffs = [:]
    }
    if let confirmed = frame.confirmed {
      outgoing.removeAll { confirmed.contains($0.messageID ?? "") }
    }
    if frame.kind == .handoff, let task = frame.taskID {
      handoffs[task] = .some(frame.text)
      return
    }
    guard let id = frame.roomID, let lines = frame.lines else { return }
    var room =
      rooms.first(where: { $0.id == id }) ?? Room(id: id, name: frame.name ?? "", lines: [], through: 0)
    if let name = frame.name { room.name = name }
    if frame.kind == .snapshot, let base = frame.base, base > room.through || room.lines.isEmpty {
      room = Room(id: id, name: room.name, lines: [], through: base, info: room.info)
    }
    if let info = frame.info { room.info = info }
    for line in lines { take(line, into: &room) }
    if room.lines.count > RoomSync.keep { room.lines.removeFirst(room.lines.count - RoomSync.keep) }
    if let i = rooms.firstIndex(where: { $0.id == id }) { rooms[i] = room } else { rooms.append(room) }
    // What the user wrote waits for the room as this run shows it. A post about a promise that moved on, or a step the
    // task no longer takes, was decided on a room that is gone, such as one of a ledger the host has since replaced.
    if let info = room.info {
      outgoing.removeAll { item in
        guard item.roomID == id else { return false }
        switch item.kind {
        case .post: return !info.goals.contains { $0.key == item.address?.goal && $0.revision == item.address?.revision }
        case .task:
          return info.tasks.first(where: { $0.id == item.taskID }).map { item.action?.fits($0) == true } != true
        default: return false
        }
      }
    }
  }

  private func take(_ line: RoomLine, into room: inout Room) {
    guard line.seq > room.through else { return }
    if let parts = line.parts, let part = line.part {
      guard line.seq == room.through + 1, part == room.parts.count, room.parts.allSatisfy({ $0.seq == line.seq })
      else { return }
      room.parts.append(line)
      guard room.parts.count == parts else { return }
      let text = room.parts.map(\.text).joined()
      let complete = text.utf8.count > 0 && RoomSync.sha256(text) == line.sha256
      room.parts = []
      // A piece that does not add up drops the line's pieces; the Mac sends them again from the first.
      guard complete else { return }
      append(RoomLine(seq: line.seq, author: line.author, text: text, label: line.label), to: &room)
      return
    }
    guard line.seq == room.through + 1 else {
      room.early[line.seq] = line
      return
    }
    append(line, to: &room)
  }

  private func append(_ line: RoomLine, to room: inout Room) {
    room.lines.append(line)
    room.through = line.seq
    while let next = room.early.removeValue(forKey: room.through + 1) {
      room.lines.append(next)
      room.through = next.seq
    }
  }

  /// What goes back to the Mac with the next status: the oldest unconfirmed post, or confirmations only.
  public func reply() -> RoomFrame? {
    // Before any frame, the phone still says it holds nothing, so a Mac that served an earlier launch starts over.
    guard let sessionID else { return RoomFrame(sessionID: "", kind: .ack, acks: [:]) }
    let acks = Dictionary(uniqueKeysWithValues: rooms.map { ($0.id, $0.through) })
    let pieces = Dictionary(uniqueKeysWithValues: rooms.map { ($0.id, $0.parts.count) })
    let infos = Dictionary(uniqueKeysWithValues: rooms.compactMap { r in r.info.map { (r.id, $0.digest) } })
    let held = handoffs.isEmpty ? nil : handoffs.keys.sorted()
    // A post waits for its room; one whose room never comes back does not hold up the others.
    if let post = outgoing.first(where: { item in rooms.contains { $0.id == item.roomID } }) {
      return RoomFrame(
        sessionID: sessionID, kind: post.kind, roomID: post.roomID, acks: acks, pieces: pieces,
        messageID: post.messageID, text: post.text, infos: infos, address: post.address, taskID: post.taskID,
        action: post.action, handoffs: held)
    }
    return RoomFrame(sessionID: sessionID, kind: .ack, acks: acks, pieces: pieces, infos: infos, handoffs: held)
  }

  /// Something the user wrote. It shows in the room only once the host sends it back as a line.
  /// Something the user wrote, about the promise they chose. Without a chosen promise nothing is queued.
  @discardableResult
  public mutating func write(
    _ text: String, in roomID: String, to address: RoomAddress?, id: String = UUID().uuidString
  ) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let sessionID, let address, !trimmed.isEmpty, trimmed.count <= 2000,
      let room = rooms.first(where: { $0.id == roomID }),
      room.info?.goals.contains(where: { $0.key == address.goal && $0.revision == address.revision }) == true
    else { return false }
    outgoing.append(
      RoomFrame(sessionID: sessionID, kind: .post, roomID: roomID, messageID: id, text: trimmed, address: address))
    return true
  }

  /// A step on a task, from the phone. Queued only while the task's next step allows it; a resend acts once.
  @discardableResult
  public mutating func act(
    _ action: RoomTaskAction, on taskID: String, in roomID: String, text: String? = nil, id: String = UUID().uuidString
  ) -> Bool {
    guard let sessionID, let task = rooms.first(where: { $0.id == roomID })?.info?.tasks.first(where: { $0.id == taskID }),
      action.fits(task), !outgoing.contains(where: { $0.taskID == taskID && $0.action == action })
    else { return false }
    var answer: String?
    if action == .paste {
      let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, trimmed.utf8.count <= RoomTaskAction.longest else { return false }
      answer = trimmed
    }
    if action == .handoff { handoffs.removeValue(forKey: taskID) }
    outgoing.append(
      RoomFrame(sessionID: sessionID, kind: .task, roomID: roomID, messageID: id, text: answer, taskID: taskID,
                action: action))
    return true
  }

  /// Whether a step on this task waits for the Mac.
  public func sending(_ action: RoomTaskAction, on taskID: String) -> Bool {
    outgoing.contains { $0.taskID == taskID && $0.action == action }
  }

  public var pending: Int { outgoing.filter { $0.kind == .post }.count }
}

/// The line to name next to the message field once the room has changed: the latest one an app or a teammate wrote
/// after `seen`. The user's own lines and the lounge's notes are not news, so a batch that ends with a lounge note still
/// names the answer before it. A room that was empty has `seen` 0, and its first answer counts.
public enum RoomArrival {
  public static let quiet: Set<String> = ["나", "라운지", "Me", "Lounge"]

  public static func latest(in lines: [RoomLine], after seen: Int) -> RoomLine? {
    lines.last { $0.seq > seen && !quiet.contains($0.author) }
  }
}

/// A private stream for a single subscription. Never persist this in room history.
extension RoomSync {
  public struct Evidence: Decodable, Equatable, Sendable {
    let project_id, room_id, case_id, source_digest: String
    public let revision: Int64
    public let source, source_name, previous, quote, interpretation, question: String
  }

  public struct CaseFrame: Decodable, Sendable {
    struct Event: Decodable, Sendable {
      let kind, session: String
      let seq: Int
      let card: Evidence?
    }
    let event: Event
    // Keep the original JSON tokens for the strict team.v1 decoder.
    let wire: String?

    /// Preserve a bad frame's position so it clears the visible card without
    /// swallowing a later withdrawal. Only synthetic previews use a batch.
    static func previewFrames(_ data: Data) -> [Self?] {
      struct Sample: Decodable {
        let frame: CaseFrame?
        init(from decoder: Decoder) {
          frame = try? CaseFrame(from: decoder)
        }
      }
      guard let samples = try? JSONDecoder().decode([Sample].self, from: data) else {
        return [nil]
      }
      return samples.map(\.frame)
    }
  }

  public struct CaseDisplay: Sendable {
    public enum Status: Equatable, Sendable { case unavailable, held, readOnly }
    public private(set) var status = Status.unavailable
    public private(set) var card: Evidence?
    public var canApprove: Bool { false }

    private let projectID, roomID, caseID: String
    private var session: String?
    private var sequence = -1
    private var revision: Int64 = 0

    public init(projectID: String, roomID: String, caseID: String) {
      self.projectID = projectID
      self.roomID = roomID
      self.caseID = caseID
    }

    /// The caller supplies a fresh subscription ID on reconnect. Clear the
    /// previous contents synchronously, before waiting for even the first frame.
    public mutating func begin(session: String?) {
      self.session = session
      sequence = -1
      card = nil
      status = .unavailable
    }

    public mutating func apply(_ frame: CaseFrame?) {
      guard let frame else {
        card = nil
        status = .held
        return
      }
      let event = frame.event
      guard !event.session.isEmpty, event.session == session, event.seq > sequence else { return }
      if sequence == -1 {
        guard event.kind == "reset", event.seq == 0 else { return }
        sequence = 0
        return
      }
      sequence = event.seq
      if event.kind == "show", let item = event.card, item.revision < revision { return }
      card = nil
      status = event.kind == "remove" ? .unavailable : .held
      guard event.kind == "show", let item = event.card, let wire = frame.wire,
        case .readOnly(let request) = TeamCase.preview(Data(wire.utf8)),
        request.projectID == projectID, request.roomID == roomID, request.caseID == caseID,
        item.project_id == projectID, item.room_id == roomID, item.case_id == caseID,
        item.revision == request.revision, item.source_digest == request.sourceDigest,
        !item.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !item.source_name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        RoomSync.sha256(item.source) == request.sourceDigest
      else { return }
      revision = item.revision
      card = item
      status = .readOnly
    }
  }
}

#if DEBUG && canImport(SwiftUI)
import SwiftUI

/// Synthetic input from lounge/tests/test_team_projection.py. This view has
/// no access to the live bridge, an approval handler or any stored room.
public struct CasePreview: View {
  @State private var display: RoomSync.CaseDisplay
  @State private var remaining: [RoomSync.CaseFrame?]

  public init(json: String) {
    let frames = RoomSync.CaseFrame.previewFrames(Data(json.utf8))
    var model = RoomSync.CaseDisplay(projectID: "team", roomID: "design", caseID: "due-01")
    model.begin(session: frames.first.flatMap { $0?.event.session })
    for frame in frames.prefix(2) { model.apply(frame) }
    _display = State(initialValue: model)
    _remaining = State(initialValue: Array(frames.dropFirst(2)))
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("Deadline review", systemImage: "calendar").font(.title2.bold())
      if let card = display.card {
        Text(verbatim: "schedule.md, Version \(card.revision)")
          .font(.headline).accessibilityAddTraits(.isHeader)
        entry("You asked", card.quote)
        entry("Team interpretation", card.interpretation)
        Divider()
        entry("Source", card.source_name)
        if !card.previous.isEmpty {
          entry("Previous deadline", card.previous)
        }
        entry("Current deadline", card.source)
        entry("Open question", card.question)
        HStack {
          Button("Approve") {}.buttonStyle(.bordered).disabled(!display.canApprove)
          Text("Read only").foregroundStyle(.secondary)
        }
      } else if display.status == .held {
        Label("On hold. Check the source and connection.", systemImage: "pause.circle")
      } else {
        Label("Access unavailable", systemImage: "lock")
      }
      if !remaining.isEmpty {
        Button("Load next update") {
          guard !remaining.isEmpty else { return }
          display.apply(remaining.removeFirst())
        }.buttonStyle(.borderedProminent)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .padding()
  }

  private func entry(_ title: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(verbatim: title).font(.caption.bold()).foregroundStyle(.secondary)
      Text(verbatim: text)
    }.accessibilityElement(children: .combine)
  }
}
#endif
