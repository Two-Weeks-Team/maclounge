import MacLoungeHost
import MacLoungeKit
import SwiftUI

/// Work-time power. Off by default: picking an option only proposes it, and the Mac stays awake after the user
/// presses Keep Awake. Only idle sleep is held off.
struct KeepAwakeSettings: View {
    @ObservedObject var link: MacLink
    @ObservedObject var keepAwake: KeepAwakeController
    @State private var choice = KeepAwakeChoice.task
    @State private var task: String?
    @State private var minutes = 30
    @State private var custom = 90
    @State private var onBatteryToo = false

    var body: some View {
        Form {
            Picker("Keep this Mac awake", selection: $choice) {
                ForEach(KeepAwakeChoice.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("keepAwakeChoice")
            switch choice {
            case .task:
                if choices.isEmpty {
                    Text("No lounge or Mac Agent task is running now.").foregroundStyle(.secondary)
                } else {
                    Picker("Task", selection: $task) {
                        ForEach(choices, id: \.self) { Text(link.keepAwakeTitle($0)).tag(Optional($0)) }
                    }
                    Text("Stops when the task finishes, fails or is cancelled, and pauses while it waits for an approval or a reply. Later tasks are not included.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            case .timed:
                Picker("For", selection: $minutes) {
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("2 hours").tag(120)
                    Text("Custom").tag(0)
                }
                if minutes == 0 {
                    Stepper("\(custom) minutes", value: $custom, in: 5...Int(KeepAwakePolicy.longest / 60), step: 5)
                }
            case .untilStopped:
                Text("Stays on while MacLounge runs, even when nothing is happening, until you stop it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Toggle("Also on battery power", isOn: $onBatteryToo)
            HStack {
                Button("Keep Awake") {
                    keepAwake.send(.choose(mode, until: until, onBatteryToo: onBatteryToo))
                    keepAwake.send(.agree)
                }
                .disabled(mode == .off)
                .accessibilityIdentifier("keepAwakeAgree")
                if keepAwake.state.mode != .off {
                    Button("Stop Now") { keepAwake.send(.stop) }
                        .accessibilityIdentifier("keepAwakeStop")
                }
            }
            Text(keepAwake.status ?? "Off. Your Mac follows its usual sleep settings.")
                .accessibilityIdentifier("keepAwakeStatus")
            Text("Only idle sleep is held off, through macOS's caffeinate. You can still lock the Mac or put it to sleep, the display still turns off, and closing the lid still sleeps it. Nothing carries over when MacLounge quits.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { task = choices.first }
        // A task that ended leaves the list, and the picker moves to one that is still running.
        .onChange(of: choices) { _, now in if task.map({ !now.contains($0) }) ?? true { task = now.first } }
    }

    /// The tasks running or waiting now, from the controller, so the list follows every link update.
    private var choices: [String] { keepAwake.state.tasks.keys.sorted() }

    private var mode: KeepAwakeMode {
        switch choice {
        case .task: (task.flatMap { choices.contains($0) ? $0 : nil } ?? choices.first).map(KeepAwakeMode.task) ?? .off
        case .timed: .timed
        case .untilStopped: .untilStopped
        }
    }

    private var until: Date? {
        choice == .timed ? Date().addingTimeInterval(TimeInterval((minutes == 0 ? custom : minutes) * 60)) : nil
    }
}

enum KeepAwakeChoice: String, CaseIterable, Identifiable {
    case task, timed, untilStopped

    var id: String { rawValue }

    var title: String {
        switch self {
        case .task: "Until this task ends"
        case .timed: "For a set time"
        case .untilStopped: "Until I stop it"
        }
    }
}

/// The menu bar line and a way to stop, shown only while the option is on.
struct KeepAwakeMenuItems: View {
    @ObservedObject var link: MacLink
    @ObservedObject var keepAwake: KeepAwakeController

    var body: some View {
        // The cat asks once for a long lounge task. Either answer closes the offer.
        if let key = keepAwake.offer.open?.key, let offer = keepAwake.offer.text(title: link.keepAwakeTitle(key)) {
            Text(offer)
            Button("Keep Mac Awake During This Task") { keepAwake.acceptOffer() }
            Button("No Thanks") { keepAwake.declineOffer() }
        }
        if let status = keepAwake.status {
            Text(status)
            if keepAwake.state.mode != .off {
                Button("Stop Keeping Awake") { keepAwake.send(.stop) }
            }
        }
    }
}
