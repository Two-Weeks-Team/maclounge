import MacLoungeKit
import SwiftUI

/// The rooms the Mac shares, under the lounge card. Each opens to its lines, its tasks and a place to write.
struct RoomsSection: View {
    @ObservedObject var link: PhoneLink

    var body: some View {
        if link.status == .live, !link.rooms.rooms.isEmpty {
            Section("단톡방") {
                ForEach(link.rooms.rooms) { room in
                    NavigationLink {
                        RoomScreen(link: link, roomID: room.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: room.name)
                            if let last = room.lines.last {
                                Text(verbatim: last.author + ": " + last.text).lineLimit(1).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("room")
                }
            }
        }
    }
}

struct RoomScreen: View {
    @ObservedObject var link: PhoneLink
    let roomID: String
    @State private var text = ""
    @State private var goal: String?
    /// The revision of the chosen promise when the user chose it.
    @State private var chosenRevision: Int?
    @State private var changed: String?
    @State private var apps: Set<String> = []
    @State private var team = false
    @FocusState private var typing: Bool

    private var room: RoomInbox.Room? { link.rooms.rooms.first { $0.id == roomID } }

    var body: some View {
        Form {
            if let room {
                Section("대화") {
                    if room.lines.isEmpty { Text("아직 메시지가 없어요.").foregroundStyle(.secondary) }
                    ForEach(room.lines) { line in RoomLineRow(line: line) }
                }
                if let tasks = room.info?.tasks, !tasks.isEmpty {
                    Section {
                        ForEach(tasks) { task in RoomTaskRow(task: task, onPhone: true) }
                    } header: {
                        Text("과제")
                    } footer: {
                        Text("전달문 복사, 답 붙여넣기와 중단은 Mac의 라운지 단톡방에서 해요.")
                    }
                }
                Section {
                    ForEach(room.info?.goals ?? []) { item in
                        Button {
                            choose(item)
                        } label: {
                            Label {
                                Text(verbatim: RoomGoalTitle.text(item))
                            } icon: {
                                Image(systemName: goal == item.key ? "checkmark.circle.fill" : "circle")
                            }
                        }
                        .accessibilityAddTraits(goal == item.key ? .isSelected : [])
                        .accessibilityIdentifier("roomGoal")
                    }
                    if room.info?.goals.isEmpty ?? true {
                        Text("Mac이 약속 목록을 보내면 고를 수 있어요.").foregroundStyle(.secondary)
                    }
                    if let more = room.info?.more, more > 0 {
                        Text("다른 약속 \(more)개는 Mac의 단톡방에서 고를 수 있어요.").foregroundStyle(.secondary)
                    }
                    if let changed {
                        Text(verbatim: changed).foregroundStyle(.orange).accessibilityIdentifier("roomGoalChanged")
                    }
                } header: {
                    Text("어느 약속에 대한 요청인가요?")
                }
                Section {
                    ForEach(RoomApps.all, id: \.key) { app in
                        Toggle(app.name, isOn: Binding(
                            get: { apps.contains(app.key) },
                            set: { on in if on { apps.insert(app.key) } else { apps.remove(app.key) } }))
                        .accessibilityIdentifier("roomMention-" + app.key)
                    }
                    Toggle("팀 전체", isOn: $team).accessibilityIdentifier("roomTeam")
                    TextField("메시지", text: $text, axis: .vertical)
                        .focused($typing)
                        .lineLimit(2...6)
                        .accessibilityIdentifier("roomText")
                    Button("보내기", systemImage: "paperplane") {
                        guard let address = room.info?.address(goal, mentions: apps.sorted(), team: team),
                              address.revision == chosenRevision else { return }
                        typing = false
                        if link.writeRoom(text, in: roomID, to: address) { text = "" }
                    }
                    .disabled(goal == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("roomSend")
                    if link.rooms.pending > 0 {
                        ProgressView("Mac에 보내는 중 \(link.rooms.pending)건").accessibilityIdentifier("roomPending")
                    }
                } footer: {
                    Text(goal == nil
                         ? "약속을 고르면 보낼 수 있어요. 고르기 전에는 어떤 앱에도 보내지 않아요."
                         : "아무도 고르지 않으면 ChatGPT가 먼저 받아요. 앱 밖으로 보내는 일은 하나씩 승인해야 해요.")
                }
            }
        }
        .navigationTitle(room?.name ?? "")
        .onAppear {
            if goal == nil, let key = room?.info?.preselected, let item = room?.info?.goals.first(where: { $0.key == key }) {
                choose(item)
            }
        }
        .onChange(of: room?.info) { _, info in
            // The promise changed while the user was writing: nothing goes out on the old reading.
            guard let goal, let chosenRevision else { return }
            let now = info?.goals.first { $0.key == goal }
            guard now?.revision != chosenRevision else { return }
            self.goal = nil
            self.chosenRevision = nil
            changed = now.map { "고른 약속이 판본 \(chosenRevision)에서 \($0.revision ?? 0)로 바뀌었어요. 대화에서 바뀐 내용을 확인하고 다시 골라 주세요." }
                ?? "고른 약속이 목록에서 빠졌어요. 다시 골라 주세요."
        }
    }

    private func choose(_ item: RoomInfo.Goal) {
        goal = item.key
        chosenRevision = item.revision
        changed = nil
    }
}

/// The apps a message can name, in the order the room's rule asks them.
enum RoomApps {
    static let all: [(key: String, name: String)] = [("chatgpt", "ChatGPT"), ("claude", "Claude"), ("muse", "Muse")]
}

enum RoomGoalTitle {
    static func text(_ goal: RoomInfo.Goal) -> String {
        goal.title + (goal.revision.map { " · 판본 \($0)" } ?? "") + (goal.followed ? "" : " · 새로 연결")
    }
}

struct RoomLineRow: View {
    let line: RoomLine

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: line.author).bold()
                if !line.label.isEmpty { Text(verbatim: line.label).font(.caption).foregroundStyle(.secondary) }
            }
            Text(verbatim: line.text).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

struct RoomTaskRow: View {
    let task: RoomInfo.Task
    let onPhone: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: task.app + " · " + task.state).bold()
            Text(verbatim: task.goal + " · 판본 \(task.revision)").foregroundStyle(.secondary)
            if !task.next.isEmpty {
                Text(verbatim: "다음: " + task.next + (onPhone ? " (Mac)" : "")).font(.footnote)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("roomTask")
    }
}
