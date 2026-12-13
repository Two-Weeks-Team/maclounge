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

extension LoungeArt {
    /// The parts of the manifest the cat's routine needs.
    var stage: LoungeStage {
        var clips = actions.mapValues { action in
            LoungeStage.Clip(frames: action.frames, cyclic: action.cyclic, start: action.start[0],
                             end: action.end[0], contacts: action.contacts ?? [], ground: action.ground ?? [])
        }
        #if DEBUG
        // Only lengthen the stay after the cat naturally reaches the box. XCUITest
        // may spend a minute waiting for the system menu to settle before inviting it.
        if MotionPreference.holdsBox, let rest = clips["box-rest"] {
            clips["box-rest"] = LoungeStage.Clip(frames: Int(150 * fps), cyclic: rest.cyclic,
                                                 start: rest.start, end: rest.end)
        }
        #endif
        return LoungeStage(spots: room.spots.map(\.x), clips: clips, fps: fps, walkSpeed: walk.speed)
    }
}

/// A message the cat shows once at home, such as a new storage suggestion.
struct CatAnnouncement: Equatable {
    let id: UUID
    let text: String
}

/// The room at the bottom of the home screen: the rendered room and props of the current layout, and the cat living
/// in it. Tapping the room pets the cat; the yarn ball is its own button.
struct LoungeScene: View {
    let layout: LoungeLayout
    let visit: PhoneVisit
    let canInvite: Bool
    let invite: () -> Void
    let callHome: () -> Void
    var announcement: CatAnnouncement? = nil
    let isPointingVisit: Bool
    let reduceMotion: Bool

    @State private var plan: CatPlan?
    @State private var planStart: TimeInterval = 0
    @State private var departure: CatDeparture?
    @State private var landing: LoungeStage.Landing?
    /// The last frames drawn before the plan changed, fading out over the new ones.
    @State private var fading: (frames: [CatFrame], at: TimeInterval)?
    @State private var petting: CatPetting?
    @State private var toyTappedAt: TimeInterval?
    @State private var samplingWalk = false
    @State private var notice: String?
    @State private var announced: UUID?
    #if DEBUG
    // The visit may already be away by the time XCTest returns from tapping the menu.
    @State private var testDepartureStart: TimeInterval?
    #endif

    private static let fadeTime: TimeInterval = 0.4

    var body: some View {
        Group {
            if let art = LoungeArt.shared {
                scene(art)
            } else {
                Color(white: 0.9)
            }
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
        .overlay(alignment: .topLeading) { caption.padding(10) }
        .onAppear { restartAtHome() }
        .onChange(of: reduceMotion) { _, enabled in
            guard enabled, visit.stage == .leaving else { return }
            departure?.freeze(at: now - visit.stageStartedAt, duration: visit.stageEndsAt - visit.stageStartedAt)
        }
        .onChange(of: layout.items) { oldItems, _ in rearrange(from: oldItems) }
        .onChange(of: visit.stage) { previous, stage in
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestHeldVisitClock") {
                if stage == .leaving { testDepartureStart = visit.stageStartedAt }
                if stage == .home { testDepartureStart = nil }
            }
            #endif
            switch stage {
            case .leaving:
                notice = nil
                startLeaving()
            case .coming:
                notice = isPointingVisit && visit.outcome == .declined
                    ? "The cat came home without pointing. Check Cat Visits in MacLounge settings on your Mac."
                    : Self.notice(for: visit.outcome)
            case .home:
                // The cat walks in from the right. Keep its seated pose through the first rest.
                restartAtHome(facingLeft: previous == .coming && animatesHomecoming)
                announceIfHome()
            default: break
            }
        }
        .onChange(of: announcement) { _, _ in announceIfHome() }
        .task(id: notice) {
            guard notice != nil, (try? await Task.sleep(for: .seconds(8))) != nil else { return }
            notice = nil
        }
        .task(id: petting?.at) {
            guard let started = petting?.at else { return }
            let length = petDuration
            let wait = max(0, started - now) + length
            guard (try? await Task.sleep(for: .seconds(wait))) != nil, petting?.at == started else { return }
            // The routine carries on from where the petting paused it.
            planStart += length
            petting = nil
        }
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func scene(_ art: LoungeArt) -> some View {
        GeometryReader { space in
            // The room fills the space and keeps its floor: any crop comes off the wall.
            let width = max(space.size.width, space.size.height * art.aspectRatio)
            let room = CGSize(width: width, height: width / art.aspectRatio)
            let origin = CGPoint(x: (space.size.width - width) / 2, y: space.size.height - room.height)
            // Reduce Motion keeps the clock for the cat's state, a few times a second, and draws still poses.
            let interval = samplingWalk ? CompanionCel.walkSampleInterval : 1.0 / art.fps
            TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : interval, paused: visit.stage == .away)) { _ in
                let time = now
                let frames = catFrames(art, at: time)
                ZStack(alignment: .topLeading) {
                    Button(action: pet) {
                        LoungeRoomLayers(art: art, layout: layout,
                                         showsBoxFront: frames.contains(where: \.behindBoxFront),
                                         nudges: [.toy: CGSize(width: toyNudge(at: time), height: 0)]) { size in
                            ForEach(Array(frames.enumerated()), id: \.offset) { _, frame in
                                catPicture(frame, art: art, size: size)
                            }
                        }
                        // The timeline supplies complete poses. Button release must not
                        // interpolate a change of drawing direction through zero width.
                        .transaction { transaction in
                            transaction.animation = nil
                            transaction.disablesAnimations = true
                        }
                        .frame(width: room.width, height: room.height)
                        .offset(x: origin.x, y: origin.y)
                        .frame(width: space.size.width, height: space.size.height, alignment: .topLeading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(accessibilityTitle(at: time))
                    .accessibilityValue("\(layout.theme.title), \(accessibilityState(at: time))")
                    .accessibilityHint(visit.stage == .home ? "Pets the cat." : "")
                    .accessibilityActions {
                        if canInvite { Button("Invite to Your Mac", action: invite) }
                    }
                    .accessibilityIdentifier("loungeCat")
                    toyButton(art, room: room, origin: origin)
                    if MotionPreference.showsCatPosition, let frame = frames.last {
                        // The clip and where its anchor stands, in hundredths of the room's width.
                        Text("\(frame.clip) \(Int((frame.x * 100).rounded()))")
                            .font(.system(size: 1))
                            .frame(width: 2, height: 2)
                            .opacity(0.02)
                            .accessibilityIdentifier("loungeCatPosition")
                    }
                    #if DEBUG
                    // Keep the departure pose readable after a slow menu dismissal.
                    if MotionPreference.showsCatPosition, visit.stage == .away,
                       case let .still(pose, _) = departure, let frame = pose.last {
                        Text("\(frame.clip) \(Int((frame.x * 100).rounded()))")
                            .font(.system(size: 1))
                            .frame(width: 2, height: 2)
                            .opacity(0.02)
                            .accessibilityIdentifier("loungeDeparturePose")
                    }
                    #endif
                }
                .onChange(of: frames.contains { !$0.turning && $0.clip.hasPrefix("walk-") }, initial: true) { _, walking in
                    samplingWalk = walking
                }
            }
        }
        .clipped()
    }

    @ViewBuilder
    private func catPicture(_ frame: CatFrame, art: LoungeArt, size: CGSize) -> some View {
        if let action = art.actions[frame.clip] {
            let (picture, feet) = art.cat(frame, in: size)
            ZStack(alignment: .topLeading) {
                if !action.inBox {
                    // A soft contact shadow under a cat standing on the floor.
                    Ellipse()
                        .fill(.black.opacity(0.13))
                        .frame(width: size.width * 0.17, height: size.width * 0.028)
                        .blur(radius: size.width * 0.008)
                        .position(feet)
                }
                picture
            }
            .opacity(frame.opacity)
        }
    }

    private var canPlay: Bool { visit.stage == .home && petting == nil }

    /// The yarn ball, a button of its own so VoiceOver reaches the cat and the toy separately.
    private func toyButton(_ art: LoungeArt, room: CGSize, origin: CGPoint) -> some View {
        let spot = layout.spot(of: .toy)
        let rect = art.prop(.toy).map { art.rect($0, at: spot, in: room) } ?? .zero
        let side = max(44, max(rect.width, rect.height))
        // A plain Button can drop the second rapid tap on iOS 26 and later.
        // Deliver each tap immediately while retaining a button for assistive input.
        return Color.clear
            .frame(width: side, height: side)
            .contentShape(.rect)
            .onTapGesture(perform: playWithToy)
            .accessibilityRepresentation {
                Button(action: playWithToy) { Color.clear }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Yarn ball")
            }
            .position(x: origin.x + rect.midX, y: origin.y + rect.midY)
            .disabled(!canPlay)
            .accessibilityHint(canPlay ? "Rolls the ball. Tap again to invite the cat to play." : "")
            .accessibilityIdentifier("loungeToy")
    }

    // MARK: - What the cat does

    private var stage: LoungeStage? { LoungeArt.shared?.stage }

    private func homePlan(from place: CatPlan.Place = .cushion) -> CatPlan? {
        guard let stage else { return nil }
        if MotionPreference.catStaysOnCushion { return .resting(stage, layout: layout) }
        return .home(stage, layout: layout, from: place, seed: Self.nextSeed())
    }

    /// Each new plan draws its own routine. UI tests and recordings can fix it with -MacLoungeUITestCatSeed.
    private static func nextSeed() -> UInt64 {
        #if DEBUG
        if let fixed = UserDefaults.standard.string(forKey: "MacLoungeUITestCatSeed").flatMap(UInt64.init) { return fixed }
        #endif
        return UInt64.random(in: .min ... .max)
    }

    private func restartAtHome(facingLeft: Bool = false) {
        guard visit.stage == .home else { return }
        departure = nil
        toyTappedAt = nil
        landing = nil
        plan = homePlan()
        plan?.initialRestFacesLeft = facingLeft
        planStart = now
        petting = nil
    }

    /// Where the cat is seen now: where it is being petted, the still pose's place with Reduce Motion, or where
    /// the plan has taken it.
    private var currentPlace: CatPlan.Place { visiblePlace(at: now) }

    private func visiblePlace(at time: TimeInterval) -> CatPlan.Place {
        guard let plan else { return petting?.place ?? .cushion }
        let held = petting.flatMap { $0.isVisible(at: time, reduceMotion: reduceMotion) ? $0.place : nil }
        return plan.seenPlace(at: time - planStart, petted: held, reduceMotion: reduceMotion,
                              landing: held == nil ? landing : nil)
    }

    /// A new layout: a resting cat appears on its new cushion or in its new box, and a moving cat heads on from where
    /// it stands. During a visit nothing changes until it comes home, to the latest room.
    private func rearrange(from oldItems: [LoungeItem]) {
        guard visit.stage == .home, let art = LoungeArt.shared else { return }
        let time = now
        if oldItems.firstIndex(of: .toy) != layout.spot(of: .toy).rawValue { toyTappedAt = nil }
        // If only the other props changed, finish the current motion on its
        // original path before starting the route through the rearranged room.
        let motionTime = LoungeStage.Landing.motionTime(time, pausedAt: petting?.at)
        if reduceMotion, let still = plan?.continuingStillPlay(
            at: motionTime - planStart, from: oldItems, to: layout, seed: Self.nextSeed(), landing: landing
        ) {
            landing = nil
            petting = petting?.followingEdit(in: still, at: time, reduceMotion: true)
            plan = still
            planStart = motionTime
            return
        }
        if !reduceMotion, let approach = plan?.continuingApproach(
            at: motionTime - planStart, from: oldItems, to: layout, seed: Self.nextSeed(), landing: landing
        ) {
            if approach.restart {
                fading = (catFrames(art, at: time), time)
                landing = nil
                petting = petting?.followingEdit(in: approach.plan, at: time, reduceMotion: false)
                planStart = motionTime
            }
            plan = approach.plan
            return
        }
        if !reduceMotion, let landing, motionTime < planStart, landing.keepsTarget(from: oldItems, to: layout) {
            // Keep the original timing, including petting scheduled for touchdown.
            plan = homePlan(from: landing.place)
            plan?.initialRestFacesLeft = landing.restFacesLeft
            return
        }
        if !reduceMotion,
           let resumed = plan?.continuingReach(at: motionTime - planStart, from: oldItems,
                                               to: layout, seed: Self.nextSeed()) {
            landing = nil
            plan = resumed.plan
            planStart = motionTime - resumed.elapsed
            return
        }
        if !reduceMotion, petting == nil, let frame = homeFrames(art, at: time).last,
           let remaining = art.stage.landing(from: frame, layout: layout),
           remaining.keepsTarget(from: oldItems, to: layout) {
            landing = remaining
            plan = homePlan(from: remaining.place)
            plan?.initialRestFacesLeft = remaining.restFacesLeft
            planStart = time + remaining.duration
            return
        }
        let facingLeft = homeFrames(art, at: time).last?.companion.mirrored ?? false
        if let petting {
            // The running petting task advances planStart by the original duration.
            // Rebuild only the routine that follows it, without restarting the purr.
            let kept = petting.place.keepsSeat(from: oldItems, to: layout)
            if !kept, !reduceMotion { fading = (catFrames(art, at: time), time) }
            let active = kept ? petting : petting.onFloor(at: time, from: visiblePlace(at: time))
            self.petting = active
            landing = nil
            plan = homePlan(from: active.place)
            plan?.initialRestFacesLeft = facingLeft
            planStart = active.at
            return
        }
        if !reduceMotion { fading = (catFrames(art, at: time), time) }
        let place = currentPlace
        petting = nil
        // The plan reads the new layout, which the view already has.
        landing = nil
        plan = homePlan(from: place)
        plan?.initialRestFacesLeft = facingLeft
        planStart = time
    }

    private func pet() {
        guard visit.stage == .home, petting == nil, let art = LoungeArt.shared else { return }
        let time = now
        // Only hold the current pose. The previous layout keeps fading independently.
        let pose = homeFrames(art, at: time)
        if !reduceMotion, let frame = pose.last,
           let jump = art.stage.landing(from: frame, layout: layout, forPetting: true) {
            // Finish the jump before holding a pose. The routine resumes from the landing point.
            let pending = plan?.afterPettingJump(at: time - planStart, landing: jump, layout: layout)
            landing = jump
            planStart = time + jump.duration
            plan = pending ?? homePlan(from: jump.place)
            plan?.initialRestFacesLeft = jump.restFacesLeft
            let landed = jump.frame(at: jump.duration - 0.0001) ?? frame
            petting = CatPetting(at: planStart, place: jump.place, held: [landed])
        } else {
            petting = CatPetting(at: time, place: currentPlace, held: pose)
        }
    }

    private func finishJump(_ stage: LoungeStage, at time: TimeInterval) -> CatPlan.Place {
        if !reduceMotion, let art = LoungeArt.shared, let frame = homeFrames(art, at: time).last,
           let remaining = stage.landing(from: frame, layout: layout) {
            landing = remaining
            return remaining.place
        }
        landing = nil
        return currentPlace
    }

    /// The ball wobbles and the cat answers from where it is: it turns its head toward the ball, or touches it once
    /// when it stands close to it.
    private func playWithToy() {
        guard canPlay, let stage else { return }
        let time = now
        let place = finishJump(stage, at: time)
        let facingLeft = restingLeftAfterJump(at: time)
        let chase = toyTappedAt.map { time - $0 < 4 } == true
        if chase {
            toyTappedAt = nil
            plan = .home(stage, layout: layout, from: place, toyFirst: true, seed: Self.nextSeed())
            plan?.initialRestFacesLeft = facingLeft
            planStart = time + (landing?.duration ?? 0)
            return
        }
        toyTappedAt = time
        // The answer starts from the pose on screen, so it needs no cross-fade.
        plan = .toyTapped(stage, layout: layout, from: place, staysOnCushion: MotionPreference.catStaysOnCushion,
                          seed: Self.nextSeed())
        plan?.initialRestFacesLeft = facingLeft
        planStart = time + (landing?.duration ?? 0)
    }

    private func restingLeftAfterJump(at time: TimeInterval) -> Bool {
        if let landing { return landing.restFacesLeft }
        guard let art = LoungeArt.shared else { return false }
        return homeFrames(art, at: time).last?.companion.mirrored ?? false
    }

    private func startLeaving() {
        guard let art = LoungeArt.shared else { return }
        let stage = art.stage
        let time = now
        if reduceMotion || visit.stageEndsAt < visit.stageStartedAt + CatChoreography.departure {
            departure = .still(homeFrames(art, at: time))
        } else {
            let place = finishJump(stage, at: time)
            var route = CatPlan.leaving(stage, layout: layout, from: place, duration: CatChoreography.departure)
            route.initialRestFacesLeft = restingLeftAfterJump(at: time)
            departure = .moving(route, landing: landing)
        }
        landing = nil
        petting = nil
    }

    private var petDuration: TimeInterval {
        guard let stage else { return 2.6 }
        return reduceMotion ? 1.2 : Double(stage.clips["pet"]?.frames ?? 32) / stage.fps
    }

    private func catFrames(_ art: LoungeArt, at time: TimeInterval) -> [CatFrame] {
        var frames = currentFrames(art, at: time)
        if !reduceMotion, let fading, time - fading.at < Self.fadeTime {
            let left = 1 - (time - fading.at) / Self.fadeTime
            frames = fading.frames.map { var f = $0; f.opacity *= left; return f }
                + frames.map { var f = $0; f.opacity *= 1 - left; return f }
        }
        return frames
    }

    private var animatesHomecoming: Bool {
        visit.canAnimateHomecoming(duration: CatChoreography.homecoming, reduceMotion: reduceMotion)
    }

    private func currentFrames(_ art: LoungeArt, at time: TimeInterval) -> [CatFrame] {
        let stage = art.stage
        let cushion = stage.spots[layout.spot(of: .cushion).rawValue]
        let elapsed = time - visit.stageStartedAt
        switch visit.stage {
        case .home:
            return homeFrames(art, at: time)
        case .leaving:
            return departure?.frames(at: elapsed, duration: visit.stageEndsAt - visit.stageStartedAt)
                ?? homeFrames(art, at: time)
        case .away, .recalling:
            return []
        case .coming:
            if !animatesHomecoming { return [CatFrame(clip: "rest", frame: 0, x: cushion)] }
            // Coming home always goes to the latest room.
            return CatPlan.coming(stage, layout: layout, duration: CatChoreography.homecoming).frames(at: elapsed)
        }
    }

    /// The cat at home: being petted, or following its plan, as still poses with Reduce Motion.
    private func homeFrames(_ art: LoungeArt, at time: TimeInterval) -> [CatFrame] {
        let stage = art.stage
        let cushion = stage.spots[layout.spot(of: .cushion).rawValue]
        do {
            if !reduceMotion, let landing, time < (petting?.at ?? planStart),
               let frame = landing.frame(at: time - planStart + landing.duration) { return [frame] }
            if let petting, petting.isVisible(at: time, reduceMotion: reduceMotion) {
                let since = max(0, time - petting.at)
                switch petting.place {
                case .cushion, .box:
                    let clip = petting.place == .box ? "box-pet" : "pet"
                    // During an edit the layout is already new, but the outgoing
                    // pose still belongs at the position captured on touch.
                    let x = petting.held.last?.x ?? stage.spots[layout.spot(of: petting.place == .box ? .box : .cushion).rawValue]
                    let index = reduceMotion ? CatFrame.stillPetFrame
                        : min((stage.clips[clip]?.frames ?? 1) - 1, Int(since * stage.fps))
                    var pose = CatFrame(clip: clip, frame: index, x: x)
                    pose.restFacesLeft = petting.held.last?.companion.mirrored ?? false
                    return [pose]
                case .floor:
                    return petting.held.map(\.pettedOnFloor)
                }
            }
            guard let plan else { return [CatFrame(clip: "rest", frame: 0, x: cushion)] }
            if reduceMotion {
                return [plan.still(at: time - planStart)?.frame ?? CatFrame(clip: "rest", frame: 0, x: cushion)]
            }
            return plan.frames(at: time - planStart)
        }
    }

    private func toyNudge(at time: TimeInterval) -> Double {
        var nudge = 0.0
        guard !reduceMotion else { return 0 }
        if visit.stage == .leaving, case let .moving(_, landing?) = departure {
            nudge += landing.toyNudge(at: time - visit.stageStartedAt)
        } else if visit.stage == .home, let plan {
            nudge += plan.toyNudge(at: time - planStart, landing: landing,
                                   pausedAt: petting.map { $0.at - planStart })
        }
        if let tapped = toyTappedAt {
            let since = time - tapped
            if since < 0.6 { nudge += 0.012 * sin(since * 2 * .pi * 3) * (1 - since / 0.6) }
        }
        return nudge
    }

    // MARK: - Status and accessibility

    private func activity(at time: TimeInterval) -> CatActivity {
        guard let plan else { return .resting }
        if reduceMotion { return plan.still(at: time - planStart)?.activity ?? .resting }
        if time < planStart { return .walking }
        return plan.activity(at: time - planStart)
    }

    /// Shows a new announcement once the cat is on the cushion, after any visit it started.
    private func announceIfHome() {
        guard visit.stage == .home, let announcement, announcement.id != announced else { return }
        announced = announcement.id
        notice = announcement.text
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
                    #if DEBUG
                    .accessibilityValue(Text(verbatim: testDepartureStart.map { String($0) } ?? ""))
                    #endif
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

    private func accessibilityTitle(at time: TimeInterval) -> String {
        switch visit.stage {
        case .home: petting?.isVisible(at: time, reduceMotion: reduceMotion) == true || activity(at: time) == .resting
            ? "Resting cat" : "Cat"
        case .leaving: "Cat heading to your Mac"
        case .away, .recalling: "Empty cushion"
        case .coming: "Cat coming home"
        }
    }

    private func accessibilityState(at time: TimeInterval) -> String {
        switch visit.stage {
        case .home: petting?.isVisible(at: time, reduceMotion: reduceMotion) == true ? "purring" : activity(at: time).rawValue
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
