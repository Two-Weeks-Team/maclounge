import MacLoungeKit
import SwiftUI

struct DashboardView: View {
    @ObservedObject var link: PhoneLink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected = MacAction.openFolder
    @State private var historyRange = HistoryRange.defaultRange
    @State private var confirmReset = false

    var body: some View {
        GeometryReader { viewport in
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
                        controls(width: min(viewport.size.width - 32, 460) - 4, height: viewport.size.height)
                    } else {
                        pairing
                    }
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, minHeight: link.isPaired ? viewport.size.height : 0, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .clipped()
        .background(SatinMetal().ignoresSafeArea())
        .confirmationDialog("Remove this Mac?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Remove Mac", role: .destructive) { link.forgetMac() }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "cable.connector")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
            Text("MacLounge")
                .font(.system(.headline, design: .rounded).weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if link.isPaired {
                Menu {
                    Button("Remove Registered Mac", role: .destructive) { confirmReset = true }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Registration Settings")
            }
        }
        .frame(minHeight: 32)
        .padding(.leading, 5)
        .foregroundStyle(DeviceFinish.caseInk)
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 13) {
            StatusApple(cpu: nil, staticColors: true)
                .frame(width: 54, height: 54)
                .accessibilityHidden(true)
            Text("Register Your Mac")
                .font(.title.bold())
            Text("Connect your iPhone with a USB cable and open MacLounge on your Mac.")
                .foregroundStyle(DeviceFinish.screenInk)
                .fixedSize(horizontal: false, vertical: true)
            if let code = link.pairingCode {
                Text(code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                    .foregroundStyle(DeviceFinish.signal)
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    .accessibilityIdentifier("pairingCode")
                Text("Enter this code on your Mac within two minutes.")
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
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Label(statusTitle, systemImage: link.status == .live ? "cable.connector" : "clock")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(link.status == .live ? DeviceFinish.signal : DeviceFinish.warning)
                        .accessibilityIdentifier("linkStatus")
                    if link.status == .stale {
                        Text("Showing the last received readings.")
                            .font(.caption)
                            .foregroundStyle(DeviceFinish.screenInk)
                    }
                    if let feedback = link.actionQueue.feedback {
                        Text(feedback.title)
                            .font(.caption)
                            .foregroundStyle(DeviceFinish.screenInk)
                            .accessibilityIdentifier("actionFeedback")
                    }
                }
                Spacer(minLength: 4)
                StatusApple(cpu: link.metrics?.cpuPercent, staticColors: reduceMotion || link.status != .live)
                    .frame(width: 44, height: 42)
                    .accessibilityHidden(true)
            }

            MetricsCard(
                history: link.metricsHistory,
                cpuValue: cpu,
                memoryValue: memory,
                pressure: link.metrics?.memoryPressure,
                diskFree: link.metrics?.diskFree.map { capacity($0) },
                diskTotal: link.metrics?.diskTotal.map { capacity($0) },
                range: $historyRange
            )
        }
        .lcdPanel()
    }

    private func controls(width: CGFloat, height: CGFloat) -> some View {
        let diameter = min(width * 0.85, max(176, height * 0.39), 312)
        return VStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    favoritesHeading
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    selectedAction
                        .fixedSize(horizontal: true, vertical: false)
                }

                VStack(alignment: .leading, spacing: 4) {
                    favoritesHeading
                    selectedAction
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(DeviceFinish.caseInk)

            wheelDeck(width: width, diameter: diameter)
        }
        .padding(.horizontal, 2)
    }

    private var favoritesHeading: some View {
        Text("Favorites")
            .font(.caption.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private var selectedAction: some View {
        Text(selected.title)
            .font(.callout.weight(.semibold))
            .accessibilityIdentifier("selectedAction")
    }

    private func wheelDeck(width: CGFloat, diameter: CGFloat) -> some View {
        let keyInset = min(8, max(0, (width - 304) / 4))
        return ControlWheel(
            size: diameter,
            selectedAction: selected,
            canRun: link.status == .live && !link.actionQueue.isPending,
            running: link.actionQueue.isPending,
            select: move,
            run: { link.request(selected) }
        )
        .frame(width: width, height: diameter)
        .overlay(alignment: .topLeading) {
            favoriteKey(.openFolder).padding(.top, keyInset)
        }
        .overlay(alignment: .topTrailing) {
            favoriteKey(.captureScreen).padding(.top, keyInset)
        }
        .overlay(alignment: .bottomLeading) {
            favoriteKey(.showWindows).padding(.bottom, keyInset)
        }
    }

    private func favoriteKey(_ action: MacAction) -> some View {
        Button { selected = action } label: {
            Image(systemName: action.icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 27)
        }
        .buttonStyle(FavoriteKeyStyle(selected: selected == action))
        .accessibilityLabel(action.title)
        .accessibilityAddTraits(selected == action ? .isSelected : [])
        .accessibilityIdentifier(action.rawValue)
    }

    private func move(_ offset: Int) {
        let actions = MacAction.allCases
        guard let index = actions.firstIndex(of: selected) else { return }
        selected = actions[(index + offset + actions.count) % actions.count]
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
                        Text(title).foregroundStyle(DeviceFinish.screenInk)
                        number.fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .font(.system(textStyle))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle ?? title)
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
        Text(value)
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
    var title: String {
        switch self {
        case .sending: "Waiting for the Mac…"
        case .result(.completed): "Action completed."
        case .result(.screenRecordingDenied): "Allow screen recording on your Mac to take a screenshot."
        case .result(.failed): "The action failed. Check MacLounge on your Mac."
        case .unconfirmed: "MacLounge could not confirm the result."
        }
    }
}
