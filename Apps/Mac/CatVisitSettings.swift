import ApplicationServices
import Intents
import Security
import SwiftUI

/// Reads whether a Focus is on, only after the person allows it in MacLounge's settings.
@MainActor
final class FocusStatus: ObservableObject {
    /// Apple's Focus status reports reliably only to apps signed with this capability.
    static let capability = "com.apple.developer.usernotifications.communication"

    /// Whether this build can read Focus at all.
    let available: Bool
    @Published private(set) var authorization: INFocusStatusAuthorizationStatus

    init() {
        available = Self.signedWithCapability()
        authorization = available ? INFocusStatusCenter.default.authorizationStatus : .notDetermined
    }

    /// Asks the system once. Called only when the person chooses to in settings.
    func requestAccess() {
        guard available else { return }
        INFocusStatusCenter.default.requestAuthorization { [weak self] status in
            Task { @MainActor in self?.authorization = status }
        }
    }

    func refresh() {
        guard available else { return }
        authorization = INFocusStatusCenter.default.authorizationStatus
    }

    /// Whether a Focus is on, or nil when MacLounge may not read it.
    var isFocused: Bool? {
        guard available, authorization == .authorized else { return nil }
        return INFocusStatusCenter.default.focusStatus.isFocused
    }

    private static func signedWithCapability() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, capability as CFString, nil) as? Bool == true
    }
}

/// Settings for when the cat may visit the Mac.
struct CatVisitSettings: View {
    @ObservedObject var link: MacLink
    @ObservedObject var focus: FocusStatus
    @State private var canReadFinder = false
    @State private var settingsUnavailable = false

    var body: some View {
        Form {
            Section {
                Toggle("Keep Cat Visits Quiet", isOn: $link.quietVisits)
                    .accessibilityIdentifier("quietVisits")
                Text("While this is on, the cat stays on the iPhone. Visits also wait while another app fills the screen in full screen or a presentation.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("Focus") {
                focusSetting
            }
            Section("Point to Files in Finder") {
                Label(canReadFinder ? "Accessibility access allowed" : "Accessibility access off",
                      systemImage: canReadFinder ? "checkmark.circle" : "lock")
                    .accessibilityIdentifier("finderPointingAccess")
                Text("Choose Show in Finder and keep Finder in front while the cat points. MacLounge uses Accessibility to locate the selected file. You can still reveal files without this permission.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Accessibility Settings…") {
                    let path = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"
                    settingsUnavailable = URL(string: path).map { !NSWorkspace.shared.open($0) } ?? true
                }
                if settingsUnavailable {
                    Text("In System Settings, open Privacy & Security, then Accessibility.")
                        .font(.footnote)
                }
                if !canReadFinder {
                    Button("Show MacLounge in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 440)
        .onAppear {
            canReadFinder = AXIsProcessTrusted()
            focus.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            canReadFinder = AXIsProcessTrusted()
            focus.refresh()
        }
    }

    @ViewBuilder
    private var focusSetting: some View {
        if !focus.available {
            Text("This version of MacLounge cannot read Focus. To keep the cat away during a Focus, turn on Keep Cat Visits Quiet.")
                .foregroundStyle(.secondary)
        } else {
            switch focus.authorization {
            case .authorized:
                Toggle("Stay Quiet During Focus", isOn: $link.quietDuringFocus)
                    .accessibilityIdentifier("quietDuringFocus")
            case .notDetermined:
                Text("MacLounge can keep the cat on the iPhone while a Focus is on. It asks once, and reads only whether a Focus is on.")
                    .foregroundStyle(.secondary)
                Button("Allow MacLounge to Read Focus…") { focus.requestAccess() }
                    .accessibilityIdentifier("allowFocus")
            default:
                Text("MacLounge may not read Focus. You can allow it in System Settings under Privacy & Security. Until then, use Keep Cat Visits Quiet.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
