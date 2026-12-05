import MacLoungeKit
import SwiftUI

struct DashboardView: View {
    @ObservedObject var link: PhoneLink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected = MacAction.openFolder
    @State private var historyRange = HistoryRange.defaultRange
    @State private var confirmReset = false

    var body: some View {
        ScrollView {
            VStack(spacing: 13) {
                header
                if let error = link.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(DeviceFinish.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if link.isPaired {
                    display
                    controls
                } else {
                    pairing
                }
            }
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: 32)
                    .fill(DeviceFinish.caseSurface)
                    .overlay {
                        RoundedRectangle(cornerRadius: 32)
                            .strokeBorder(DeviceFinish.edgeLight, lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.50), radius: 18, y: 10)
            }
            .frame(maxWidth: 460)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
        }
        .clipped()
        .background(DeviceFinish.backdrop.ignoresSafeArea())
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
            PixelApple(cpu: nil, staticColors: true)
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
                VStack(alignment: .leading, spacing: 3) {
                    Text("Memory Pressure")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DeviceFinish.screenInk)
                    HStack(spacing: 6) {
                        Image(systemName: pressureSymbol).accessibilityHidden(true)
                        Text(link.metrics?.memoryPressure?.displayName ?? "Unavailable")
                    }
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(pressureColor)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(link.metrics?.memoryPressure?.displayName ?? "Unavailable")
                    .accessibilityIdentifier("pressureStatus")
                }
                .accessibilityElement(children: .contain)
                Spacer(minLength: 4)
                PixelApple(cpu: link.metrics?.cpuPercent, staticColors: reduceMotion || link.status != .live)
                    .frame(width: 42, height: 42)
                    .accessibilityHidden(true)
            }
            Label(statusTitle, systemImage: link.status == .live ? "cable.connector" : "clock")
                .font(.caption.weight(.semibold))
                .foregroundStyle(link.status == .live ? DeviceFinish.signal : DeviceFinish.warning)
                .accessibilityIdentifier("linkStatus")
            if link.status == .stale {
                Text("Showing the last received readings.")
                    .font(.caption)
                    .foregroundStyle(DeviceFinish.screenInk)
            }

            MemoryHistoryView(history: link.memoryHistory, range: $historyRange)

            VStack(spacing: 5) {
                metric("CPU", value: cpu)
                metric("Memory", value: memory, accessibilityTitle: "Memory Used / Total")
                metric("Disk Free", value: capacity(link.metrics?.diskFree))
            }
            .padding(.top, 2)
            if let feedback = link.actionQueue.feedback {
                Divider()
                Text(feedback.title)
                    .font(.caption)
                    .foregroundStyle(DeviceFinish.screenInk)
                    .accessibilityIdentifier("actionFeedback")
            }
        }
        .lcdPanel()
    }

    private var controls: some View {
        VStack(spacing: 9) {
            HStack {
                Text("Favorites")
                    .font(.caption.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(selected.title)
                    .font(.callout.weight(.semibold))
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("selectedAction")
            }
            .foregroundStyle(DeviceFinish.caseInk)

            HStack(spacing: 8) {
                ForEach(MacAction.allCases) { action in
                    Button { selected = action } label: {
                        Image(systemName: action.icon)
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(FavoriteKeyStyle(selected: selected == action))
                    .accessibilityLabel(action.title)
                    .accessibilityAddTraits(selected == action ? .isSelected : [])
                    .accessibilityIdentifier(action.rawValue)
                }
            }
            ControlWheel(
                selectedAction: selected,
                canRun: link.status == .live && !link.actionQueue.isPending,
                running: link.actionQueue.isPending,
                select: move,
                run: { link.request(selected) }
            )
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 3)
    }

    private func move(_ offset: Int) {
        let actions = MacAction.allCases
        guard let index = actions.firstIndex(of: selected) else { return }
        selected = actions[(index + offset + actions.count) % actions.count]
    }

    private var statusTitle: String {
        switch link.status {
        case .waiting: "Waiting for USB"
        case .live: "Connected via USB"
        case .stale: "Updates Paused"
        }
    }

    private var pressureColor: Color {
        link.metrics?.memoryPressure?.displayColor ?? DeviceFinish.screenInk
    }

    private var pressureSymbol: String {
        switch link.metrics?.memoryPressure {
        case .normal: "circle.fill"
        case .warning: "exclamationmark.circle.fill"
        case .critical: "exclamationmark.triangle.fill"
        case nil: "circle.dashed"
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

    private func metric(_ title: String, value: String, accessibilityTitle: String? = nil) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).foregroundStyle(DeviceFinish.screenInk).fixedSize()
                Spacer(minLength: 14)
                number(value).fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(DeviceFinish.screenInk)
                number(value).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityValue(value)
        .accessibilityIdentifier("metric-\(accessibilityTitle ?? title)")
    }

    private func number(_ value: String) -> some View {
        Text(value)
            .font(.system(.callout, design: .monospaced).weight(.semibold))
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
