import AppKit
import MacLoungeKit
import SwiftUI

/// The lounge's rooms on the Mac: lines, each task's state with the step the user can take, and a place to write.
struct RoomView: View {
  @ObservedObject var client = BridgeClient.shared
  @State private var selected: String?
  @State private var text = ""
  @State private var goal: String?
  @State private var chosenRevision: Int?
  @State private var changed: String?
  @State private var apps: Set<String> = []
  @State private var team = false
  @State private var answers: [String: String] = [:]

  private static let apps: [(key: String, name: String)] = [
    ("chatgpt", "ChatGPT"), ("claude", "Claude"), ("muse", "Muse"),
  ]
  private var room: RoomOutbox.Room? { client.rooms.first { $0.id == selected } ?? client.rooms.first }

  var body: some View {
    VStack(spacing: 0) {
      if let team = client.team, team.isCurrent() {
        TeamDocumentSummary(card: team.card).padding(12)
        Divider()
      }
      roomContent
    }
    .frame(minWidth: 720, minHeight: 520)
  }

  private var roomContent: some View {
    HStack(alignment: .top, spacing: 0) {
      List(client.rooms, selection: $selected) { room in
        Text(verbatim: room.name).tag(room.id)
      }
      .frame(width: 170)
      Divider()
      if let room {
        detail(room).padding(16)
      } else {
        Text("No rooms yet. Run 'lounge room new <name>' to add a room here and on iPhone.")
          .foregroundStyle(.secondary).padding(16)
        Spacer()
      }
    }
    .onChange(of: room?.id) { _, _ in
      pick(room?.info?.preselected)
    }
    .onChange(of: goal) { _, key in
      if key != nil { chosenRevision = room?.info?.goals.first { $0.key == key }?.revision }
    }
    .onChange(of: room?.info) { _, info in
      // The promise changed while the user was writing: nothing goes out on the old reading.
      guard let goal, let chosenRevision else { return }
      let now = info?.goals.first { $0.key == goal }
      guard now?.revision != chosenRevision else { return }
      self.goal = nil
      self.chosenRevision = nil
      changed = "The selected commitment changed from version \(chosenRevision) to \(now?.revision.map(String.init) ?? "removed"). Review the conversation and select it again."
    }
    .onAppear { pick(room?.info?.preselected) }
  }

  @ViewBuilder private func detail(_ room: RoomOutbox.Room) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(verbatim: room.name).font(.title2.bold())
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(room.lines) { line in
            VStack(alignment: .leading, spacing: 2) {
              HStack {
                Text(verbatim: line.displayAuthor).bold()
                if !line.displayLabel.isEmpty { Text(verbatim: line.displayLabel).font(.caption).foregroundStyle(.secondary) }
              }
              Text(verbatim: line.text).textSelection(.enabled)
            }
          }
        }
      }
      if let tasks = room.info?.tasks, !tasks.isEmpty {
        GroupBox("Tasks") {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(tasks) { task in row(task) }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      if let copied = client.copiedHandoff {
        Text("Handoff copied. Paste it into the app, then paste the reply below.")
          .font(.footnote).foregroundStyle(.secondary).help(copied)
      }
      GroupBox("Send") {
        VStack(alignment: .leading, spacing: 8) {
          Picker("Commitment", selection: $goal) {
            Text("Select").tag(String?.none)
            ForEach(room.info?.goals ?? []) { item in
              Text(verbatim: item.title + (item.revision.map { " · Version \($0)" } ?? "") + (item.followed ? "" : " · Link now"))
                .tag(Optional(item.key))
            }
          }
          HStack {
            ForEach(Self.apps, id: \.key) { app in
              Toggle(
                app.name,
                isOn: Binding(
                  get: { apps.contains(app.key) },
                  set: { on in
                    if on { apps.insert(app.key) } else { apps.remove(app.key) }
                  }))
            }
            Toggle("Entire team", isOn: $team)
          }
          HStack {
            TextField("Message", text: $text, axis: .vertical).lineLimit(1...4)
            Button("Send") {
              guard let address = room.info?.address(goal, mentions: apps.sorted(), team: team),
                address.revision == chosenRevision
              else { return }
              client.write(text, in: room.id, to: address)
              text = ""
              changed = nil
            }
            .disabled(goal == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
          if let changed { Text(verbatim: changed).foregroundStyle(.orange) }
          Text(
            goal == nil
              ? "Select a commitment before sending."
              : "If you leave the selection blank, ChatGPT goes first. Each external action needs your approval."
          ).font(.footnote).foregroundStyle(.secondary)
        }
      }
    }
  }

  private func pick(_ key: String?) {
    goal = key
    chosenRevision = room?.info?.goals.first { $0.key == key }?.revision
  }

  @ViewBuilder private func row(_ task: RoomInfo.Task) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: "\(task.app) · \(task.displayState)").bold()
      Text(verbatim: "\(task.goal) · Version \(task.revision)").foregroundStyle(.secondary)
      switch task.displayNext {
      case "Copy Handoff":
        Button("Copy Handoff") { client.copyHandoff(task.id) }
      case "Paste Reply or Stop":
        HStack {
          TextField(
            "Reply",
            text: Binding(get: { answers[task.id] ?? "" }, set: { answers[task.id] = $0 }),
            axis: .vertical
          ).lineLimit(1...4)
          Button("Paste Reply") {
            client.paste(answers[task.id] ?? "", for: task.id)
            answers[task.id] = nil
          }.disabled((answers[task.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          Button("Stop", role: .destructive) { client.stop(task.id) }
        }
      case "":
        EmptyView()
      default:
        Text(verbatim: "Next: " + task.displayNext).font(.footnote)
      }
    }
  }
}

struct TeamDocumentSummary: View {
  let card: LoungeCard

  var body: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 8) {
        Text(verbatim: card.title).font(.headline)
        ForEach(LoungeLabels.sorted(card.fields.keys), id: \.self) { key in
          LabeledContent(key) {
            Text(verbatim: card.fields[key] ?? "").textSelection(.enabled)
          }
        }
      }
      .padding(8)
    } label: {
      Label("Shared document", systemImage: "doc.text")
    }
    .accessibilityIdentifier("team-receipt")
  }
}

/// A local draft stays on this card. There is no bridge or decision handler here.
struct TeamPromptCard: View {
  let current: TeamPrompt
  @State private var displayed: TeamPrompt
  @State private var draft = ""
  @State private var editing = false

  init(_ prompt: TeamPrompt) {
    current = prompt
    _displayed = State(initialValue: prompt)
  }

  var body: some View {
    let state = displayed.viewState(current: current)
    GroupBox {
      VStack(alignment: .leading, spacing: 12) {
        Text(verbatim: state.targetLabel).font(.title2.bold())
          .accessibilityAddTraits(.isHeader)
        Text(verbatim: state.status).foregroundStyle(.secondary)
        if !state.change.isEmpty {
          Text(verbatim: "Proposed change · " + state.change)
        }
        Text(verbatim: state.restriction).font(.callout)
        if let question = state.question {
          Text(verbatim: question).bold()
        }
        if editing && state.canEdit {
          TextField("Local draft", text: $draft, axis: .vertical)
          Button("Discard edits") {
            draft = ""
            editing = false
          }
        }
        HStack {
          Button("Edit draft") {
            draft = state.change
            editing = true
          }.disabled(!state.canEdit || editing)
          Button("Approve") {}.disabled(!state.canApprove)
          if displayed != current {
            Button("Show latest request") { displayed = current }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(12)
      .fixedSize(horizontal: false, vertical: true)
    }
    .onChange(of: current) { _, _ in
      draft = ""
      editing = false
    }
  }
}

#if DEBUG
/// Step through synthetic snapshots in one window without starting the room client.
struct TeamPreview: View {
  let snapshots: [TeamPrompt]
  @State private var index = 0

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if snapshots.indices.contains(index) {
          TeamPromptCard(snapshots[index])
          if index + 1 < snapshots.count {
            Button("Load next update") { index += 1 }
          }
        } else {
          Text("Invalid request preview.")
        }
      }.padding()
    }
  }
}
#endif

@MainActor enum RoomWindow {
  private static var window: NSWindow?
  static func show() {
    if let window {
      window.makeKeyAndOrderFront(nil)
      return
    }
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Lounge Group Chat"
    #if DEBUG
    // A synthetic preview replaces the room UI so it cannot post to a live room.
    if let json = ProcessInfo.processInfo.environment["MACLOUNGE_HANDOFF_PREVIEW"] {
      window.title = "Handoff preview"
      // Hosting a scroll view can shrink the window to its empty fitting size.
      let contentSize = window.contentLayoutRect.size
      window.contentViewController = NSHostingController(rootView: ScrollView { HandoffPreview(json: json) })
      window.setContentSize(contentSize)
    } else if let json = ProcessInfo.processInfo.environment["MACLOUNGE_CASE_PREVIEW"] {
      window.title = "Shared evidence preview"
      window.contentViewController = NSHostingController(rootView: ScrollView { CasePreview(json: json) })
    } else if let json = ProcessInfo.processInfo.environment["MACLOUNGE_TEAM_PREVIEW"] {
      window.title = "Team request preview"
      let snapshots = try? JSONDecoder().decode([TeamPrompt].self, from: Data(json.utf8))
      window.contentViewController = NSHostingController(rootView: TeamPreview(snapshots: snapshots ?? []))
    } else {
      window.contentViewController = NSHostingController(rootView: RoomView())
    }
    #else
    window.contentViewController = NSHostingController(rootView: RoomView())
    #endif
    window.center()
    window.makeKeyAndOrderFront(nil)
    Self.window = window
  }
}
