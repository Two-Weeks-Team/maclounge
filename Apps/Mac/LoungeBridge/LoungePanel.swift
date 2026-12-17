import MacLoungeHost
import MacLoungeKit
import SwiftUI
import WebKit

struct LoungePanel: View {
  @ObservedObject var client = BridgeClient.shared
  @ObservedObject var collector = BridgeClient.shared.collector
  @State var share = ""
  @State private var trusted = AXIsProcessTrusted()
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label("라운지", systemImage: "cat").font(.title.bold())
        Text(client.connected ? client.state : "연결 대기 중").foregroundStyle(.secondary)
        Spacer()
        Button("단톡방") { RoomWindow.show() }
        Button("흐름") { FlowWindow.show() }
      }
      Toggle("등록한 iPhone에 카드와 승인 요청 보내기", isOn: $client.shareWithPhone)
      if trusted {
        // The switch shows what the collector does, so a permission revoked while it ran shows as off.
        Toggle(
          "허용 앱의 문서 체류 시간 수집",
          isOn: Binding(get: { collector.collecting }, set: { collector.enable($0) }))
        AXAppList(collector: collector, on: collector.collecting)
      } else {
        Button("손쉬운 사용 권한 요청…") {
          let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
          trusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        Text("권한을 허용한 뒤 수집을 별도로 켜세요.").foregroundStyle(.secondary)
      }
      HStack {
        TextField("주소 또는 텍스트", text: $share)
        Button("라운지에 보내기") {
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
          Button("다시 보내기") { client.sendRefusedAgain() }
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
        TextField("거절 사유 (선택)", text: $reason)
        HStack {
          Button("거절") { client.decide(card, "reject", reason: reason) }
          if card.kind == "proposal" {
            Button("비교 보기") { FlowWindow.show(card.fields["canvas_path"] ?? "/canvas/") }
          }
          Spacer()
          if fields.isEmpty {
            Button("승인") { client.decide(card, "approve") }.buttonStyle(.borderedProminent)
          } else {
            Button("수정 후 다시 검토") {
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
              Button("되돌리기 · \(Int(ceil(end.timeIntervalSince(time.date))))초") {
                client.decide(card, "cancel")
              }
              if card.wording != nil, !edits.changes(in: card).isEmpty {
                Button("문구 수정 · 원래 예약 취소 후 새로 승인 받기") { client.amend(card, edits.changes(in: card)) }
                  .accessibilityIdentifier("loungeAmend")
              }
            }
          }
        }
      } else if let people = card.candidates {
        // Who the drafted reply is for. Picking one asks for approval of that reply; nothing is sent yet.
        ForEach(Array(people.enumerated()), id: \.offset) { pick, person in
          Button("\(person)에게 보내도록 승인 요청") { client.choose(card, pick) }
            .accessibilityIdentifier("loungeRecipient\(pick)")
        }
        // Stops this reply: the card closes and a later pick asks for nothing. It also tells the lounge such
        // proposals were not wanted.
        Button("이 회신은 보내지 않기") { client.send("correct", ["verdict_id": card.id, "decision": "silent"]) }
          .accessibilityIdentifier("loungeRecipientNone")
      } else {
        Button("이건 아니에요") { client.send("correct", ["verdict_id": card.id, "decision": "silent"]) }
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
      panel.title = "라운지"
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
    window.title = "라운지 흐름"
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
        Text("AGENTS.md의 '# 허용 앱'에 적은 앱만 읽어요. 아직 적은 앱이 없어요.").foregroundStyle(.secondary)
      }
      ForEach(collector.statuses) { app in
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: app.name + " · " + app.summary)
          if !app.reason.isEmpty { Text(verbatim: app.reason).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
      }
      Text("화면 내용·음성·일정은 이 수집에 포함되지 않고, 각각 따로 동의해야 해요.").font(.caption).foregroundStyle(.secondary)
    }
    .onAppear { collector.refreshStatuses() }
  }
}
