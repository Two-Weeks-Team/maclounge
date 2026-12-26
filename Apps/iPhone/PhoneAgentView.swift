import MacLoungeKit
import SwiftUI

struct PhoneAgentView: View {
    @ObservedObject var link: PhoneLink
    @State private var prompt = ""
    @FocusState private var typing: Bool
    @State private var edits = LoungeEdits()

    var body: some View {
        Form {
            if let card = link.loungeCard, link.status == .live {
                Section("Lounge · " + card.title) {
                    ForEach(LoungeLabels.sorted(card.fields.keys), id: \.self) { key in
                        Text(verbatim: LoungeLabels.name(key) + " · " + (card.fields[key] ?? ""))
                    }
                    if card.phoneChoices.contains("approve") {
                        Button("Approve") { link.loungeReply = LoungeReply(card: card, choice: "approve") }
                            .accessibilityIdentifier("lounge-approve")
                    }
                    if card.phoneChoices.contains("reject") {
                        Button("Reject", role: .destructive) { link.loungeReply = LoungeReply(card: card, choice: "reject") }
                            .accessibilityIdentifier("lounge-reject")
                    }
                    if card.phoneChoices.contains("amend"), let wording = card.wording {
                        // The approved wording, changeable while the run waits: a change cancels it and asks again.
                        // Edits belong to this card only; another receipt starts from its own wording.
                        ForEach(LoungeLabels.sorted(wording.keys.filter { $0 != "to" }), id: \.self) { key in
                            TextField(LoungeLabels.name(key), text: Binding(get: { edits.value(key, in: card) },
                                                                            set: { edits.set($0, key, in: card) }),
                                      axis: .vertical)
                                .accessibilityIdentifier("lounge-wording-\(key)")
                        }
                        let changes = edits.changes(in: card)
                        if !changes.isEmpty {
                            Button("Cancel Scheduled Action and Review Edits") {
                                link.loungeReply = LoungeReply(card: card, choice: "amend", edited: changes)
                            }
                            .accessibilityIdentifier("lounge-amend")
                        }
                    }
                    if card.phoneChoices.contains("cancel") {
                        Button("Undo") { link.loungeReply = LoungeReply(card: card, choice: "cancel") }
                            .accessibilityIdentifier("lounge-cancel")
                    }
                    if card.phoneChoices.contains("choose"), let people = card.candidates {
                        // Who the drafted reply is for: only the place in this list goes to the Mac.
                        ForEach(Array(people.enumerated()), id: \.offset) { pick, person in
                            Button("Request approval to send to \(person)") {
                                link.loungeReply = LoungeReply(card: card, choice: "choose", pick: pick)
                            }
                            .accessibilityIdentifier("lounge-recipient-\(pick)")
                        }
                    }
                    if card.kind == "proposal" {
                        Text("Compare workflow changes on your Mac before deciding.").foregroundStyle(.secondary)
                    }
                }.disabled(link.loungeReply != nil)
                .onChange(of: LoungeEdits.key(card)) { _, _ in edits.keep(only: [card]) }
            }
            if link.status == .live, !link.loungeAccess.isEmpty {
                Section("Lounge · Unavailable Sources") {
                    // The same words can come for two items; each line is its own row.
                    ForEach(Array(link.loungeAccess.enumerated()), id: \.offset) { Text(verbatim: $0.element).foregroundStyle(.secondary) }
                }
                .accessibilityIdentifier("loungeAccess")
            }
            RoomsSection(link: link)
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
                    if link.loungeCard == nil {
                        // A Mac that keeps the choice takes it from this iPhone's Settings; an earlier one only has
                        // its own switch.
                        Text(link.macSharing == nil
                             ? "Requests and updates from your Mac appear here once you turn on sending to this iPhone in Lounge on your Mac."
                             : "Requests and updates from your Mac appear here once you turn on Requests in Settings.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
