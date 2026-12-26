import MacLoungeKit
import SwiftUI

/// The rooms the Mac shares, under the lounge card. Each opens to its lines, its tasks and a place to write.
struct RoomsSection: View {
    @ObservedObject var link: PhoneLink

    var body: some View {
        #if DEBUG
        if let json = ProcessInfo.processInfo.environment["MACLOUNGE_HANDOFF_PREVIEW"] {
            Section { HandoffPreview(json: json) }
        } else {
            roomsAndDecisions
        }
        #else
        roomsAndDecisions
        #endif
    }

    @ViewBuilder private var roomsAndDecisions: some View {
        if link.status == .live, let card = link.loungeCard, card.kind == "team.v1" {
            Section("Shared document") {
                // The same conditions PhoneLink sends by: no button that would send nothing. Read again each second,
                // so a deadline passing while the page is open takes the buttons away.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    teamChoices(card, now: context.date)
                }
            }
            .disabled(link.loungeReply != nil)
        }
        #if DEBUG
        if let json = ProcessInfo.processInfo.environment["MACLOUNGE_CASE_PREVIEW"] {
            Section("Shared evidence preview") {
                CasePreview(json: json)
            }
        } else {
            liveRooms
        }
        #else
        liveRooms
        #endif
    }

    /// What the page offers on the shared document: the conditions PhoneLink sends by, at the time shown.
    @ViewBuilder private func teamChoices(_ card: LoungeCard, now: Date) -> some View {
        if TeamDecisionScreen.allows(.approve, on: card, now: now) {
            Button("Approve change") { link.chooseTeam("approve", on: card) }
                .accessibilityIdentifier("team-approve")
            Button("Reject change", role: .destructive) { link.chooseTeam("reject", on: card) }
                .accessibilityIdentifier("team-reject")
        } else if TeamDecisionScreen.allows(.revoke, on: card, confirmed: link.confirmedTeam == card, now: now) {
            Button("Revoke approval", role: .destructive) { link.chooseTeam("revoke", on: card) }
                .accessibilityIdentifier("team-revoke")
        } else if card.fields["State"] == "awaiting_decision", let refusal = TeamDecisionScreen.refusal(for: card) {
            Label(refusal, systemImage: "exclamationmark.circle")
                .accessibilityIdentifier("team-cannot-decide")
        } else if card.fields["State"] == "awaiting_decision", TeamDecisionScreen.passed(card, now: now) {
            // As the decision board says it: nothing can be chosen any more, so nothing is offered.
            Label("The time to decide has passed", systemImage: "clock")
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("team-expired")
        } else if link.confirmedTeam == card {
            Label("Your iPhone confirmed your approval. It is not known yet whether the change started.",
                  systemImage: "hourglass")
                .accessibilityIdentifier("team-confirmed")
        } else if card.fields["State"] == "verified" {
            Label("Independent readback confirmed", systemImage: "checkmark.seal")
                .accessibilityIdentifier("team-readback")
        } else if let reason = card.fields["Reason"] {
            Label(reason, systemImage: "pause.circle")
                .accessibilityIdentifier("team-hold")
        }
    }

    @ViewBuilder private var liveRooms: some View {
        Section {
            PracticeRoomButton(link.status == .live ? .connected : .reconnect)
        }
        if link.status == .live, !link.rooms.rooms.isEmpty {
            Section("Group Chat") {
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
                                Text(verbatim: last.displayAuthor + ": " + last.text).lineLimit(1).foregroundStyle(.secondary)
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
                    AccessibilityNotification.Announcement("New message from \(line.displayAuthor): \(line.text)").post()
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
                Section("Conversation") {
                    if room.lines.isEmpty { Text("No messages yet.").foregroundStyle(.secondary) }
                    ForEach(room.lines) { line in RoomLineRow(line: line).id(line.seq) }
                }
                if let tasks = room.info?.tasks, !tasks.isEmpty {
                    Section {
                        ForEach(tasks) { task in RoomTaskControls(link: link, roomID: roomID, task: task) }
                    } header: {
                        Text("Tasks")
                    } footer: {
                        Text("Copy the handoff to the other app, then paste its reply here. The reply applies only to this version of the task.")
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
                        Text("Wait for your Mac to send the list of commitments.").foregroundStyle(.secondary)
                    }
                    if let more = room.info?.more, more > 0 {
                        Text("More commitments available in Group Chat on your Mac: \(more)").foregroundStyle(.secondary)
                    }
                    if let changed {
                        Text(verbatim: changed).foregroundStyle(.orange).accessibilityIdentifier("roomGoalChanged")
                    }
                } header: {
                    Text("Which commitment is this about?")
                }
                Section {
                    ForEach(RoomApps.all, id: \.key) { app in
                        Toggle(app.name, isOn: Binding(
                            get: { apps.contains(app.key) },
                            set: { on in if on { apps.insert(app.key) } else { apps.remove(app.key) } }))
                        .accessibilityIdentifier("roomMention-" + app.key)
                    }
                    Toggle("Entire team", isOn: $team).accessibilityIdentifier("roomTeam")
                    if let arrived, room.lines.contains(where: { $0.seq == arrived.seq }) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: "New message · \(arrived.displayAuthor)" + (arrived.displayLabel.isEmpty ? "" : " · \(arrived.displayLabel)"))
                                .font(.footnote.weight(.semibold))
                            Text(verbatim: arrived.text).lineLimit(3)
                            Button("Show in Chat") {
                                typing = false
                                withAnimation { proxy.scrollTo(arrived.seq, anchor: .top) }
                                self.arrived = nil
                            }
                            .accessibilityIdentifier("roomArrivedShow")
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("roomArrived")
                    }
                    TextField("Message", text: $text, axis: .vertical)
                        .focused($typing)
                        .lineLimit(2...6)
                        .accessibilityIdentifier("roomText")
                    if let changed {
                        // Right above the send button, so it stays in view with the keyboard up: why sending stopped.
                        Text(verbatim: "Sending paused. " + changed)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("roomSendBlocked")
                    }
                    Button("Send", systemImage: "paperplane") {
                        guard let address = room.info?.address(goal, mentions: apps.sorted(), team: team),
                              address.revision == chosenRevision else { return }
                        typing = false
                        if link.writeRoom(text, in: roomID, to: address) { text = "" }
                    }
                    .disabled(goal == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("roomSend")
                    .id(Self.sendRow)
                    if link.rooms.pending > 0 {
                        ProgressView("Sending to Mac · \(link.rooms.pending) pending").accessibilityIdentifier("roomPending")
                    }
                } footer: {
                    if changed == nil {
                        Text(goal == nil
                             ? "Select a commitment first. Nothing is sent until you select one."
                             : "If you leave the selection blank, ChatGPT goes first. Each external action needs your approval.")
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
            let notice = now.map { "The selected commitment changed from version \(chosenRevision) to \($0.revision ?? 0). Review the conversation and select it again." }
                ?? "The selected commitment is no longer listed. Choose another."
            changed = notice
            keepComposeInView(proxy)
            // Said out loud as well, without taking the user away from what they are writing.
            AccessibilityNotification.Announcement("Sending paused. " + notice).post()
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
        goal.title + (goal.revision.map { " · Version \($0)" } ?? "") + (goal.followed ? "" : " · Link now")
    }
}

struct RoomLineRow: View {
    let line: RoomLine

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: line.displayAuthor).bold()
                if !line.displayLabel.isEmpty { Text(verbatim: line.displayLabel).font(.caption).foregroundStyle(.secondary) }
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
                Button("Copy Handoff", systemImage: "doc.on.doc") {
                    _ = link.actOnRoomTask(.handoff, task: task.id, in: roomID)
                }
                .disabled(link.rooms.sending(.handoff, on: task.id))
                .accessibilityIdentifier("roomHandoff")
            }
            if let copied = link.copiedHandoff, copied.task == task.id {
                Text(copied.copied ? "Handoff copied. Paste it into the other app." : "This handoff is too long for iPhone. Copy it from Group Chat on your Mac.")
                    .font(.footnote)
                    .foregroundStyle(copied.copied ? .green : .orange)
                    .accessibilityIdentifier("roomHandoffCopied")
            }
            if RoomTaskAction.paste.fits(task) {
                TextField("Reply", text: $answer, axis: .vertical)
                    .focused($answering)
                    .lineLimit(2...6)
                    .accessibilityIdentifier("roomAnswer")
                HStack {
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { answer = first }
                    }
                    .labelStyle(.titleAndIcon)
                    Button("Send Reply") {
                        answering = false
                        if link.actOnRoomTask(.paste, task: task.id, in: roomID, text: answer) { answer = "" }
                    }
                    .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || link.rooms.sending(.paste, on: task.id))
                    .accessibilityIdentifier("roomPaste")
                    Spacer()
                    Button("Stop", role: .destructive) {
                        answering = false
                        confirmStop = true
                    }
                        .disabled(link.rooms.sending(.stop, on: task.id))
                        .accessibilityIdentifier("roomStop")
                }
                .buttonStyle(.borderless)
            }
            if [RoomTaskAction.handoff, .paste, .stop].contains(where: { link.rooms.sending($0, on: task.id) }) {
                ProgressView("Sending to Mac").accessibilityIdentifier("roomTaskSending")
            }
        }
        .confirmationDialog("Stop this task?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop Task", role: .destructive) { _ = link.actOnRoomTask(.stop, task: task.id, in: roomID) }
        } message: {
            Text("Late replies will be ignored.")
        }
    }
}

struct RoomTaskRow: View {
    let task: RoomInfo.Task
    let onPhone: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: task.app + " · " + task.displayState).bold()
            Text(verbatim: task.goal + " · Version \(task.revision)").foregroundStyle(.secondary)
            if !task.displayNext.isEmpty {
                Text(verbatim: "Next: " + task.displayNext + (onPhone ? " (Mac)" : "")).font(.footnote)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("roomTask")
    }
}
