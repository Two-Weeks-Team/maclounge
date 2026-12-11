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
    var opacity: Double = 1

    var name: String { "\(pose.rawValue)-\(frame)" }
}

/// Timings follow the approved rest-and-blink, standing-up and walking references.
enum CatChoreography {
    static let departure: TimeInterval = rise + walk
    static let homecoming: TimeInterval = walk + settle
    static let petting: TimeInterval = 2.6
    /// Reduce Motion replaces travel with a short still pose.
    static let still: TimeInterval = 0.6

    static let resting = CatSprite(pose: .repose, frame: 0)
    private static let home: CGFloat = 0.509
    private static let rise: TimeInterval = 1.0
    private static let settle: TimeInterval = 1.4
    private static let stride: TimeInterval = 0.141
    /// Two full walk cycles. The walk ends on the frame it started with.
    private static let steps = 12
    private static let walk = stride * Double(steps + 1)

    /// Ground travel, in walk-frame pixels, from each walk frame to the next. Between changes the cat
    /// holds still, so no paw slides. At each change the paw that touches the floor in both frames keeps
    /// its place: the front paw from frame 1 to 2 and 2 to 3, both hind paws from 4 to 5 and 5 to 0.
    /// From 3 to 4 every planted paw lifts, so the cat does not travel. From 0 to 1 no paw touches the
    /// floor in both frames, and the advance keeps the pace even.
    static let advance: [CGFloat] = [14, 16, 26.5, 0, 20.5, 15.5]
    /// Converts walk-frame pixels to fractions of the room.
    private static let walkPixel = CatSprite.Pose.walk.width / 370

    /// How far the cat has walked after `count` frame changes, as a fraction of the room.
    static func travel(after count: Int) -> CGFloat {
        (0..<count).reduce(0) { $0 + advance[$1 % advance.count] } * walkPixel
    }

    private static func frame(at time: TimeInterval, _ cue: [(until: TimeInterval, frame: Int)]) -> Int {
        (cue.first { time < $0.until } ?? cue[cue.count - 1]).frame
    }

    /// Lifts the head, opens the blue eyes, closes them slowly and settles again.
    static func petting(at time: TimeInterval) -> [CatSprite] {
        let index = frame(at: time, [(0.1, 0), (0.24, 1), (0.40, 2), (1.1, 3), (1.25, 4), (1.42, 5), (1.6, 4),
                                     (2.14, 3), (2.28, 2), (2.43, 1), (2.6, 0)])
        return [CatSprite(pose: .repose, frame: index)]
    }

    /// The walk frame and its place on the floor. Each frame holds its place until the next one.
    static func walking(at time: TimeInterval, from start: CGFloat) -> CatSprite {
        let count = min(steps, max(0, Int(time / stride)))
        return CatSprite(pose: .walk, frame: count % 6, center: start + travel(after: count))
    }

    /// Pushes up on the forepaws, stands, and walks out to the right.
    static func leaving(at time: TimeInterval) -> [CatSprite] {
        if time < rise {
            let index = frame(at: time, [(0.14, 0), (0.40, 1), (0.66, 2), (1.0, 3)])
            return blend(from: resting, to: CatSprite(pose: .rise, frame: index), progress: time / 0.14)
        }
        let walked = time - rise
        guard walked < walk else { return [] }
        var step = walking(at: walked, from: home)
        // The last two frames fade out where the cat leaves the room.
        step.opacity = min(1, (walk - walked) / (2 * stride))
        return blend(from: CatSprite(pose: .rise, frame: 3), to: step, progress: walked / 0.12)
    }

    /// Walks in from the left, still facing the way the approved art faces, sits up, turns to the
    /// front and rests the chin on the forepaws.
    static func coming(at time: TimeInterval) -> [CatSprite] {
        if time < walk {
            var step = walking(at: time, from: home - travel(after: steps))
            step.opacity = min(1, (time + stride / 2) / (2 * stride))
            return [step]
        }
        let sitting = time - walk
        if sitting < 0.74 {
            let index = frame(at: sitting, [(0.18, 3), (0.38, 2), (0.56, 1), (0.74, 0)])
            return blend(from: CatSprite(pose: .walk, frame: 0), to: CatSprite(pose: .rise, frame: index),
                         progress: sitting / 0.12)
        }
        let index = frame(at: sitting, [(0.9, 3), (1.06, 2), (1.22, 1), (1.4, 0)])
        return blend(from: CatSprite(pose: .rise, frame: 0), to: CatSprite(pose: .repose, frame: index),
                     progress: (sitting - 0.74) / 0.14)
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
    @State private var earFlick = false

    var body: some View {
        if let image = CatFrames.image(sprite.name) {
            let width = photo.width * sprite.pose.width
            let height = width * image.size.height / image.size.width
            picture(image)
                .frame(width: width, height: height)
                .shadow(color: Color(red: 0.29, green: 0.15, blue: 0.12).opacity(0.42), radius: 3, y: 3)
                .opacity(sprite.opacity)
                .offset(x: photo.minX + photo.width * sprite.center - width / 2,
                        y: photo.minY + photo.height * sprite.pose.floor - height)
                .task(id: breathing) { await flickEarNowAndThen() }
        }
    }

    /// Now and then the resting cat flicks its raised ear, once or twice.
    private func flickEarNowAndThen() async {
        guard breathing else { return }
        while !Task.isCancelled {
            guard (try? await Task.sleep(for: .seconds(Double.random(in: 6...11)))) != nil else { return }
            for _ in 0..<(Bool.random() ? 2 : 1) {
                withAnimation(.easeOut(duration: 0.08)) { earFlick = true }
                guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
                withAnimation(.easeInOut(duration: 0.22)) { earFlick = false }
                guard (try? await Task.sleep(for: .milliseconds(380))) != nil else { return }
            }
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
                    // The raised ear on the resting pose pricks up and turns a little, from its base.
                    Image(uiImage: image)
                        .resizable()
                        .mask {
                            GeometryReader { box in
                                Ellipse()
                                    .frame(width: box.size.width * 0.17, height: box.size.height * 0.19)
                                    .position(x: box.size.width * 0.447, y: box.size.height * 0.40)
                                    .blur(radius: 1.5)
                            }
                        }
                        .scaleEffect(x: 1, y: earFlick ? 1.07 : 1, anchor: UnitPoint(x: 0.43, y: 0.47))
                        .rotationEffect(.degrees(earFlick ? -5 : 0), anchor: UnitPoint(x: 0.43, y: 0.47))
                        .accessibilityHidden(true)
                }
            }
    }
}

/// A message the cat shows once at home, such as a new storage suggestion.
struct CatAnnouncement: Equatable {
    let id: UUID
    let text: String
}

struct LoungeScene: View {
    let theme: LoungeTheme
    let visit: PhoneVisit
    let canInvite: Bool
    let invite: () -> Void
    let callHome: () -> Void
    var announcement: CatAnnouncement? = nil

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var pettedAt: Date?
    @State private var notice: String?
    @State private var announced: UUID?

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
            case .home: announceIfHome()
            default: break
            }
        }
        .onChange(of: announcement) { _, _ in announceIfHome() }
        .task(id: notice) {
            guard notice != nil, (try? await Task.sleep(for: .seconds(8))) != nil else { return }
            notice = nil
        }
    }

    private var reduceMotion: Bool { systemReduceMotion || MotionPreference.forcedReduction }

    /// Shows a new announcement once the cat is on the cushion, after any visit it started.
    private func announceIfHome() {
        guard visit.stage == .home, let announcement, announcement.id != announced else { return }
        announced = announcement.id
        notice = announcement.text
    }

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
        case .failed: "Your Mac could not show the cat, so it came home."
        case .notSaved: "MacLounge could not save the visit, so the cat stayed home."
        case .unanswered: "Your Mac did not answer. Update MacLounge on your Mac."
        case .unconfirmed: "MacLounge could not confirm the visit."
        case .visited, .cancelled, nil: nil
        }
    }
}

struct DecorateLoungeView: View {
    @Binding var theme: LoungeTheme
    /// While the cat visits the Mac the previews show the empty room, like the home screen.
    var catIsHome = true

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(LoungeTheme.allCases) { option in
                    Button {
                        theme = option
                    } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            LoungeRoom(theme: option, sprites: catIsHome ? [CatChoreography.resting] : [])
                                .aspectRatio(4 / 3, contentMode: .fit)
                                .overlay(alignment: .topLeading) {
                                    Text("Preview")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(DeviceFinish.caseInk)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(.regularMaterial, in: .capsule)
                                        .padding(10)
                                        .accessibilityHidden(true)
                                }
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
                    .accessibilityHint("Room preview.")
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
