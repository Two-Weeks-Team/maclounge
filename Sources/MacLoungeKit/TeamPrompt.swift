import Foundation

/// A read-only snapshot of one room's intent and the proposed change.
public struct TeamPrompt: Codable, Equatable, Sendable {
  public struct Preview: Codable, Equatable, Sendable {
    public struct Intent: Codable, Equatable, Sendable {
      public let kind: String
      public let requestID: String?
      public let nextAction: String
      enum CodingKeys: String, CodingKey {
        case kind, requestID = "request_id", nextAction = "next_action"
      }
    }

    public let room: String
    public let sender: String
    public let role: String?
    public let caseID: String
    public let revision: Int
    public let pendingIDs: [String]
    public let intent: Intent
    enum CodingKeys: String, CodingKey {
      case room, sender, role, revision, intent, caseID = "case_id", pendingIDs = "pending_ids"
    }
  }

  public let preview: Preview
  public let target: String
  public let change: String

  public struct ViewState: Equatable, Sendable {
    public let targetLabel: String
    public let change: String
    public let restriction: String
    public let question: String?
    public let status: String
    public let canEdit: Bool
    public let canApprove = false
  }

  public func viewState(current: TeamPrompt) -> ViewState {
    let restriction = "Preview only. No approval, file changes or messages."
    guard self == current, preview.revision > 0,
      [preview.room, preview.sender, preview.caseID, target, change].allSatisfy({
        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      })
    else {
      return ViewState(
        targetLabel: "Request unavailable", change: "", restriction: restriction,
        question: nil, status: "Check the latest request before editing.", canEdit: false)
    }

    let intent = preview.intent
    // AC02 roles allow proposals only from these two roles. A review
    // remains readable when proposal access is missing.
    let canPropose = preview.role == "researcher" || preview.role == "reviewer"
    let matches = intent.requestID.map {
      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && preview.pendingIDs == [$0]
    } ?? false
    let status: String
    var question: String?
    var canEdit = false
    switch (intent.kind, intent.nextAction) {
    case (_, "answer"):
      status = "Answer only"
    case ("approval", "review") where matches, ("agreement", "review") where matches:
      status = "Ready for review"
      canEdit = canPropose
    case ("instruction", "propose") where intent.requestID == nil,
      ("delegation", "propose") where matches:
      status = "Draft proposal"
      canEdit = canPropose
    case ("cancel", "cancel") where matches:
      status = "Cancellation requested"
    case ("defer", "defer") where matches:
      status = "Deferral requested"
    default:
      status = "Select a request"
      question = "Which request do you mean?"
    }
    return ViewState(
      targetLabel: "\(target), Version \(preview.revision)", change: change,
      restriction: restriction, question: question, status: status, canEdit: canEdit)
  }
}
