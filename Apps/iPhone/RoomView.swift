import MacLoungeKit
import SwiftUI

/// The rooms the Mac shares, under the lounge card. Each opens to its lines, its tasks and a place to write.
struct RoomsSection: View {
    @ObservedObject var link: PhoneLink

    var body: some View {
        if link.status == .live, !link.rooms.rooms.isEmpty {
            Section("단톡방") {
                if let refused = link.loungeRefused {
                    RefusedNotice(text: refused)
                }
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

/// Requests the Mac's lounge host refused, and how to send them again from the Mac. One element for VoiceOver.
private struct RefusedNotice: View {
    static let anchor = "roomRefused"
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("roomRefused")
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
    /// The latest line an app or a teammate wrote since the room opened, shown by the message field until it is looked
    /// at. The user's own lines and the lounge's notes are not announced.
    @State private var arrived: RoomLine?
    /// The last line seen since the room opened; 0 for a room that had none.
    @State private var seenSeq: Int?

    private var room: RoomInbox.Room? { link.rooms.rooms.first { $0.id == roomID } }

    var body: some View {
        ScrollViewReader { proxy in
            form(proxy)
                .onChange(of: room?.lines.last?.seq) { _, last in
                    // A line from someone else arrives while the user may be far down, often with the keyboard up:
                    // it is named next to the message field and read out. Every line after the last one seen counts,
                    // so the first answer in an empty room and an answer followed by a lounge note are not missed.
                    guard let seen = seenSeq else { return }
                    seenSeq = max(seen, last ?? seen)
                    guard let line = RoomArrival.latest(in: room?.lines ?? [], after: seen) else { return }
                    arrived = line
                    keepComposeInView(proxy)
                    AccessibilityNotification.Announcement("\(line.author)의 새 메시지: \(line.text)").post()
                }
                .onChange(of: link.loungeRefused) { _, notice in
                    // A refusal answers what the user just did, often with the keyboard up and the notice off screen.
                    // Bring it into view and read it out.
                    guard let notice else { return }
                    withAnimation { proxy.scrollTo(RefusedNotice.anchor, anchor: .top) }
                    AccessibilityNotification.Announcement(notice).post()
                }
        }
    }

    private static let sendRow = "roomSendRow"

    /// A notice added above the message field pushes the field down, and on a small screen with the keyboard up it
    /// slides under the keyboard. While the user is writing, keep the field, the notices next to it and the send button
    /// above the keyboard.
    private func keepComposeInView(_ proxy: ScrollViewProxy) {
        guard typing else { return }
        // Not flush with the bottom: the bar above the keys covers the last few dozen points the Form thinks are free.
        DispatchQueue.main.async { withAnimation { proxy.scrollTo(Self.sendRow, anchor: UnitPoint(x: 0.5, y: 0.85)) } }
    }

    private func form(_ proxy: ScrollViewProxy) -> some View {
        Form {
            if let room {
                Section("대화") {
                    if room.lines.isEmpty { Text("아직 메시지가 없어요.").foregroundStyle(.secondary) }
                    ForEach(room.lines) { line in RoomLineRow(line: line).id(line.seq) }
                }
                if let tasks = room.info?.tasks, !tasks.isEmpty {
                    Section {
                        ForEach(tasks) { task in RoomTaskControls(link: link, roomID: roomID, task: task) }
                    } header: {
                        Text("과제")
                    } footer: {
                        Text("전달문을 복사해 앱에 직접 전달하고, 받은 답을 붙여 넣어 돌려주세요. 붙여 넣은 답은 이 과제의 판본에만 반영돼요.")
                    }
                }
                // Next to what the user just did, since a refused stop or message never shows in the room.
                if let refused = link.loungeRefused {
                    Section { RefusedNotice(text: refused) }.id(RefusedNotice.anchor)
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
                    if let arrived, room.lines.contains(where: { $0.seq == arrived.seq }) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: "새 메시지 · \(arrived.author)" + (arrived.label.isEmpty ? "" : " · \(arrived.label)"))
                                .font(.footnote.weight(.semibold))
                            Text(verbatim: arrived.text).lineLimit(3)
                            Button("대화에서 보기") {
                                typing = false
                                withAnimation { proxy.scrollTo(arrived.seq, anchor: .top) }
                                self.arrived = nil
                            }
                            .accessibilityIdentifier("roomArrivedShow")
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("roomArrived")
                    }
                    TextField("메시지", text: $text, axis: .vertical)
                        .focused($typing)
                        .lineLimit(2...6)
                        .accessibilityIdentifier("roomText")
                    if let changed {
                        // Right above the send button, so it stays in view with the keyboard up: why sending stopped.
                        Text(verbatim: "보내기를 멈췄어요. " + changed)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("roomSendBlocked")
                    }
                    Button("보내기", systemImage: "paperplane") {
                        guard let address = room.info?.address(goal, mentions: apps.sorted(), team: team),
                              address.revision == chosenRevision else { return }
                        typing = false
                        if link.writeRoom(text, in: roomID, to: address) { text = "" }
                    }
                    .disabled(goal == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("roomSend")
                    .id(Self.sendRow)
                    if link.rooms.pending > 0 {
                        ProgressView("Mac에 보내는 중 \(link.rooms.pending)건").accessibilityIdentifier("roomPending")
                    }
                } footer: {
                    if changed == nil {
                        Text(goal == nil
                             ? "약속을 고르면 보낼 수 있어요. 고르기 전에는 어떤 앱에도 보내지 않아요."
                             : "아무도 고르지 않으면 ChatGPT가 먼저 받아요. 앱 밖으로 보내는 일은 하나씩 승인해야 해요.")
                    }
                }
            }
        }
        // Room below the send button: with the keyboard up the Form's keyboard inset leaves out the bar above the keys,
        // so on a small screen the last row could not be scrolled above it.
        .contentMargins(.bottom, 64, for: .scrollContent)
        .navigationTitle(room?.name ?? "")
        .onAppear {
            if seenSeq == nil { seenSeq = room?.lines.last?.seq ?? 0 }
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
            let notice = now.map { "고른 약속이 판본 \(chosenRevision)에서 \($0.revision ?? 0)로 바뀌었어요. 대화에서 바뀐 내용을 확인하고 다시 골라 주세요." }
                ?? "고른 약속이 목록에서 빠졌어요. 다시 골라 주세요."
            changed = notice
            keepComposeInView(proxy)
            // Said out loud as well, without taking the user away from what they are writing.
            AccessibilityNotification.Announcement("보내기를 멈췄어요. " + notice).post()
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

/// A task with the step its state allows: copy the handoff, carry back the answer, or stop it.
struct RoomTaskControls: View {
    @ObservedObject var link: PhoneLink
    let roomID: String
    let task: RoomInfo.Task
    @State private var answer = ""
    @State private var confirmStop = false
    @FocusState private var answering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoomTaskRow(task: task, onPhone: false)
            if RoomTaskAction.handoff.fits(task) {
                Button("전달문 복사", systemImage: "doc.on.doc") {
                    _ = link.actOnRoomTask(.handoff, task: task.id, in: roomID)
                }
                .disabled(link.rooms.sending(.handoff, on: task.id))
                .accessibilityIdentifier("roomHandoff")
            }
            if let copied = link.copiedHandoff, copied.task == task.id {
                Text(copied.copied ? "전달문을 복사했어요. 앱에 붙여 넣어 전달해 주세요." : "전달문이 길어 iPhone으로 받지 못했어요. Mac의 단톡방에서 복사해 주세요.")
                    .font(.footnote)
                    .foregroundStyle(copied.copied ? .green : .orange)
                    .accessibilityIdentifier("roomHandoffCopied")
            }
            if RoomTaskAction.paste.fits(task) {
                TextField("받은 답", text: $answer, axis: .vertical)
                    .focused($answering)
                    .lineLimit(2...6)
                    .accessibilityIdentifier("roomAnswer")
                HStack {
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { answer = first }
                    }
                    .labelStyle(.titleAndIcon)
                    Button("답 보내기") {
                        answering = false
                        if link.actOnRoomTask(.paste, task: task.id, in: roomID, text: answer) { answer = "" }
                    }
                    .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || link.rooms.sending(.paste, on: task.id))
                    .accessibilityIdentifier("roomPaste")
                    Spacer()
                    Button("중단", role: .destructive) {
                        answering = false
                        confirmStop = true
                    }
                        .disabled(link.rooms.sending(.stop, on: task.id))
                        .accessibilityIdentifier("roomStop")
                }
                .buttonStyle(.borderless)
            }
            if [RoomTaskAction.handoff, .paste, .stop].contains(where: { link.rooms.sending($0, on: task.id) }) {
                ProgressView("Mac에 보내는 중").accessibilityIdentifier("roomTaskSending")
            }
        }
        .confirmationDialog("이 과제를 중단할까요?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("과제 중단", role: .destructive) { _ = link.actOnRoomTask(.stop, task: task.id, in: roomID) }
        } message: {
            Text("늦게 온 답은 반영하지 않아요.")
        }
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
