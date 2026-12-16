import MacLoungeKit
import SwiftUI

struct DashboardView: View {
    @ObservedObject var link: PhoneLink
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @StateObject private var motion = MotionPreference()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var historyRange = HistoryRange.defaultRange
    @State private var page: ManagementPage?
    @State private var lcdPage = LCDPage.readings
    @State private var selectedFile: String?
    @State private var approval: StorageFile?
    @State private var announcement: CatAnnouncement?

    // Use the same preference for the visit clock, the cat's poses and the readings.
    private var reduceMotion: Bool { systemReduceMotion || motion.appReduceMotion }

    private enum LCDPage { case readings, storage }

    fileprivate enum ManagementPage: String, Identifiable {
        case decorate, settings, connectionHelp, agent

        var id: Self { self }

        var title: String {
            switch self {
            case .decorate: "Decorate Lounge"
            case .settings: "Settings"
            case .connectionHelp: "Connection Help"
            case .agent: "Mac Agent"
            }
        }
    }

    @AppStorage("classicDashboard") private var classic = false

    var body: some View {
        GeometryReader { viewport in
            let fullHeight = viewport.size.height + viewport.safeAreaInsets.top + viewport.safeAreaInsets.bottom
            if let dark = link.darkAppearance, !classic, link.isPaired, lcdPage == .readings,
               dynamicTypeSize <= .large, fullHeight >= 2 * viewport.size.width {
                LivingRoomView(link: link, dark: dark, reduceMotion: reduceMotion,
                               range: $historyRange, memoryText: memory,
                               diskText: capacity(link.metrics?.diskFree),
                               review: keepsStoragePage ? { lcdPage = .storage } : nil) {
                    roomHeader
                }
                .ignoresSafeArea()
                .preferredColorScheme(dark ? .dark : .light)
                .accessibilityHidden(page != nil)
            } else {
                dashboard.preferredColorScheme(.light)
            }
        }
        .onChange(of: link.catCue) { _, cue in
            guard let cue else { return }
            if cue.reason == .lowSpace {
                announcement = CatAnnouncement(id: cue.id, text: "Your Mac is low on disk space. Review files above.")
            }
            link.visitForCue(reduceMotion: reduceMotion)
        }
        .onChange(of: link.canInviteCat) { _, canInvite in
            if canInvite { link.visitForCue(reduceMotion: reduceMotion) }
        }
        .onChange(of: keepsStoragePage) { _, keeps in
            if !keeps { lcdPage = .readings }
        }
        .onChange(of: listedFiles) { _, files in
            if let selectedFile, !files.contains(selectedFile) { self.selectedFile = nil }
            if let shown = approval, !files.contains(shown.id) { approval = nil }
        }
        .sheet(item: $approval) { file in
            StorageMoveApproval(file: file, folder: link.storage.listing?.folder ?? "the folder",
                                destinations: link.storage.listing?.destinations ?? []) { disk in
                link.requestStorage(.move(file: file.id, destination: disk.id))
            }
        }
        .fullScreenCover(item: $page) { current in
            NavigationStack {
                Group {
                    switch current {
                    case .decorate: DecorateLoungeView(layout: link.loungeLayout, fromMac: link.hasMacLounge,
                                                       storageProblem: link.loungeStorageProblem,
                                                       catIsHome: link.visit.stage == .home)
                    case .settings: MacSettingsView(link: link)
                    case .connectionHelp: ConnectionHelpView(link: link)
                    case .agent: PhoneAgentView(link: link)
                    }
                }
                .navigationTitle(current.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { page = nil }
                    }
                }
            }
            .preferredColorScheme(.light)
        }
    }

    private var dashboard: some View {
        GeometryReader { viewport in
            let loungeWidth = min(viewport.size.width - 32, 460)
            ScrollView {
                VStack(spacing: 0) {
                    header.padding(.bottom, 12)
                    if let error = link.errorMessage {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(DeviceFinish.caseWarning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 12)
                    }
                    if link.isPaired {
                        display
                        Spacer(minLength: 16)
                        LoungeScene(layout: link.loungeLayout, visit: link.visit, canInvite: link.canInviteCat,
                                    invite: { link.inviteCat(reduceMotion: reduceMotion) },
                                    callHome: { link.callCatHome() }, announcement: announcement,
                                    isPointingVisit: link.isPointingVisit, reduceMotion: reduceMotion)
                            // In landscape, scroll the dashboard instead of cropping the cat's path.
                            .frame(height: min(max(viewport.size.height * 0.42, loungeWidth * 0.64),
                                               loungeWidth * 0.85))
                    } else {
                        pairing
                    }
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, minHeight: link.isPaired ? viewport.size.height : 0, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityHidden(page != nil)
        }
        .clipped()
        .background(SatinMetal().ignoresSafeArea())
    }

    /// What Keep Awake is doing on the Mac, with a way to stop it at once.
    private func keepAwakeLine(_ text: String) -> some View {
        HStack(spacing: 6) {
            Label(text, systemImage: "cup.and.saucer")
                .accessibilityIdentifier("keepAwakeStatus")
            Button("Stop") { link.stopKeepAwake() }
                .disabled(link.keepAwakeStop != nil && link.keepAwakeStop == link.keepAwake?.id)
                .accessibilityLabel("Stop Keep Awake")
                .accessibilityIdentifier("keepAwakeStop")
        }
    }

    private var roomHeader: some View {
        VStack(spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: "laptopcomputer").font(.system(size: 22))
                Text("Mac").font(.system(size: 18, weight: .bold))
                Circle().fill(link.status == .live ? Color.mint : .orange).frame(width: 7, height: 7)
                Text(statusTitle).font(.system(size: 13, weight: .semibold))
                    .accessibilityIdentifier("linkStatus")
                Spacer(minLength: 0)
                if link.status != .live {
                    Button { page = .connectionHelp } label: {
                        Image(systemName: "questionmark.circle").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Connection Help")
                    .accessibilityIdentifier("connectionHelp")
                }
                managementMenu(ink: .primary).background(.thinMaterial, in: Circle().inset(by: 4))
            }
            .lineLimit(1).minimumScaleFactor(0.75)
            .padding(.horizontal, 20)
            if let error = link.errorMessage {
                Text(error).padding(7).background(.regularMaterial, in: Capsule())
            } else if link.status == .stale {
                LastReadingLabel(link: link).padding(7).background(.regularMaterial, in: Capsule())
                    .accessibilityIdentifier("lastReading")
            } else if let feedback = link.actionQueue.feedback, let action = link.actionQueue.lastAction {
                Text(feedback.title(for: action)).padding(7).background(.regularMaterial, in: Capsule())
                    .accessibilityIdentifier("actionFeedback")
            }
            if let keepAwake = link.keepAwake {
                keepAwakeLine(keepAwake.text).padding(7).background(.regularMaterial, in: Capsule())
            }
            if showsStorageSignal { storageSignal.background(.regularMaterial, in: Circle()) }
        }
        .font(.footnote.weight(.semibold))
        .tint(.primary)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: link.isPaired ? statusIcon : "cable.connector")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
            Text("MacLounge")
                .font(.system(.headline, design: .rounded).weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if link.isPaired {
                if link.status != .live {
                    Button { page = .connectionHelp } label: {
                        Image(systemName: "questionmark.circle")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Connection Help")
                    .accessibilityIdentifier("connectionHelp")
                }
                managementMenu(ink: DeviceFinish.caseInk)
            }
        }
        .frame(minHeight: 32)
        .padding(.leading, 5)
        .foregroundStyle(DeviceFinish.caseInk)
    }

    // A UIKit menu whose rows are built when it opens. The once-a-second poll and a Mac coming online never replace
    // an open menu, so a row the user taps always acts; SwiftUI's Menu replaced the open menu whenever a row's state
    // changed, and the replaced menu took no taps.
    private func managementMenu(ink: Color) -> some View {
        ManagementMenu(ink: ink) { [link] in
            ManagementMenu.Rows(
                live: link.status == .live, actionPending: link.actionQueue.isPending,
                canInviteCat: link.canInviteCat, hasRoom: link.darkAppearance != nil,
                largeText: dynamicTypeSize > .large, classic: classic)
        } choose: { [link] choice in
            switch choice {
            case let .page(target): page = target
            case .toggleClassic: classic.toggle()
            case let .action(action):
                if link.status == .live, !link.actionQueue.isPending { link.request(action) }
            case .invite:
                if link.canInviteCat { link.inviteCat(reduceMotion: reduceMotion) }
            }
        }
        .frame(width: 44, height: 44)
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 13) {
            StatusApple(cpu: nil, staticColors: true)
                .frame(width: 54, height: 54)
                .accessibilityHidden(true)
            Text("Register Your Mac")
                .font(.title.bold())
            Text("Registration lets this iPhone see Mac readings and run Mac actions.")
                .foregroundStyle(DeviceFinish.screenInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("registrationAccess")
            Label("Connect your unlocked iPhone to your Mac with a USB data cable.", systemImage: "cable.connector")
            Label("Open MacLounge on your Mac and select this iPhone.", systemImage: "macbook")
            if let code = link.pairingCode {
                Text(code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(DeviceFinish.signal)
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    .accessibilityIdentifier("pairingCode")
                Text("Enter this code on your Mac within two minutes, then click Register.")
                    .foregroundStyle(DeviceFinish.screenInk)
            }
            Button(link.pairingCode == nil ? "Show Registration Code" : "Generate New Code") {
                link.beginPairing()
            }
            .buttonStyle(.borderedProminent)
            .tint(DeviceFinish.signal)
            .foregroundStyle(.black)
            .accessibilityIdentifier("pairingButton")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .lcdPanel()
    }

    private var display: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                             : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 11) {
            layout {
                VStack(alignment: .leading, spacing: 5) {
                    Label(statusTitle, systemImage: statusIcon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(link.status == .live ? DeviceFinish.signal : DeviceFinish.warning)
                        .accessibilityIdentifier("linkStatus")
                    if link.status == .stale {
                        LastReadingLabel(link: link)
                            .accessibilityIdentifier("lastReading")
                            .font(.caption)
                            .foregroundStyle(DeviceFinish.screenInk)
                    }
                    if let feedback = link.actionQueue.feedback, let action = link.actionQueue.lastAction {
                        Text(feedback.title(for: action))
                            .font(.caption)
                            .foregroundStyle(DeviceFinish.screenInk)
                            .accessibilityIdentifier("actionFeedback")
                    }
                    if let keepAwake = link.keepAwake {
                        keepAwakeLine(keepAwake.text)
                            .font(.caption)
                            .foregroundStyle(DeviceFinish.screenInk)
                    }
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 4)
                    if showsStorageSignal {
                        storageSignal
                    }
                    StatusApple(cpu: link.metrics?.cpuPercent, staticColors: reduceMotion || link.status != .live)
                        .frame(width: 44, height: 42)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("statusApple")
                }
            }

            // Both pages share the readings card's frame, so switching never moves the LCD or the lounge.
            MetricsCard(
                history: link.metricsHistory,
                cpuValue: cpu,
                memoryValue: memory,
                pressure: link.metrics?.memoryPressure,
                diskFree: link.metrics?.diskFree.map { capacity($0) },
                diskTotal: link.metrics?.diskTotal.map { capacity($0) },
                range: $historyRange,
                reviewDisk: canReviewDisk ? { lcdPage = .storage } : nil
            )
            .opacity(lcdPage == .readings ? 1 : 0)
            .allowsHitTesting(lcdPage == .readings)
            .modifier(HiddenFromVoiceOver(hidden: lcdPage != .readings))
            .overlay {
                if lcdPage == .storage {
                    StorageCard(flow: link.storage, diskFree: link.metrics?.diskFree, isLive: link.status == .live,
                                selected: $selectedFile, request: { link.requestStorage($0) },
                                reviewMove: { approval = $0 }, checkAgain: { link.checkMoveAgain() },
                                stopChecking: { link.stopCheckingMove() })
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: lcdPage)
        }
        .lcdPanel()
        .simultaneousGesture(
            DragGesture(minimumDistance: 30).onEnded { drag in
                let width = drag.translation.width
                guard abs(width) > 60, abs(width) > abs(drag.translation.height) * 2 else { return }
                if width < 0, keepsStoragePage { lcdPage = .storage }
                if width > 0 { lcdPage = .readings }
            }
        )
    }

    private var listedFiles: [String] { (link.storage.listing?.files ?? []).map { $0.id } }

    private var showsStorageSignal: Bool {
        lcdPage == .storage || signalReason != nil
    }

    /// A warning or move result remains reachable even when the disk reading is absent.
    private enum SignalReason { case suggestion, unconfirmedMove, moveResult(StorageReply.Outcome) }

    private var signalReason: SignalReason? {
        let storage = link.storage
        if storage.openSuggestion != nil { return .suggestion }
        if storage.unresolvedMove != nil { return .unconfirmedMove }
        if let result = latestMoveResult { return .moveResult(result.outcome) }
        return nil
    }

    /// The result of the latest move while it is what the storage page shows.
    private var latestMoveResult: StorageReply? {
        let storage = link.storage
        guard let move = storage.move, let result = storage.result, result.request == move.request.id else { return nil }
        return result
    }

    /// Older Macs can send capacity without sharing files. A missing capacity sample,
    /// on the other hand, does not revoke sharing or end an active review.
    private var canReviewDisk: Bool {
        link.metrics != nil && !link.storage.hidesNames
    }

    private var keepsStoragePage: Bool {
        let storage = link.storage
        if canReviewDisk || storage.notice != nil || storage.unresolvedMove != nil { return true }
        return latestMoveResult != nil
    }

    /// Switches the LCD between the readings and the storage suggestion, beside the status apple.
    private var storageSignal: some View {
        Button {
            lcdPage = lcdPage == .readings ? .storage : .readings
        } label: {
            Image(systemName: lcdPage == .readings ? signalSymbol : "chart.xyaxis.line")
                .font(.body.weight(.semibold))
                .foregroundStyle(lcdPage == .readings && !signalIsCalm ? DeviceFinish.warning : DeviceFinish.signal)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A 44-point target within the apple's 42-point line height.
        .padding(.vertical, -1)
        .accessibilityLabel(lcdPage == .readings ? signalLabel : "Show Readings")
        .accessibilityValue(lcdPage == .readings ? signalValue : "")
        .accessibilityIdentifier("storageSignal")
    }

    /// A finished move is a result, not a warning: its signal is calm, unlike a suggestion or a move that needs a look.
    private var signalIsCalm: Bool {
        if case .moveResult(.moved) = signalReason { return true }
        return false
    }

    private var signalSymbol: String {
        if case .moveResult(.moved) = signalReason { return "externaldrive.badge.checkmark" }
        return "externaldrive.badge.exclamationmark"
    }

    private var signalLabel: String {
        switch signalReason {
        case .suggestion, nil: "Show Storage Suggestion"
        case .unconfirmedMove: "Show Move Status"
        case .moveResult: "Show Move Result"
        }
    }

    /// The general state only, so it never names a file or disk, also while disk space is not shared.
    private var signalValue: String {
        switch signalReason {
        case .suggestion, nil: "Low disk space on your Mac"
        case .unconfirmedMove: "Not confirmed yet"
        case let .moveResult(outcome):
            switch outcome {
            case .moved: "File moved"
            case .needsAttention: "Needs attention"
            case .unknown: "Not confirmed yet"
            default: "Nothing was moved"
            }
        }
    }

    private var statusIcon: String {
        guard link.status == .live else { return "clock" }
        return link.activeRoute == .wifi ? "wifi" : "cable.connector"
    }

    private var statusTitle: String {
        switch link.status {
        case .waiting: link.isPaired ? "Waiting for USB or Wi-Fi" : "Waiting for USB"
        case .live: link.activeRoute.map { "Connected via \($0.displayName)" } ?? "Connected"
        case .stale: "Updates Paused"
        }
    }

    private var cpu: String {
        guard let value = link.metrics?.cpuPercent else { return "—" }
        return (min(100, max(0, value)) / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    private var memory: String {
        guard let metrics = link.metrics, let used = metrics.memoryUsed else { return "—" }
        return "\(capacity(used)) / \(capacity(metrics.memoryTotal))"
    }

    private func capacity(_ value: UInt64?) -> String {
        guard let value else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .decimal)
    }
}

private struct LastReadingLabel: View {
    let link: PhoneLink

    var body: some View {
        if let last = link.lastReading {
            Text("Last \(last.route.displayName) update · \(last.date.formatted(date: .abbreviated, time: .shortened))")
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ConnectionHelpView: View {
    @ObservedObject var link: PhoneLink

    var body: some View {
        List {
            Section {
                if link.status == .live {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityHidden(true)
                        Text("Connected via \(link.activeRoute?.displayName ?? "MacLounge")")
                            .font(.headline)
                            .accessibilityIdentifier("recoveredConnection")
                    }
                    Text("Your Mac is sending readings. You can return to the dashboard.")
                } else {
                    LastReadingLabel(link: link)
                        .accessibilityIdentifier("helpLastReading")
                        .font(.headline)
                    Text("Your Mac is still registered. Open MacLounge on your Mac and keep this screen open. Readings resume automatically.")
                }
            }
            Section("USB") {
                Text("Use a cable that supports data. Unlock your iPhone and tap Trust if prompted.")
                    .accessibilityIdentifier("usbRecovery")
            }
            Section("Wi-Fi") {
                Text("Join the same Wi-Fi network as your Mac. Allow Local Network access for MacLounge on your iPhone and on your Mac if prompted.")
                    .accessibilityIdentifier("wifiRecovery")
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open iPhone Settings", destination: url)
                }
            }
        }
    }
}

private struct MacSettingsView: View {
    @ObservedObject var link: PhoneLink
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false

    var body: some View {
        List {
            Section("Connection") {
                if let error = link.errorMessage {
                    Text(error).foregroundStyle(.red)
                }
                NavigationLink("Connection Help") {
                    ConnectionHelpView(link: link)
                        .navigationTitle("Connection Help")
                }
                Button("Remove Registered Mac", role: .destructive) { confirmReset = true }
            }
        }
        .alert("Remove this Mac?", isPresented: $confirmReset) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Mac", role: .destructive) {
                link.forgetMac()
                if !link.isPaired { dismiss() }
            }
        } message: {
            Text("To connect again, you’ll need a USB data cable and a new registration code. If updates paused, try Connection Help first.")
        }
    }
}

struct DashboardMetricRow: View {
    let title: String
    let value: String
    var accessibilityTitle: String? = nil
    var textStyle: Font.TextStyle = .callout
    var valueStyle: Font.TextStyle? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var primaryRowHeight: CGFloat = 28

    private var keepsPrimaryValueOnOneLine: Bool {
        valueStyle != nil && dynamicTypeSize <= .large
    }

    var body: some View {
        Group {
            if keepsPrimaryValueOnOneLine {
                inline
            } else {
                ViewThatFits(in: .horizontal) {
                    inline
                    VStack(alignment: .leading, spacing: 2) {
                        let parts = value.components(separatedBy: " / ")
                        if dynamicTypeSize.isAccessibilitySize, parts.count == 2 {
                            // The slash can occupy a line by itself at large sizes.
                            // Keep one spoken reading, but label each visible amount.
                            Text((accessibilityTitle ?? title) == "Disk Free / Total" ? "Disk Free" : "Memory Used")
                                .foregroundStyle(DeviceFinish.screenInk)
                            amount(parts[0]).fixedSize(horizontal: false, vertical: true)
                            Text("Total").foregroundStyle(DeviceFinish.screenInk)
                            amount(parts[1]).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(title).foregroundStyle(DeviceFinish.screenInk)
                            number.fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .font(.system(textStyle))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityValue(value)
        .accessibilityIdentifier("metric-\(accessibilityTitle ?? title)")
    }

    private var inline: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(DeviceFinish.screenInk).fixedSize()
            Spacer(minLength: 10)
            number
                .lineLimit(1)
                .minimumScaleFactor(keepsPrimaryValueOnOneLine ? 0.78 : 1)
                .fixedSize(horizontal: !keepsPrimaryValueOnOneLine, vertical: false)
        }
        .frame(minHeight: keepsPrimaryValueOnOneLine ? primaryRowHeight : nil)
    }

    private var number: some View {
        amount(value)
    }

    private func amount(_ value: String) -> some View {
        // Keep each formatted quantity together when used and total wrap onto two lines.
        let quantities = value.components(separatedBy: " / ")
        return Text(quantities.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: " / "))
            .font(.system(valueStyle ?? textStyle, design: valueStyle == nil ? .monospaced : .default).weight(.semibold))
            .monospacedDigit()
    }
}

extension MacAction {
    var title: String {
        switch self {
        case .openFolder: "Open Folder"
        case .showWindows: "Show All Windows"
        case .captureScreen: "Capture Screen"
        }
    }

    var icon: String {
        switch self {
        case .openFolder: "folder"
        case .showWindows: "rectangle.3.group"
        case .captureScreen: "camera"
        }
    }
}

private extension ActionQueue.Feedback {
    func title(for action: MacAction) -> String {
        switch self {
        case .sending: "Waiting for the Mac…"
        case .result(.completed):
            switch action {
            case .openFolder: "Folder opened on Mac."
            case .showWindows: "Mission Control opened."
            case .captureScreen: "Screenshot saved on Mac."
            }
        case .result(.screenRecordingDenied): "Allow screen recording on your Mac to take a screenshot."
        case .result(.failed): "\(action.title) failed. Check MacLounge on your Mac."
        case .unconfirmed: "MacLounge could not confirm \(action.title)."
        }
    }
}

/// Hides a view from VoiceOver only while `hidden` is set. An explicit `accessibilityHidden(false)` would override
/// the readings card's hidden layer and expose both CPU and Memory graphs at once.
private struct HiddenFromVoiceOver: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden {
            content.accessibilityHidden(true)
        } else {
            content
        }
    }
}

/// The dashboard's menu. Its rows are read when it opens, from the state as it is then, and the menu object itself
/// stays the same across updates, so an open menu is never swapped out under the user's finger.
private struct ManagementMenu: UIViewRepresentable {
    struct Rows {
        var live: Bool
        var actionPending: Bool
        var canInviteCat: Bool
        var hasRoom: Bool
        var largeText: Bool
        var classic: Bool
    }

    enum Choice {
        case page(DashboardView.ManagementPage)
        case toggleClassic
        case action(MacAction)
        case invite
    }

    let ink: Color
    let rows: () -> Rows
    let choose: (Choice) -> Void

    final class Coordinator {
        var rows: () -> Rows
        var choose: (Choice) -> Void

        init(rows: @escaping () -> Rows, choose: @escaping (Choice) -> Void) {
            self.rows = rows
            self.choose = choose
        }

        func elements() -> [UIMenuElement] {
            let now = rows()
            let pick = choose
            func item(_ title: String, _ icon: String, disabled: Bool = false, _ choice: Choice) -> UIAction {
                UIAction(title: title, image: UIImage(systemName: icon), attributes: disabled ? .disabled : []) { _ in
                    pick(choice)
                }
            }
            let actionsOff = !now.live || now.actionPending
            var out: [UIMenuElement] = [
                item("Mac Agent", "sparkles", .page(.agent)),
                UIMenu(title: "Mac Actions", image: UIImage(systemName: "macwindow"),
                       children: MacAction.allCases.map { item($0.title, $0.icon, disabled: actionsOff, .action($0)) }),
                item("Invite to Your Mac", "pawprint", disabled: !now.canInviteCat, .invite),
            ]
            if now.hasRoom, !now.largeText {
                out.append(item(now.classic ? "Living Room" : "Classic Dashboard", "rectangle.2.swap", .toggleClassic))
            }
            if now.classic || !now.hasRoom || now.largeText {
                out.append(item("Decorate Lounge", "paintbrush", .page(.decorate)))
            }
            out.append(item("Settings", "gearshape", .page(.settings)))
            return out
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(rows: rows, choose: choose) }

    func makeUIView(context: Context) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "ellipsis")
        configuration.contentInsets = .zero
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body)
        let button = UIButton(configuration: configuration)
        let coordinator = context.coordinator
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { completion in
            completion(coordinator.elements())
        }])
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = "MacLounge Menu"
        button.accessibilityIdentifier = "managementMenu"
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
            button.setContentHuggingPriority(.required, for: axis)
            button.setContentCompressionResistancePriority(.required, for: axis)
        }
        return button
    }

    // The same 44 point square the SwiftUI label had, whatever height the header row offers.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        CGSize(width: 44, height: 44)
    }

    func updateUIView(_ button: UIButton, context: Context) {
        // The closures change with every update; the menu does not.
        context.coordinator.rows = rows
        context.coordinator.choose = choose
        button.tintColor = UIColor(ink)
    }
}
