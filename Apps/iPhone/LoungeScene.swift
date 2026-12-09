import MacLoungeKit
import SwiftUI
import UIKit

enum LoungeTheme: String, CaseIterable, Identifiable {
    case terracotta, sage

    var id: Self { self }
    var title: String { rawValue.capitalized }
    var artwork: String { "Lounge\(title)" }
}

/// One cat picture placed on the room photo. Positions are fractions of the room photo.
struct CatSprite: Equatable {
    enum Pose: String {
        case repose, rise, walk

        /// Width as a fraction of the room and the floor line under the paws.
        var width: CGFloat {
            switch self {
            case .repose: 0.519
            case .rise: 0.60
            case .walk: 0.62
            }
        }

        var floor: CGFloat {
            switch self {
            case .repose: 0.677
            case .rise: 0.676
            case .walk: 0.68
            }
        }
    }

    var pose: Pose
    var frame: Int
    var center: CGFloat = 0.509
    var mirrored = false
    var opacity: Double = 1

    var name: String { "\(pose.rawValue)-\(frame)" }
}

/// Timings follow the approved rest-and-blink, standing-up and walking references.
enum CatChoreography {
    static let departure: TimeInterval = 3.0
    static let homecoming: TimeInterval = 3.4
    static let petting: TimeInterval = 2.6
    /// Reduce Motion replaces travel with a short still pose.
    static let still: TimeInterval = 0.6

    static let resting = CatSprite(pose: .repose, frame: 0)
    private static let door: CGFloat = 0.839
    private static let stride: TimeInterval = 0.141

    private static func frame(at time: TimeInterval, _ cue: [(until: TimeInterval, frame: Int)]) -> Int {
        (cue.first { time < $0.until } ?? cue[cue.count - 1]).frame
    }

    /// Lifts the head, opens the blue eyes, closes them slowly and settles again.
    static func petting(at time: TimeInterval) -> [CatSprite] {
        let index = frame(at: time, [(0.1, 0), (0.24, 1), (0.40, 2), (1.1, 3), (1.25, 4), (1.42, 5), (1.6, 4),
                                     (2.14, 3), (2.28, 2), (2.43, 1), (2.6, 0)])
        return [CatSprite(pose: .repose, frame: index)]
    }

    /// Pushes up on the forepaws, stands, and walks to the doorway.
    static func leaving(at time: TimeInterval) -> [CatSprite] {
        if time < 1.0 {
            let index = frame(at: time, [(0.14, 0), (0.40, 1), (0.66, 2), (1.0, 3)])
            return blend(from: resting, to: CatSprite(pose: .rise, frame: index), progress: time / 0.14)
        }
        let walking = time - 1.0
        let progress = min(1, walking / 2.0)
        guard progress < 1 else { return [] }
        let step = CatSprite(pose: .walk, frame: Int(walking / stride) % 6, center: 0.509 + (door - 0.509) * progress,
                             opacity: min(1, (1 - progress) / 0.2))
        return blend(from: CatSprite(pose: .rise, frame: 3), to: step, progress: walking / 0.12)
    }

    /// Walks in from the doorway, turns, lowers the body and rests the chin on the forepaws.
    static func coming(at time: TimeInterval) -> [CatSprite] {
        if time < 2.0 {
            let progress = time / 2.0
            return [CatSprite(pose: .walk, frame: Int(time / stride) % 6, center: door - (door - 0.509) * progress,
                              mirrored: true, opacity: min(1, progress / 0.2))]
        }
        if time < 2.74 {
            let index = frame(at: time, [(2.18, 3), (2.38, 2), (2.56, 1), (2.74, 0)])
            let turn = CatSprite(pose: .rise, frame: index, mirrored: index != 0)
            return blend(from: CatSprite(pose: .walk, frame: 0, mirrored: true), to: turn, progress: (time - 2.0) / 0.12)
        }
        let index = frame(at: time, [(2.9, 3), (3.06, 2), (3.22, 1), (3.4, 0)])
        return blend(from: CatSprite(pose: .rise, frame: 0), to: CatSprite(pose: .repose, frame: index),
                     progress: (time - 2.74) / 0.14)
    }

    /// Cross-fades between two source pictures so the change of pose does not jump.
    private static func blend(from: CatSprite, to: CatSprite, progress: Double) -> [CatSprite] {
        guard progress < 1 else { return [to] }
        var outgoing = from
        var incoming = to
        outgoing.opacity *= 1 - max(0, progress)
        incoming.opacity *= max(0, progress)
        return [outgoing, incoming]
    }
}

enum MotionPreference {
    /// UI tests can request the Reduce Motion presentation without changing the simulator's settings.
    static let forcedReduction: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestReduceMotion")
        #else
        false
        #endif
    }()
}

@MainActor
enum CatFrames {
    private static var cache: [String: UIImage] = [:]

    static func image(_ name: String) -> UIImage? {
        if let image = cache[name] { return image }
        guard let url = Bundle.main.url(forResource: name, withExtension: "webp"),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache[name] = image
        return image
    }
}

/// The fixed room photo with the cat drawn on top of it.
struct LoungeRoom: View {
    let theme: LoungeTheme
    let sprites: [CatSprite]
    var breathing = false

    var body: some View {
        GeometryReader { space in
            let photo = Self.photoRect(in: space.size)
            ZStack(alignment: .topLeading) {
                Image(theme.artwork)
                    .resizable()
                    .frame(width: photo.width, height: photo.height)
                    .offset(x: photo.minX, y: photo.minY)
                ForEach(Array(sprites.enumerated()), id: \.offset) { _, sprite in
                    CatPicture(sprite: sprite, photo: photo, breathing: breathing && sprite == CatChoreography.resting)
                }
            }
            .frame(width: space.size.width, height: space.size.height, alignment: .topLeading)
        }
        .clipped()
    }

    /// The room photo fills the space and stays centered, like `scaledToFill`.
    static func photoRect(in size: CGSize) -> CGRect {
        let aspect: CGFloat = 4 / 3
        let width = max(size.width, size.height * aspect)
        let height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }
}

private struct CatPicture: View {
    let sprite: CatSprite
    let photo: CGRect
    let breathing: Bool
    @State private var inhale = false

    var body: some View {
        if let image = CatFrames.image(sprite.name) {
            let width = photo.width * sprite.pose.width
            let height = width * image.size.height / image.size.width
            picture(image)
                .frame(width: width, height: height)
                .scaleEffect(x: sprite.mirrored ? -1 : 1, y: 1)
                .shadow(color: Color(red: 0.29, green: 0.15, blue: 0.12).opacity(0.42), radius: 3, y: 3)
                .opacity(sprite.opacity)
                .offset(x: photo.minX + photo.width * sprite.center - width / 2,
                        y: photo.minY + photo.height * sprite.pose.floor - height)
        }
    }

    private func picture(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .overlay {
                if breathing {
                    // The flank rises and falls while the head and paws stay still.
                    Image(uiImage: image)
                        .resizable()
                        .mask {
                            LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black, location: 0.78)],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                        .scaleEffect(x: 1, y: inhale ? 1.022 : 1, anchor: UnitPoint(x: 0.69, y: 0.89))
                        .onAppear {
                            withAnimation(.easeInOut(duration: 2.1).repeatForever(autoreverses: true)) { inhale = true }
                        }
                }
            }
    }
}

struct LoungeScene: View {
    let theme: LoungeTheme
    let visit: PhoneVisit
    let canInvite: Bool
    let invite: () -> Void
    let callHome: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var pettedAt: Date?
    @State private var notice: String?

    var body: some View {
        Button {
            guard visit.stage == .home else { return }
            pettedAt = Date()
        } label: {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isMoving)) { context in
                LoungeRoom(theme: theme, sprites: sprites(at: context.date),
                           breathing: !reduceMotion && visit.stage == .home && pettedAt == nil)
            }
            .clipShape(.rect(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13).strokeBorder(.black.opacity(0.24), lineWidth: 1)
            }
            .padding(3)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .fill(.linearGradient(colors: [Color(white: 0.39), Color(white: 0.81)],
                                          startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
            }
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue("\(theme.title), \(accessibilityState)")
        .accessibilityHint(visit.stage == .home ? "Pets the cat." : "")
        .accessibilityAction(named: "Invite to Your Mac") {
            if canInvite { invite() }
        }
        .accessibilityIdentifier("loungeCat")
        .overlay(alignment: .topLeading) { caption.padding(10) }
        .task(id: pettedAt) {
            guard let petted = pettedAt else { return }
            do {
                try await Task.sleep(for: .seconds(reduceMotion ? 1.2 : CatChoreography.petting))
                if pettedAt == petted { pettedAt = nil }
            } catch {
                // A newer tap takes over the response.
            }
        }
        .onChange(of: visit.stage) { _, stage in
            switch stage {
            case .leaving: notice = nil
            case .coming: notice = Self.notice(for: visit.outcome)
            default: break
            }
        }
        .task(id: notice) {
            guard notice != nil, (try? await Task.sleep(for: .seconds(8))) != nil else { return }
            notice = nil
        }
    }

    private var reduceMotion: Bool { systemReduceMotion || MotionPreference.forcedReduction }

    private var isMoving: Bool {
        guard !reduceMotion else { return false }
        return pettedAt != nil || visit.stage == .leaving || visit.stage == .coming
    }

    private func sprites(at date: Date) -> [CatSprite] {
        let elapsed = ProcessInfo.processInfo.systemUptime - visit.stageStartedAt
        switch visit.stage {
        case .home:
            guard let pettedAt else { return [CatChoreography.resting] }
            if reduceMotion { return [CatSprite(pose: .repose, frame: 3)] }
            return CatChoreography.petting(at: date.timeIntervalSince(pettedAt))
        case .leaving:
            return reduceMotion ? [CatSprite(pose: .rise, frame: 3)] : CatChoreography.leaving(at: elapsed)
        case .away, .recalling:
            return []
        case .coming:
            return reduceMotion ? [CatSprite(pose: .rise, frame: 0)] : CatChoreography.coming(at: elapsed)
        }
    }

    private var statusText: String? {
        switch visit.stage {
        case .home: notice
        case .leaving: "Heading to your Mac…"
        case .away: visit.acknowledged ? "Visiting your Mac" : "Heading to your Mac…"
        case .recalling, .coming: notice ?? "Coming home…"
        }
    }

    @ViewBuilder
    private var caption: some View {
        if let statusText {
            HStack(spacing: 10) {
                Text(statusText)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DeviceFinish.caseInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("visitStatus")
                if visit.stage == .leaving || visit.stage == .away {
                    Button("Call Home", action: callHome)
                        .font(.footnote.weight(.semibold))
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("callHome")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, visit.stage == .leaving || visit.stage == .away ? 0 : 10)
            .background(.regularMaterial, in: .rect(cornerRadius: 12))
        }
    }

    private var accessibilityTitle: String {
        switch visit.stage {
        case .home: "Sleeping cat"
        case .leaving: "Cat leaving the cushion"
        case .away, .recalling: "Empty cushion"
        case .coming: "Cat coming home"
        }
    }

    private var accessibilityState: String {
        switch visit.stage {
        case .home: pettedAt == nil ? "resting" : "purring"
        default: statusText ?? ""
        }
    }

    static func notice(for outcome: PhoneVisit.Outcome?) -> String? {
        switch outcome {
        case .declined: "Your Mac is busy, so the cat came home."
        case .unanswered: "Your Mac did not answer. Update MacLounge on your Mac."
        case .unconfirmed: "MacLounge could not confirm the visit."
        case .visited, .cancelled, nil: nil
        }
    }
}

struct DecorateLoungeView: View {
    @Binding var theme: LoungeTheme

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(LoungeTheme.allCases) { option in
                    Button {
                        theme = option
                    } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            LoungeRoom(theme: option, sprites: [CatChoreography.resting])
                                .aspectRatio(4 / 3, contentMode: .fit)
                            HStack(spacing: 12) {
                                Text(option.title)
                                    .font(.headline)
                                Spacer()
                                Image(systemName: option == theme ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(option == theme ? .primary : .secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(14)
                        }
                        .foregroundStyle(DeviceFinish.caseInk)
                        .background(Color(white: 0.96))
                        .clipShape(.rect(cornerRadius: 16))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16).strokeBorder(.black.opacity(0.14), lineWidth: 1)
                        }
                        .contentShape(.rect(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(option == theme ? .isSelected : [])
                    .accessibilityIdentifier("loungeTheme-\(option.rawValue)")
                }
            }
            .frame(maxWidth: 460)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(SatinMetal().ignoresSafeArea())
    }
}
