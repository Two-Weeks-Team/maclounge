import AppKit
import CoreGraphics
import SwiftUI

struct ScreenRecordingSettings: View {
    private static let systemSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture"
    )!

    @State private var accessAllowed = false
    @State private var showSettingsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Screen Recording").font(.title2.bold())

            Label(accessAllowed ? "Access allowed" : "Access not allowed",
                  systemImage: accessAllowed ? "checkmark.circle" : "lock")
                .font(.headline)

            Text("MacLounge needs screen recording access to save a screenshot when you choose Capture Screen on your iPhone.")

            Button("Open Screen Recording Settings") {
                showSettingsError = !NSWorkspace.shared.open(Self.systemSettingsURL)
            }
            .buttonStyle(.borderedProminent)

            if !accessAllowed {
                Text("Turn on MacLounge in System Settings. If it’s missing, click Add (+) and select the MacLounge app. Authenticate if prompted, then quit and reopen MacLounge if macOS asks.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Button("Request Access") {
                        _ = CGRequestScreenCaptureAccess()
                        updateAccess()
                    }
                    Button("Show MacLounge in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 460, alignment: .leading)
        .onAppear(perform: updateAccess)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            updateAccess()
        }
        .alert("Couldn’t Open Screen Recording Settings", isPresented: $showSettingsError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("In System Settings, open Privacy & Security and select Screen & System Audio Recording.")
        }
    }

    private func updateAccess() {
        accessAllowed = CGPreflightScreenCaptureAccess()
    }
}
