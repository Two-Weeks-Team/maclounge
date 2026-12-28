import MacLoungeKit
import SwiftUI
import UIKit

@main
struct MacLoungePhoneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var link = PhoneLink()

    var body: some Scene {
        WindowGroup {
            DashboardView(link: link, weeklySource: link.weekly)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    guard phase != .inactive else {
                        link.weekly.interrupt()
                        link.interruptReadGap()
                        return
                    }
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
