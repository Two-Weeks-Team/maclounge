import Foundation

/// The registered Mac's latest setting and the outcome of this iPhone's own choice.
/// A retry is a single explicit stop. Only a matching receipt settles a sent answer.
public struct PhoneSharingRetry: Equatable {
  public private(set) var current: PhoneSharing?
  private var registration: String?
  private var receipt: SharingReceipt?
  private var revision: UUID?
  /// A Mac can be paused even if this iPhone never sent an answer.
  private var pause: UUID?

  // The normal answer uses the existing receipt protocol. A retry leaves the queue after one reply.
  private enum Phase { case initial, retry, waiting }
  private struct Delivery: Equatable {
    let answer: SharingAnswer
    var phase: Phase
  }
  private struct Issue: Equatable {
    let answer: SharingAnswer
    let refused: Bool
    var ticket = UUID()
  }
  private var delivery: Delivery?
  private var issue: Issue?

  public init() {}

  public var answer: SharingAnswer? { delivery?.answer }
  public var unsaved: Bool { delivery == nil && (issue != nil || pause != nil) }
  public var retryID: UUID? {
    guard unsaved else { return nil }
    return issue?.answer.choice == .decline ? issue?.ticket : pause
  }

  public var problem: String? {
    guard unsaved, let current else { return nil }
    if pause != nil && issue?.answer.choice != .decline {
      return current == .unreadable
        ? "Requests and updates are paused. Your Mac couldn’t confirm the last setting. Save Off or turn receiving on."
        : "Requests and updates are off for now. Your Mac couldn’t save Off. Save it again before quitting your Mac app."
    }
    guard let issue else { return nil }
    if issue.answer.choice == .receive {
      return issue.refused
        ? "Your Mac couldn’t save your choice to receive requests and updates."
        : "Your Mac hasn’t confirmed saving your choice to receive requests and updates."
    }
    let result = issue.refused
      ? "Your Mac couldn’t save your request to stop."
      : "Your Mac hasn’t confirmed saving your request to stop."
    switch current {
    case .decline: return "Requests and updates are off for now. \(result) They may resume when MacLounge restarts on your Mac."
    case .receive: return "Your Mac reports that requests and updates are on. \(result)"
    case .notAsked: return "\(result) Your Mac may ask again."
    case .unreadable: return "\(result) Your Mac couldn’t read the setting."
    }
  }

  public mutating func choose(_ choice: PhoneSharing, registration tag: String) -> Bool {
    guard current != nil, registration == tag, choice.isAnswer, answer?.choice != choice else { return false }
    delivery = Delivery(answer: SharingAnswer(choice: choice, revision: revision), phase: .initial)
    issue = nil
    return true
  }

  public mutating func retryStop(_ id: UUID, registration tag: String) -> Bool {
    guard registration == tag, retryID == id else { return false }
    // Only a missing receipt on the same setting reuses the original answer.
    if let issue, !issue.refused, issue.answer.choice == .decline, issue.answer.revision == revision {
      delivery = Delivery(answer: issue.answer, phase: .retry)
    } else {
      delivery = Delivery(answer: SharingAnswer(choice: .decline, revision: revision), phase: .retry)
    }
    return true
  }

  /// Dismissing Settings cancels its retry, leaving an ordinary choice from the cat alone.
  public mutating func dismiss() {
    if delivery?.phase != .initial { disconnect() }
  }

  public mutating func disconnect() {
    if let delivery, delivery.phase != .retry {
      issue = Issue(answer: delivery.answer, refused: false)
    }
    delivery = nil
    issue?.ticket = UUID()
    if pause != nil { pause = UUID() }
  }

  public mutating func receive(_ setting: PhoneSharing?, receipt reply: SharingReceipt?,
                               registration tag: String, continuous: Bool, revision: UUID? = nil,
                               stopPending: Bool? = nil) {
    if registration != tag || setting == nil { self = Self() }
    guard let setting else { return }
    // A tap applied to the previous setting cannot authorize a retry after the Mac changes it.
    let superseded = self.revision != revision
    let changed = current != setting || receipt != reply || superseded
    let paused = setting == .unreadable || (setting == .decline && stopPending == true)
    if paused {
      if changed || pause == nil { pause = UUID() }
    } else {
      pause = nil
    }
    self.revision = revision
    let stopChanged = answer?.choice == .decline && current != setting
    current = setting
    registration = tag
    receipt = reply

    if let reply, let sent = answer, sent.id == reply.id {
      delivery = nil
      issue = reply.saved ? nil : Issue(answer: sent, refused: true)
    } else if let reply, let old = issue, old.answer.id == reply.id, !old.refused || reply.saved {
      delivery = nil
      issue = reply.saved ? nil : Issue(answer: old.answer, refused: true)
    } else if superseded || !continuous || stopChanged || delivery?.phase == .waiting || (changed && delivery?.phase != .initial) {
      disconnect()
    }
    // A separate save on the Mac can settle Off without making the failed phone write a success.
    // A legacy poll with no persistence information cannot establish this.
    if setting == .decline, stopPending == false, issue?.answer.choice == .decline, issue?.refused == true {
      issue = nil
    }
  }

  public mutating func outbound(registration tag: String) -> SharingAnswer? {
    guard registration == tag else { self = Self(); return nil }
    guard let delivery, delivery.phase != .waiting else { return nil }
    if delivery.phase == .retry { self.delivery?.phase = .waiting }
    return delivery.answer
  }
}
