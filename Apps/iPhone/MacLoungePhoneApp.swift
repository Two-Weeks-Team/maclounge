import MacLoungeKit
import SwiftUI
import UIKit

@main
struct MacLoungePhoneApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestCafe") {
                CafeTestHost()
            } else {
                PhoneHome()
            }
            #else
            PhoneHome()
            #endif
        }
    }
}

private struct PhoneHome: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var link = PhoneLink()
    @State private var cafe = CafeVisit()

    var body: some View {
        DashboardView(link: link, weeklySource: link.weekly, cafe: cafe)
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
            #if DEBUG && targetEnvironment(simulator)
            .onChange(of: link.cacheOffer?.id) { _, _ in
                if ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestCafeRoom"),
                   let offer = link.cacheOffer {
                    cafe.bindTestRoom(.init(offer: offer, session: link.cacheChoice.session))
                }
            }
            #endif
            .task {
                while !Task.isCancelled {
                    link.tick()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }
}
