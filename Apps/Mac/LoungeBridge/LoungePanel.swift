import MacLoungeHost
import MacLoungeKit
import SwiftUI
import WebKit

struct LoungePanel: View {
  @ObservedObject var client = BridgeClient.shared
  @ObservedObject var collector = BridgeClient.shared.collector
  @ObservedObject var sharing = PhoneSharingChoice.shared
  @AccessibilityFocusState(for: .voiceOver) private var sharingProblemFocused: Bool
  @State var share = ""
  @State private var trusted = AXIsProcessTrusted()
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label("Lounge", systemImage: "cat").font(.title.bold())
        Text(client.connected ? client.state : "Waiting for connection").foregroundStyle(.secondary)
        Spacer()
        Button("Group Chat") { RoomWindow.show() }
        Button("Workflow") { FlowWindow.show() }
      }
      PracticeRoomButton(.mac)
      Toggle("Send requests and updates to the paired iPhone",
             isOn: Binding(get: { sharing.value.sends }, set: { sharing.choose($0 ? .receive : .decline) }))
        .help("Sending a request doesn’t approve it.")
        .accessibilityHint("Sending a request doesn’t approve it.")
      if let problem = sharing.problem {
        VStack(alignment: .leading, spacing: 6) {
          Text(problem).fixedSize(horizontal: false, vertical: true)
            .accessibilityFocused($sharingProblemFocused)
            .accessibilityIdentifier("sharing-unsaved")
          if let id = sharing.stopRetryID {
            Button("Save the Off Setting") { sharing.retryStop(id) }
              .accessibilityLabel("Save the off setting for requests and updates")
              .accessibilityIdentifier("sharing-retry-stop")
              .accessibilityHint("Tries to save the stop without turning requests back on.")
          }
        }
        .onAppear { sharingProblemFocused = true }
        .onChange(of: sharing.stopRetryID) { _, _ in sharingProblemFocused = true }
      }
      if trusted {
        // The switch shows what the collector does, so a permission revoked while it ran shows as off.
        Toggle(
          "Track time spent on documents in allowed apps",
          isOn: Binding(get: { collector.collecting }, set: { collector.enable($0) }))
        AXAppList(collector: collector, on: collector.collecting)
      } else {
        Button("Request Accessibility Access…") {
          let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
          trusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        Text("After granting access, turn on tracking here.").foregroundStyle(.secondary)
      }
      HStack {
        TextField("URL or text", text: $share)
        Button("Send to Lounge") {
          client.send(
            "event",
            [
              "source": "mac", "kind": "user_share", "subject": String(share.prefix(100)),
              "payload": ["text": share],
            ])
          share = ""
        }.disabled(share.isEmpty)
      }
      if !client.error.isEmpty { Text(client.error).foregroundStyle(.red) }
      ForEach(client.accessLines, id: \.self) { message in
        Text(message).font(.caption).foregroundStyle(.secondary)
      }
      if let notice = client.refusals.notice {
        HStack(alignment: .firstTextBaseline) {
          Label(notice, systemImage: "exclamationmark.triangle")
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("loungeRefusedNotice")
          Button("Retry") { client.sendRefusedAgain() }
            .accessibilityIdentifier("loungeRefusedRetry")
        }
      }
      ScrollView {
        LazyVStack(alignment: .leading) {
          // Each card keeps its own view state: what was typed on one card never shows on another.
          ForEach(client.cards.reversed()) { card in ApprovalView(card: card).id(LoungeEdits.key(card)) }
        }
      }
    }.padding(22).frame(minWidth: 510, minHeight: 435)
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        trusted = AXIsProcessTrusted()
        if !trusted, collector.collecting {
          client.collector.enable(false)
        }
        client.collector.refreshStatuses()
      }
  }
}

struct ApprovalView: View {
  let card: LoungeCard
  @ObservedObject var client = BridgeClient.shared
  @State var fields = [String: String]()
  @State var edits = LoungeEdits()
  @State var reason = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(verbatim: card.title).font(.headline)
      ForEach(LoungeLabels.sorted(card.fields.keys), id: \.self) { key in
        // The Mac's own actions and storage actions are approved as shown or refused, never rewritten.
        if card.kind == "approval_request" && key != "expires_at" && card.title != "run_mac_action"
          && card.title != "storage_action"
        {
          TextField(
            LoungeLabels.name(key),
            text: Binding(
              get: { fields[key] ?? card.fields[key] ?? "" }, set: { fields[key] = $0 }),
            axis: .vertical
          ).textFieldStyle(.roundedBorder)
        } else {
          let value = card.fields[key] ?? ""
          Text(verbatim: LoungeLabels.name(key) + " · "
            + (card.title == "storage_action" && key == "kind" ? StorageCleanup.describe(value) : value))
        }
      }
      if card.kind == "approval_request" || card.kind == "proposal" {
        TextField("Reason for rejecting (optional)", text: $reason)
        HStack {
          Button("Reject") { client.decide(card, "reject", reason: reason) }
          if card.kind == "proposal" {
            Button("Compare") { FlowWindow.show(card.fields["canvas_path"] ?? "/canvas/") }
          }
          Spacer()
          if fields.isEmpty {
            Button("Approve") { client.decide(card, "approve") }.buttonStyle(.borderedProminent)
          } else {
            Button("Edit and Review Again") {
              var edited = card.fields.merging(fields) { _, b in b }
              edited["expires_at"] = nil
              client.decide(card, "edit", edited: edited)
            }
          }
        }
      } else if card.kind == "receipt" {
        if let wording = card.wording {
          // The approved wording, still changeable while the run waits. A change cancels the run and asks again.
          ForEach(LoungeLabels.sorted(wording.keys.filter { $0 != "to" }), id: \.self) { key in
            TextField(
              LoungeLabels.name(key), text: Binding(get: { edits.value(key, in: card) }, set: { edits.set($0, key, in: card) }),
              axis: .vertical
            ).textFieldStyle(.roundedBorder).accessibilityIdentifier("loungeWording-\(key)")
          }
        }
        TimelineView(.periodic(from: .now, by: 1)) { time in
          let formatter = ISO8601DateFormatter()
          let _ = formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
          if let end = formatter.date(from: card.fields["undo_until"] ?? ""), end > time.date {
            HStack {
              Button("Undo · \(Int(ceil(end.timeIntervalSince(time.date))))s") {
                client.decide(card, "cancel")
              }
              if card.wording != nil, !edits.changes(in: card).isEmpty {
                Button("Cancel Scheduled Action and Review Edits") { client.amend(card, edits.changes(in: card)) }
                  .accessibilityIdentifier("loungeAmend")
              }
            }
          }
        }
      } else if let people = card.candidates {
        // Who the drafted reply is for. Picking one asks for approval of that reply; nothing is sent yet.
        ForEach(Array(people.enumerated()), id: \.offset) { pick, person in
          Button("Request approval to send to \(person)") { client.choose(card, pick) }
            .accessibilityIdentifier("loungeRecipient\(pick)")
        }
        // Stops this reply: the card closes and a later pick asks for nothing. It also tells the lounge such
        // proposals were not wanted.
        Button("Do Not Send This Reply") { client.send("correct", ["verdict_id": card.id, "decision": "silent"]) }
          .accessibilityIdentifier("loungeRecipientNone")
      } else {
        Button("Dismiss") { client.send("correct", ["verdict_id": card.id, "decision": "silent"]) }
      }
    }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(
      .quaternary, in: RoundedRectangle(cornerRadius: 12))
  }
}

@MainActor enum LoungeWindow {
  private static var window: NSWindow?

  static func show() {
    if window == nil {
      let panel = NSWindow(contentViewController: NSHostingController(rootView: LoungePanel()))
      panel.title = "Lounge"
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

@MainActor enum FlowWindow {
  private static var panel: NSWindow?
  static func show(_ path: String = "/canvas/") {
    guard path.hasPrefix("/canvas/"), let url = URL(string: "http://127.0.0.1:7788" + path),
      let token = try? String(
        contentsOf: BridgeClient.home.appending(path: "token"), encoding: .utf8)
    else { return }
    let web = WKWebView()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1080, height: 750),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Lounge Workflow"
    window.contentView = web
    window.center()
    window.makeKeyAndOrderFront(nil)
    panel = window
    var request = URLRequest(url: url)
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    web.load(request)
  }
}

/// The apps the user allowed in AGENTS.md, each with how the lounge reads it or why it does not.
struct AXAppList: View {
  @ObservedObject var collector: AXCollector
  let on: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let reason = collector.stopReason, on || reason == AXSupport.Stop.revoked.reason {
        Label(reason, systemImage: "pause.circle").foregroundStyle(.orange)
      }
      if collector.statuses.isEmpty {
        Text("List apps under '# Allowed Apps' in AGENTS.md to enable tracking. The list is empty.").foregroundStyle(.secondary)
      }
      ForEach(collector.statuses) { app in
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: app.name + " · " + app.summary)
          if !app.reason.isEmpty { Text(verbatim: app.reason).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
      }
      Text("Screen content, audio and calendar access each require separate permission.").font(.caption).foregroundStyle(.secondary)
    }
    .onAppear { collector.refreshStatuses() }
  }
}
