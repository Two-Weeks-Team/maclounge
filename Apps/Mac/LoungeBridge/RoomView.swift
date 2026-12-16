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
    HStack(alignment: .top, spacing: 0) {
      List(client.rooms, selection: $selected) { room in
        Text(verbatim: room.name).tag(room.id)
      }
      .frame(width: 170)
      Divider()
      if let room {
        detail(room).padding(16)
      } else {
        Text("방이 없어요. `lounge room new <이름>`으로 만들면 여기와 iPhone에 보여요.")
          .foregroundStyle(.secondary).padding(16)
        Spacer()
      }
    }
    .frame(minWidth: 720, minHeight: 520)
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
      changed = "고른 약속이 판본 \(chosenRevision)에서 \(now?.revision.map(String.init) ?? "목록 밖")로 바뀌었어요. 대화에서 바뀐 내용을 확인하고 다시 골라 주세요."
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
                Text(verbatim: line.author).bold()
                if !line.label.isEmpty { Text(verbatim: line.label).font(.caption).foregroundStyle(.secondary) }
              }
              Text(verbatim: line.text).textSelection(.enabled)
            }
          }
        }
      }
      if let tasks = room.info?.tasks, !tasks.isEmpty {
        GroupBox("과제") {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(tasks) { task in row(task) }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      if let copied = client.copiedHandoff {
        Text("전달문을 클립보드에 복사했어요. 앱에 붙여 넣고, 받은 답은 아래에 붙여 넣으세요.")
          .font(.footnote).foregroundStyle(.secondary).help(copied)
      }
      GroupBox("보내기") {
        VStack(alignment: .leading, spacing: 8) {
          Picker("약속", selection: $goal) {
            Text("고르기").tag(String?.none)
            ForEach(room.info?.goals ?? []) { item in
              Text(verbatim: item.title + (item.revision.map { " · 판본 \($0)" } ?? "") + (item.followed ? "" : " · 새로 연결"))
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
            Toggle("팀 전체", isOn: $team)
          }
          HStack {
            TextField("메시지", text: $text, axis: .vertical).lineLimit(1...4)
            Button("보내기") {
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
              ? "어느 약속에 대한 요청인지 고르면 보낼 수 있어요."
              : "아무도 고르지 않으면 ChatGPT가 먼저 받아요. 앱 밖으로 보내는 일은 하나씩 승인해야 해요."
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
      Text(verbatim: "\(task.app) · \(task.state)").bold()
      Text(verbatim: "\(task.goal) · 판본 \(task.revision)").foregroundStyle(.secondary)
      switch task.next {
      case "전달문 복사":
        Button("전달문 복사") { client.copyHandoff(task.id) }
      case "답 붙여넣기 또는 중단":
        HStack {
          TextField(
            "받은 답",
            text: Binding(get: { answers[task.id] ?? "" }, set: { answers[task.id] = $0 }),
            axis: .vertical
          ).lineLimit(1...4)
          Button("답 붙여넣기") {
            client.paste(answers[task.id] ?? "", for: task.id)
            answers[task.id] = nil
          }.disabled((answers[task.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          Button("중단", role: .destructive) { client.stop(task.id) }
        }
      case "":
        EmptyView()
      default:
        Text(verbatim: "다음: " + task.next).font(.footnote)
      }
    }
  }
}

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
    window.title = "라운지 단톡방"
    window.contentViewController = NSHostingController(rootView: RoomView())
    window.center()
    window.makeKeyAndOrderFront(nil)
    Self.window = window
  }
}
