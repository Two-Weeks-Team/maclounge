import MacLoungeKit
import SwiftUI

struct PhoneAgentView: View {
    @ObservedObject var link: PhoneLink
    @State private var prompt = ""
    @FocusState private var typing: Bool

    var body: some View {
        Form {
            if let card = link.loungeCard, link.status == .live {
                Section("라운지 · " + card.title) {
                    ForEach(card.fields.keys.sorted(), id: \.self) { key in
                        Text(verbatim: key + " · " + (card.fields[key] ?? ""))
                    }
                    if ["approval_request","proposal"].contains(card.kind) {
                        Button("승인") { link.loungeReply = LoungeReply(card: card, choice: "approve") }
                        Button("거절", role: .destructive) { link.loungeReply = LoungeReply(card: card, choice: "reject") }
                    } else if card.kind == "receipt" {
                        Button("되돌리기") { link.loungeReply = LoungeReply(card: card, choice: "cancel") }
                    }
                }.disabled(link.loungeReply != nil)
            }
            if link.status != .live {
                Label("Reconnect to your Mac to ask a question.", systemImage: "cable.connector")
            } else if let update = link.agent {
                Section {
                    TextField("What should your Mac do?", text: $prompt, axis: .vertical)
                        .focused($typing)
                        .lineLimit(3...8).accessibilityIdentifier("agentPrompt")
                    if prompt.utf8.count > AgentRequest.limit { Text("Shorten this request.").foregroundStyle(.orange) }
                    Button("Ask Codex", systemImage: "sparkles") {
                        typing = false
                        link.askAgent(prompt)
                    }
                        .disabled(!update.phase.available || link.pendingAgent != nil ||
                                  prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  prompt.utf8.count > AgentRequest.limit)
                } footer: {
                    Text("Your Mac sends this request to Codex. Review actions on your Mac before they run.")
                }
                Section {
                    if link.pendingAgent != nil {
                        ProgressView("Sending to Mac…")
                    } else {
                        switch update.phase {
                        case .busy: Text("Mac Agent is busy. Try again shortly.")
                        case .ready: Text("Try “What’s my Mac’s output volume?”")
                        case .thinking: ProgressView("Asking Codex…")
                        case .running: ProgressView("Running on Mac…")
                        case .review, .done, .failed:
                            if update.phase == .review {
                                Label("Review in Mac Agent on your Mac", systemImage: "desktopcomputer")
                            }
                            Text(verbatim: update.text).textSelection(.enabled).accessibilityIdentifier("agentResult")
                        }
                    }
                }
            } else {
                Section("Connect Mac Agent") {
                    Text("Open Mac Agent in MacLounge on your Mac and turn on Allow iPhone requests.")
                    Text("Both devices need a version with Mac Agent.").foregroundStyle(.secondary)
                }
            }
        }
    }
}
