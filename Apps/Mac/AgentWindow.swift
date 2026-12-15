import MacLoungeHost
import SwiftUI

@MainActor
enum AgentWindow {
    private static var window: NSWindow?

    static func show(_ agent: MacAgent) {
        if window == nil {
            let host = NSHostingController(rootView: LoungePanel(agent: agent))
            let panel = NSWindow(contentViewController: host)
            panel.title = "Mac Agent"
            panel.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            panel.setContentSize(NSSize(width: 560, height: 530))
            panel.isReleasedWhenClosed = false
            panel.center()
            window = panel
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

private struct AgentView: View {
    @ObservedObject var agent: MacAgent
    @State private var prompt = ""
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Mac Agent", systemImage: "sparkles").font(.title2.bold())
                Spacer()
                Toggle("Allow iPhone requests", isOn: $agent.allowPhone).toggleStyle(.switch)
            }
            Text("Codex CLI receives your request. Approve each control action here. iPhone access ends when you quit MacLounge.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if AgentTools.cli == nil {
                Text("Install Codex CLI and run codex login in Terminal.").foregroundStyle(.orange)
            }
            HStack(alignment: .bottom) {
                TextField("Ask about your Mac or describe a task", text: $prompt, axis: .vertical)
                    .lineLimit(2...4).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("agentPrompt")
                Button("Ask Codex") { agent.ask(prompt) }
                    .buttonStyle(.borderedProminent)
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !agent.phase.available)
            }
            if agent.phase == .ready {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Try a request").font(.headline)
                    ForEach(["What is my current output volume?", "Move Safari to the left half of the screen.",
                             "Open a new blank document in TextEdit."], id: \.self) { example in
                        Button(example) { prompt = example }.buttonStyle(.link)
                    }
                }.padding(.top, 8)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(agent.phoneID == nil ? "This Mac" : "Registered iPhone",
                              systemImage: agent.phoneID == nil ? "desktopcomputer" : "iphone")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: agent.question).font(.headline)
                        Text(verbatim: agent.message).accessibilityIdentifier("agentResult")
                        if let plan = agent.proposal {
                            if plan.action == .appleScript {
                                Text("Review the entire AppleScript. It runs with your Mac account’s permissions.")
                                    .foregroundStyle(.orange)
                                Text(verbatim: plan.script).font(.system(.body, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                            } else {
                                Label("\(plan.app) · \(plan.action.rawValue)", systemImage: "macwindow")
                            }
                        }
                    }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    if agent.phase == .thinking || agent.phase == .running { ProgressView().controlSize(.small) }
                    Spacer()
                    if agent.phase.available {
                        Button("Clear") { prompt = ""; agent.clear() }
                    } else {
                        Button("Cancel") { agent.cancel() }.keyboardShortcut(.cancelAction)
                        if agent.proposal != nil {
                            Button(agent.phoneID == nil ? "Run on Mac" : "Run & Share Result") { agent.run() }
                                .accessibilityIdentifier("runAgent")
                        }
                    }
                }
            }
            Divider()
            HStack {
                Label(trusted ? "Accessibility allowed" : "Window control needs Accessibility",
                      systemImage: trusted ? "checkmark.circle" : "lock")
                Spacer()
                Button("Accessibility Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }.font(.callout).foregroundStyle(.secondary)
        }
        .padding(22).frame(minWidth: 500, minHeight: 460)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = AXIsProcessTrusted()
        }
    }
}
