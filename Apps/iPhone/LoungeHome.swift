import Combine
import MacLoungeKit
import SwiftUI
import UIKit

/// Visit timings. The phone and the Mac agree on how long leaving and coming home take, whatever the room.
enum CatChoreography {
    static let departure: TimeInterval = 2.833
    static let homecoming: TimeInterval = 3.233
    /// Reduce Motion replaces travel with a short still pose.
    static let still: TimeInterval = 0.6
}

final class MotionPreference: ObservableObject {
    // A per-app override can become available after activation without changing
    // SwiftUI's environment. Re-read UIKit at use time, including on redraw.
    let objectWillChange: AnyPublisher<Void, Never>

    @MainActor init() {
        let center = NotificationCenter.default
        objectWillChange = center.publisher(for: UIAccessibility.reduceMotionStatusDidChangeNotification)
            .merge(with: center.publisher(for: UIApplication.didBecomeActiveNotification))
            .receive(on: DispatchQueue.main)
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    #if DEBUG
    static let holdsBox = ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestHoldBoxRest")
    #endif

    /// Simulate an app-specific preference in UI tests without changing the simulator.
    @MainActor var appReduceMotion: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestReduceMotion") { return true }
        #endif
        return UIAccessibility.isReduceMotionEnabled
    }

    /// UI tests read where the cat is drawn from a small element only they ask for.
    static let showsCatPosition: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestShowsCatPosition")
        #else
        false
        #endif
    }()

    /// UI tests that check the resting cat keep it on the cushion instead of following its routine.
    static let catStaysOnCushion: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestCatStaysOnCushion")
        #else
        false
        #endif
    }()
}

/// A message the cat shows once at home, such as a new storage suggestion.
struct CatAnnouncement: Equatable {
    let id: UUID
    let text: String
}

/// What the room says after a visit that did not go as planned.
enum VisitNotice {
    static func text(for outcome: PhoneVisit.Outcome?) -> String? {
        switch outcome {
        case .declined: "Your Mac is busy, so the cat came home."
        case .failed: "Your Mac could not show the cat, so it came home."
        case .notSaved: "MacLounge could not save the visit, so the cat stayed home."
        case .unanswered: "Your Mac did not answer. Update MacLounge on your Mac."
        case .unconfirmed: "MacLounge could not confirm the visit."
        case .visited, .cancelled, nil: nil
        }
    }
}

/// Decorating happens on the Mac. This page shows the room the iPhone has and where to change it.
struct DecorateLoungeView: View {
    let layout: LoungeLayout
    /// Whether the room came from the Mac rather than the standard or earlier room.
    let fromMac: Bool
    var storageProblem: PhoneLoungeKeeper.StorageProblem?

    private var roomSource: String {
        switch storageProblem {
        case .unreadable: "This iPhone couldn’t read its saved room. MacLounge will try again when connected."
        case .damaged: "This iPhone’s saved room is damaged. Connect to restore it from your Mac. If it doesn’t return, check iPhone storage and save a room in Decorate Lounge on your Mac."
        case .unsaved: "This iPhone couldn’t save the new room. Check available storage. MacLounge will try again when connected."
        case nil: fromMac ? "This room was saved on your Mac." : "Your Mac has not sent a room yet."
        }
    }
    /// While the cat visits the Mac the preview shows the room without it, like the home screen.
    var catIsHome = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let art = LoungeArt.shared {
                    LoungeRoomLayers(art: art, layout: layout) { size in
                        if catIsHome { art.restingCat(in: layout, size: size) }
                    }
                    .clipShape(.rect(cornerRadius: 16))
                    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.black.opacity(0.14), lineWidth: 1) }
                    .accessibilityElement()
                    .accessibilityLabel("Current room")
                    .accessibilityValue(roomDescription)
                    .accessibilityIdentifier("loungeCurrentRoom")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Label("Decorate on Your Mac", systemImage: "macbook")
                        .font(.headline)
                    Text("On the Mac, choose Decorate Lounge… from the MacLounge menu. After you save, the room arrives here the next time the iPhone and Mac connect.")
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Tap the cat to pet it. Tap the yarn ball to catch its attention, then tap again to play.")
                        .fixedSize(horizontal: false, vertical: true)
                    Text(roomSource)
                        .font(.footnote)
                        .foregroundStyle(DeviceFinish.caseInk.opacity(0.72))
                        .accessibilityIdentifier("loungeRoomSource")
                }
                .foregroundStyle(DeviceFinish.caseInk)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.96), in: .rect(cornerRadius: 16))
            }
            .frame(maxWidth: 460)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(SatinMetal().ignoresSafeArea())
    }

    private var roomDescription: String {
        let items = LoungeSpot.allCases.map { "\(layout.item(at: $0).title) on the \($0.title.lowercased())" }
        return "\(layout.theme.title). " + items.joined(separator: ", ")
    }
}
