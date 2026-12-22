import Foundation

/// Read-only view of one AgentCottage team.v1 message. A well-formed message says
/// nothing about the live grant, the authenticated session or the user's consent.
public struct TeamCase: Equatable, Sendable {
  public enum Preview: Equatable, Sendable {
    case held
    case readOnly(TeamCase)
  }

  public enum WireError: Error { case invalid }

  public static func preview(_ data: Data) -> Preview {
    guard let value = try? decode(data) else { return .held }
    return .readOnly(value)
  }

  public var canExecute: Bool { false }
  public let projectID, roomID, caseID, requestID, operationID: String
  public let revision, assignmentEpoch: Int64
  public let action, actorID, deviceID, roleID, targetID: String
  public let sourceDigest, targetDigest, draftDigest, expiresAt: String
  public let decision: String?

  public static func decode(_ data: Data) throws -> Self {
    // v1 is flat. No allowed key or value contains a comma, and no key contains
    // a colon. Split before unescaping so duplicate keys and number tokens survive.
    let space = CharacterSet(charactersIn: " \t\r\n")
    guard let raw = String(data: data, encoding: .utf8), raw.utf8.allSatisfy({ $0 < 128 })
    else { throw WireError.invalid }
    let text = raw.trimmingCharacters(in: space)
    guard text.first == "{", text.last == "}" else { throw WireError.invalid }
    let decoder = JSONDecoder()
    func string(_ token: String) throws -> String {
      guard token.first == "\"", token.last == "\"",
        let value = try? decoder.decode(String.self, from: Data(token.utf8)),
        value.utf8.allSatisfy({ $0 < 128 })
      else { throw WireError.invalid }
      return value
    }
    var fields = [String: String]()
    for member in text.dropFirst().dropLast().split(
      separator: ",", omittingEmptySubsequences: false)
    {
      let pair = member.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      guard pair.count == 2 else { throw WireError.invalid }
      let key = try string(pair[0].trimmingCharacters(in: space))
      guard fields[key] == nil else { throw WireError.invalid }
      fields[key] = pair[1].trimmingCharacters(in: space)
    }

    func integer(_ key: String) throws -> Int64 {
      guard let token = fields.removeValue(forKey: key),
        let value = Int64(token), value > 0, String(value) == token
      else { throw WireError.invalid }
      return value
    }
    func field(_ key: String, _ pattern: String) throws -> String {
      guard let token = fields.removeValue(forKey: key) else { throw WireError.invalid }
      let value = try string(token)
      guard value.wholeMatch(of: try Regex(pattern)) != nil else { throw WireError.invalid }
      return value
    }
    func id(_ key: String) throws -> String { try field(key, "[A-Za-z0-9][A-Za-z0-9_-]{0,127}") }
    _ = try field("schema", #"team\.v1"#)
    let action = try field("action", "inspect|prepare|decide|status|cancel")
    let role = try field("role_id", "owner|researcher|reviewer|executor|observer")
    guard action != "decide" || role == "owner" else { throw WireError.invalid }
    let expires = try field("expires_at", "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
    guard validUTC(expires) else { throw WireError.invalid }
    let hash = "[0-9a-f]{64}"
    let value = try Self(
      projectID: id("project_id"), roomID: id("room_id"), caseID: id("case_id"),
      requestID: id("request_id"), operationID: id("operation_id"),
      revision: integer("revision"), assignmentEpoch: integer("assignment_epoch"),
      action: action, actorID: id("actor_id"), deviceID: id("device_id"), roleID: role,
      targetID: field("target_id", #"schedule\.md"#), sourceDigest: field("source_digest", hash),
      targetDigest: field("target_digest", hash), draftDigest: field("draft_digest", hash),
      expiresAt: expires,
      decision: action == "decide" ? field("decision", "approve|reject|revoke") : nil)
    guard fields.isEmpty else { throw WireError.invalid }
    return value
  }

  // The wire calendar is proleptic Gregorian, including dates before October 1582.
  private static func validUTC(_ value: String) -> Bool {
    let parts = value.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    guard parts.count == 6 else { return false }
    let year = parts[0]
    let month = parts[1]
    let day = parts[2]
    guard year > 0, (1...12).contains(month) else { return false }
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    return (1...days[month - 1]).contains(day) && parts[3] < 24 && parts[4] < 60 && parts[5] < 60
  }

  /// Check consistency of an ordered trace of already accepted messages. Only
  /// the ledger may authenticate devices or admit a new request.
  public struct Trace {
    private struct Operation {
      let origin: TeamCase
      var prepared = false
      var decisionDevice: String?
    }
    private var operations: [String: Operation] = [:]
    private var seen: [String: TeamCase] = [:]

    public init() {}

    public mutating func observe(_ event: TeamCase) -> Bool {
      if let prior = seen[event.requestID] { return prior == event }
      var operation = operations[event.operationID] ?? Operation(origin: event)
      let first = operation.origin
      guard first.projectID == event.projectID, first.roomID == event.roomID,
        first.caseID == event.caseID, first.revision == event.revision,
        first.actorID == event.actorID, first.roleID == event.roleID,
        first.assignmentEpoch == event.assignmentEpoch, first.targetID == event.targetID,
        first.sourceDigest == event.sourceDigest, first.targetDigest == event.targetDigest,
        first.draftDigest == event.draftDigest
      else { return false }
      switch event.action {
      case "inspect", "prepare":
        guard event.deviceID == first.deviceID else { return false }
        if event.action == "prepare" { operation.prepared = true }
      case "decide":
        guard operation.prepared,
          operation.decisionDevice == nil || operation.decisionDevice == event.deviceID
        else { return false }
        operation.decisionDevice = event.deviceID
      case "status", "cancel":
        guard operation.prepared,
          first.deviceID == event.deviceID || operation.decisionDevice == event.deviceID
        else { return false }
      default: return false
      }
      operations[event.operationID] = operation
      seen[event.requestID] = event
      return true
    }
  }
}
