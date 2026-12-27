import AppKit
import MacFreeSpace
import MacLoungeHost
import MacLoungeKit
import SwiftUI

// Claim the dashboard before SwiftUI builds the delegate, USB poller or menu bar item.
@main
enum MacLoungeLauncher {
    @MainActor
    static func main() {
        do {
            guard let lock = try MacAppLock.acquire() else { return }
            // Older releases do not participate in the lock yet.
            let ids = ["org.maclounge.mac", "org.maclounge.mac.qa"]
            for id in ids {
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                if running.contains(where: {
                    $0.processIdentifier != getpid() && $0.isFinishedLaunching && !$0.isTerminated
                }) { return }
            }
            // The Disk Space window's cache check keeps what the user's confirmed activity lines hold.
            ConfirmedActivity.use { HeldProjects.shared.holds($0) }
            withExtendedLifetime(lock) { MacLoungeMacApp.main() }
        } catch {
            NSLog("MacLounge could not acquire its application lock: %@", error.localizedDescription)
            exit(EXIT_FAILURE)
        }
    }
}

struct MacLoungeMacApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: MacLoungeAppDelegate

    var body: some Scene {
        Window("MacLounge", id: "dashboard") {
            MacView(link: appDelegate.link)
                .frame(minWidth: 450)
                .padding(24)
        }
        .defaultSize(width: 510, height: 500)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About MacLounge") {
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .applicationName: "MacLounge",
                        .credits: NSAttributedString(string: "Use a spare iPhone to see live Mac performance and run favorite actions over USB or the same Wi-Fi network.")
                    ])
                }
            }
        }

        MenuBarExtra {
            MacMenu(link: appDelegate.link)
        } label: {
            MacMenuLabel(link: appDelegate.link)
        }

        Settings {
            TabView {
                ScreenRecordingSettings()
                    .tabItem { Label("Screen Recording", systemImage: "rectangle.dashed.badge.record") }
                CatVisitSettings(link: appDelegate.link, focus: appDelegate.link.focus)
                    .tabItem { Label("Cat Visits", systemImage: "pawprint") }
                KeepAwakeSettings(link: appDelegate.link, keepAwake: appDelegate.link.keepAwake)
                    .tabItem { Label("Keep Awake", systemImage: "cup.and.saucer") }
            }
        }
    }
}

@MainActor
final class MacLoungeAppDelegate: NSObject, NSApplicationDelegate {
    // Local storage alone grants no access. Until a verified installation service
    // supplies current owner and ML evidence the link holds all read-gap activity.
    let link = MacLink(readGap: ReadGapHost(
        folder: DurableFile.applicationSupport("ReadGap", folder: "org.maclounge.mac").url))
    private var polling: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        link.agent.onPhoneRequest = { [weak self] in
            if let self { AgentWindow.show(self.link.agent) }
        }
        polling = Task { [link] in await link.run() }
        // Decisions an earlier run could not deliver go out now, without waiting for the Lounge window to open.
        // Nothing about the Lounge is touched when nothing is waiting.
        if LoungeSpool.hasPending(at: BridgeClient.home.appending(path: "spool.ndjson")) {
            _ = BridgeClient.shared
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        link.keepAwake.send(.quit)
        link.agent.cancel()
        DiskSpaceWindow.cancelInspection()
        polling?.cancel()
        // The editor or a running inspection could still cancel an earlier quit request.
        KnowingYou.shared.finish()
        PhoneSharingChoice.shared.finish()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard DiskSpaceWindow.canQuit else { return .terminateCancel }
        let ready = LoungeEditor.confirmQuit { closed in
            // A cleanup may have started while the save sheet was open.
            sender.reply(toApplicationShouldTerminate: closed && DiskSpaceWindow.canQuit)
        }
        return ready ? .terminateNow : .terminateLater
    }
}

private struct MacMenu: View {
    @ObservedObject var link: MacLink
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Text(link.menuTitle)
        Divider()
        Text(link.cpuUsageTitle)
        Text(link.memoryPressureTitle)
        if let alert = link.storageAlert {
            Text(alert.title)
            ForEach(alert.why, id: \.self) { Text($0) }
        } else if let lowSpace = link.lowSpaceTitle {
            Text(lowSpace)
        }
        KeepAwakeMenuItems(link: link, keepAwake: link.keepAwake)
        Button("Send to Lounge…") { LoungeWindow.show() }.keyboardShortcut("l", modifiers: [.command,.shift])
        Button("Workflow…") { FlowWindow.show() }
        Button("Mac Agent…") { AgentWindow.show(link.agent) }
        Button("Inspect Disk Space…") { DiskSpaceWindow.show() }
        Divider()
        Button("Open MacLounge") {
            openWindow(id: "dashboard")
            NSApp.activate()
        }
        Button("Decorate Lounge…") { LoungeEditor.show(link: link) }
        Button("Settings…") {
            NSApp.activate()
            openSettings()
        }
    }
}

private struct MacMenuLabel: View {
    @ObservedObject var link: MacLink

    var body: some View {
        HStack(spacing: 2) {
            Image(nsImage: icon)
            // A Keep Awake offer the cat has said shows here too, so it is seen before the menu is opened.
            if link.keepAwakeNotice != nil { Image(systemName: "moon.zzz.fill") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(link.keepAwakeNotice.map { "MacLounge, \($0)" } ?? "MacLounge, \(link.menuTitle)")
    }

    private var icon: NSImage {
        switch link.activeRoute {
        case .usb: MacMenuIcon.connected
        case .wifi: MacMenuIcon.wifi
        case nil: MacMenuIcon.waiting
        }
    }
}

private extension MacLink {
    var menuTitle: String {
        switch status {
        case .waiting:
            if pairing { "Registering iPhone…" }
            else if !canPair { "Registration unavailable" }
            else if devices.isEmpty { "Waiting for an iPhone over USB" }
            else { "Ready for registration code" }
        case .paired: "Registered · Waiting for Readings"
        case .live: activeRoute.map { "Connected via \($0.displayName)" } ?? "Connected"
        case .disconnected: "Waiting for USB or Wi-Fi"
        case .rejected: "The iPhone did not recognize this Mac"
        }
    }

    var cpuUsageTitle: String {
        guard let value = metrics?.cpuPercent else { return "CPU Usage: Unavailable" }
        let percentage = (min(100, max(0, value)) / 100).formatted(.percent.precision(.fractionLength(0)))
        return "CPU Usage: \(percentage)"
    }

    var memoryPressureTitle: String {
        "Memory Pressure: \(metrics?.memoryPressure?.displayName ?? "Unavailable")"
    }

    var loungeStatusTitle: String {
        switch loungeSync {
        case .none: "Decorate the room the cat lives in on the iPhone."
        case .waitingForPhone: "Saved on This Mac · Waiting for iPhone"
        case .appliedOnPhone: "Applied on iPhone"
        }
    }
}

private struct MacView: View {
    @ObservedObject var link: MacLink
    @ObservedObject private var knowing = KnowingYou.shared
    @State private var selectedDevice = ""
    @State private var code = ""
    @State private var confirmReset = false
    private let sharingHint = "Shares capacity with your registered iPhone. Review Files sends the favorite folder name, file names, sizes, modification dates and available drive details to that iPhone. It also receives Finder and move results. Local inspection reports stay on this Mac."

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("MacLounge").font(.largeTitle.weight(.semibold))
                    Spacer()
                    Button("Mac Agent…", systemImage: "sparkles") { AgentWindow.show(link.agent) }
                }
                Label(statusTitle, systemImage: statusIcon)
                    .foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Text(link.cpuUsageTitle).monospacedDigit()
                    Text(link.memoryPressureTitle)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                if let message = link.message {
                    Text(message).font(.callout).foregroundStyle(.orange)
                }
            }
            if link.needsPairing {
                if link.canPair || link.pairing {
                    pairing.disabled(link.pairing)
                }
            } else {
                Text("Readings received: \(link.pollCount)").monospacedDigit()
                Button("Remove Registered iPhone", role: .destructive) { confirmReset = true }
            }
            HStack {
                Toggle("Show Disk Space on iPhone", isOn: $link.sharesDiskSpace)
                    .help(sharingHint)
                    .accessibilityHint(Text(sharingHint))
                Spacer()
                Button("Inspect Disk Space…") { DiskSpaceWindow.show() }
                    .help("Inspect storage locally. Inspection results stay on this Mac.")
            }
            LowSpaceSettings(link: link)
            if !link.needsPairing {
                HStack {
                    Text(knowing.reading.isEmpty ? "MacLounge reads no projects."
                         : "MacLounge reads commit times and authors in: " + knowing.reading.map(\.name).joined(separator: ", "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(knowing.projectChoiceUnsaved && knowing.reading.isEmpty ? "Save “Read None”" : "Stop Reading Projects") {
                        knowing.stopReading()
                    }
                    .disabled(knowing.reading.isEmpty && !knowing.projectChoiceUnsaved)
                    .help("Choose again on your iPhone in Settings. Code, changes, messages and conversations are never read.")
                }
                if knowing.projectReadingPaused {
                    Text("Reading paused. The last choice couldn’t be verified. Save “Read None” here or choose projects again on your iPhone.")
                        .font(.callout)
                } else if knowing.projectChoiceUnsaved {
                    Text("Project choice not saved. No new projects were added. Save “Read None” or choose again on your iPhone before quitting.")
                        .font(.callout)
                }
            }
            if let free = link.metrics?.diskFree {
                Text("Mac disk free: \(ByteCountFormatter.string(fromByteCount: Int64(clamping: free), countStyle: .decimal))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text("Lounge").font(.headline)
                Text(link.loungeStatusTitle).foregroundStyle(.secondary)
                HStack {
                    Button("Open Lounge…", systemImage: "cat") { LoungeWindow.show() }
                        .accessibilityIdentifier("openLounge")
                        .help("Review drafts, respond to approval requests, and manage sharing with your iPhone.")
                    Button("Decorate Lounge…") { LoungeEditor.show(link: link) }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("Favorite Folder").font(.headline)
                Text(link.folder.lastPathComponent)
                    .help(link.folder.path(percentEncoded: false))
                HStack {
                    Button("Choose Folder…") { link.pickFolder() }
                    Button("Reset to Downloads") { link.useDownloads() }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text("Screen Capture").font(.headline)
                Text("Screenshots are saved in Pictures/MacLounge on this Mac.")
                    .foregroundStyle(.secondary)
                SettingsLink { Text("Screen Recording Settings…") }
            }
            Spacer(minLength: 0)
        }
        .confirmationDialog("Remove this iPhone?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Remove iPhone", role: .destructive) { link.forgetDevice() }
        } message: {
            Text("Before registering again, remove this Mac from MacLounge on the iPhone.")
        }
        .onChange(of: link.devices, initial: true) { _, devices in
            if !devices.contains(where: { $0.id == selectedDevice }) {
                selectedDevice = devices.first?.id ?? ""
            }
        }
        .onChange(of: selectedDevice) { _, _ in code = "" }
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 9) {
            if link.devices.isEmpty {
                Label("Connect your unlocked iPhone with a USB data cable. Tap Trust if prompted, then open MacLounge on the iPhone.", systemImage: "cable.connector")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("On your iPhone, tap Show Registration Code. Enter it here within two minutes to share Mac readings and allow Mac actions.")
                    .fixedSize(horizontal: false, vertical: true)
                Picker("USB Device", selection: $selectedDevice) {
                    ForEach(link.devices) { device in Text(device.label).tag(device.id) }
                }
                HStack {
                    TextField("6-digit registration code", text: $code)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("pairingCodeField")
                        .onSubmit(register)
                    Button("Register", action: register)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canRegister)
                }
            }
        }
    }

    private var canRegister: Bool {
        link.canPair && !selectedDevice.isEmpty && code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    private func register() {
        guard canRegister else { return }
        Task { [selectedDevice, codeToSend = code] in
            await link.pair(deviceID: selectedDevice, code: codeToSend)
            if !link.needsPairing { code = "" }
        }
    }

    private var statusTitle: String {
        switch link.status {
        case .disconnected: "Waiting for USB or Wi-Fi · Keep MacLounge open on the iPhone"
        default: link.menuTitle
        }
    }

    private var statusIcon: String {
        switch link.activeRoute {
        case .usb: "cable.connector"
        case .wifi: "wifi"
        case nil: "iphone"
        }
    }
}
