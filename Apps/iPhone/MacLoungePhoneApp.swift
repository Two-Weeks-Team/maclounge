import MacLoungeKit
import SwiftUI
import UIKit

@main
struct MacLoungePhoneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var link = PhoneLink()

    var body: some Scene {
        WindowGroup {
            DashboardView(link: link)
                .preferredColorScheme(.light)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    guard phase != .inactive else { return }
                    let isActive = phase == .active
                    link.setForeground(isActive)
                    UIApplication.shared.isIdleTimerDisabled = isActive
                }
                .task {
                    while !Task.isCancelled {
                        link.tick()
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
        }
    }
}
