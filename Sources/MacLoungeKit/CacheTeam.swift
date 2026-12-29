import Foundation

/// What the agents on the Mac did around one cache offer, and who takes the next one and why. It sits apart from the
/// person's answer: agents only gave advice, and only the person's answer moved anything. Names are the agents' own
/// names on that Mac. No paths, projects or device details.
public struct CacheTeamNote: Codable, Equatable, Sendable {
  /// One agent's part before anything moved.
  public struct Part: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case researcher, reviewer }
    public let agent: String
    public let role: Role
    /// Set only when the Mac holds the reviewer's real reply to the researcher's request, about the same evidence.
    /// Two separate opinions are never shown as one agent asking the other.
    public let answered: String?
    public let forecastBytes: Int64?
    public let vote: String?
    public let prediction: String?

    public init(agent: String, role: Role, answered: String? = nil, forecastBytes: Int64? = nil,
                vote: String? = nil, prediction: String? = nil) {
      self.agent = agent
      self.role = role
      self.answered = answered
      self.forecastBytes = forecastBytes
      self.vote = vote
      self.prediction = prediction
    }
  }

  /// A separate agent's look at the move afterwards. Only for a folder that really moved.
  public struct Reading: Codable, Equatable, Sendable {
    public let agent: String
    public let movedBytes: Int64
    /// Total free space read by the observer. Older notes carried only the change.
    public let freeBytes: Int64?
    public let changeBytes: Int64
    public let creditedBytes: Int64

    public init(agent: String, movedBytes: Int64, changeBytes: Int64, creditedBytes: Int64, freeBytes: Int64? = nil) {
      self.agent = agent
      self.movedBytes = movedBytes
      self.freeBytes = freeBytes
      self.changeBytes = changeBytes
      self.creditedBytes = creditedBytes
    }
  }

  /// Who leads or advises on the next cache task, and the recorded reason.
  public struct Pick: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable { case forecastCompared, reviewMatched, noExperience, held }
    public let agent: String?
    public let reason: Reason
    public let errorBytes: Int64?

    public init(agent: String?, reason: Reason, errorBytes: Int64? = nil) {
      self.agent = agent
      self.reason = reason
      self.errorBytes = errorBytes
    }
  }

  public let parts: [Part]
  public let reading: Reading?
  public let owner: Pick?
  public let advisor: Pick?

  public init(parts: [Part], reading: Reading?, owner: Pick?, advisor: Pick?) {
    self.parts = parts
    self.reading = reading
    self.owner = owner
    self.advisor = advisor
  }

  // Keep both sides of the comparison exact. Rounded file sizes can hide the entire error.
  private static func exact(_ value: Int64) -> String {
    "\(value) \(value.magnitude == 1 ? "byte" : "bytes")"
  }

  /// Plain sentences, in order: who took part, what was read afterwards, and the next task.
  public func lines(bytes: (Int64) -> String) -> [String] {
    var lines = parts.map { part -> String in
      switch part.role {
      case .researcher:
        guard let forecast = part.forecastBytes else { return "\(part.agent) investigated without a forecast." }
        return "\(part.agent) predicted \(Self.exact(forecast)) of free space after the move."
      case .reviewer:
        // A requester outside the current citation scope is omitted, even for a real reply.
        let how = part.answered.map { "answered \($0)’s request" } ?? "reviewed the cache"
        let vote = part.vote == "agree" ? "agreed" : part.vote == "disagree" ? "disagreed" : "gave no vote"
        let expected = part.prediction == "moved" ? ", and expected it to move" : ""
        return "\(part.agent) \(how): \(vote)\(expected)."
      }
    }
    if let reading {
      let total = reading.freeBytes.map { "independently measured \(Self.exact($0)) free" }
        ?? "checked the move. Total free space is unknown"
      let sign = reading.changeBytes > 0 ? "+" : ""
      lines.append("\(bytes(reading.movedBytes)) moved to the Trash. \(reading.agent) \(total). "
        + "Change: \(sign)\(Self.exact(reading.changeBytes)). Counted as freed: \(Self.exact(reading.creditedBytes)).")
    } else if !parts.isEmpty {
      lines.append("There’s no reading of a moved folder to show for this offer, so it doesn’t count as experience.")
    }
    if owner?.agent == nil && advisor?.agent == nil {
      lines.append(owner?.reason == .noExperience && advisor?.reason == .noExperience
        ? "The next cache task waits. Neither role has verified experience yet."
        : "The next cache task waits. The lead and advisor haven’t been chosen.")
    } else {
      lines.append(Self.line(owner, task: "leads"))
      lines.append(Self.line(advisor, task: "advises"))
    }
    return lines
  }

  private static func line(_ pick: Pick?, task: String) -> String {
    guard let pick else { return "The next cache task waits: its \(task == "leads" ? "lead" : "advisor") isn’t chosen." }
    switch (pick.reason, pick.agent) {
    case (.forecastCompared, let agent?):
      let off = pick.errorBytes.flatMap { $0 >= 0 ? ", \(exact($0)) off the measured free space" : nil } ?? ""
      return "Next cache task: \(agent) \(task), from its checked forecast\(off)."
    case (.reviewMatched, let agent?):
      return "Next cache task: \(agent) \(task), because its review matched what happened."
    case (.noExperience, _):
      return "Next cache task: no one \(task) yet. No verified experience is available for this role."
    default:
      return "The next cache task waits: an earlier result can’t be confirmed now."
    }
  }
}
