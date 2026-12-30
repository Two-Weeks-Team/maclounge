import MacLoungeKit
import SwiftUI

struct RoomCat: View {
    @Environment(\.roomScale) private var roomScale
    let visit: PhoneVisit
    let reduceMotion: Bool
    let cpu, water: BowlReading?
    let graph: Double?
    /// Where the Mac put the cushion, the box and the yarn ball.
    var floor: RoomMotion.Floor = .standard
    var theme: LoungeTheme = .terracotta
    /// Calls the cat home while it visits the Mac.
    var callHome: (() -> Void)? = nil
    /// A signal the cat goes to tell the user about, or nil. It goes once per signal; one it already told about, even
    /// before the app was last closed, finds the cat already in its spot.
    var errand: RoomErrand? = nil
    /// A bell is a glance from the current spot, never another trip to the box or the TV.
    var listeningFor: String? = nil
    /// A tap on the cat while it tells about a signal.
    var errandTap: (() -> Void)? = nil
    /// Called once the cat is in its spot for a signal, so the reading time starts when it starts speaking.
    var errandArrived: ((String) -> Void)? = nil
    @Environment(\.scenePhase) private var phase
    @State private var start = ProcessInfo.processInfo.systemUptime
    @State private var reaction: Reaction?
    @State private var lastRoll: Double = -10
    @State private var rolling = false
    @State private var stroked = false
    @State private var departure: RoomMotion.Pose?
    /// A trip to the yarn ball and back, started by a second tap on it.
    @State private var trip: (path: RoomMotion.Trip, start: Double)?
    /// The errand under way or held, and the way back to the cushion after it.
    @State private var running: (errand: RoomErrand, path: RoomMotion.Errand, start: Double)?
    @State private var homeward: (path: RoomMotion.Trip, start: Double)?
    /// Arrived and holding still: nothing moves until the signal ends.
    @State private var settled = false
    @State private var answeredBells: Set<String> = []

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private var bellToAnswer: String? {
        guard visit.stage == .home, errand == nil, phase == .active else { return nil }
        if reduceMotion { return listeningFor }
        guard trip == nil, running == nil, homeward == nil,
              reaction == nil || reaction?.target == ReadGapBell.x else { return nil }
        return listeningFor
    }

    var body: some View {
        ZStack {
            prop("prop-cushion", at: floor.cushion, size: CGSize(width: 116, height: 58), lift: 42)
            prop("prop-box", at: floor.box, size: CGSize(width: 118, height: 108), lift: 96)
            // A plain Button can drop the second of two quick taps, so each tap is taken as it comes; assistive input
            // still reaches a button.
            LoungeImages.swiftUI("prop-yarn")?.resizable()
                .frame(width: 54, height: 28)
                .rotationEffect(.degrees(rolling ? 18 : 0))
                .offset(x: rolling ? (lastRoll < 0 ? 26 : 12) * (floor.toy > 300 ? -1 : 1) : 0)
                .frame(width: max(54, RoomScaleKey.touch(roomScale)), height: RoomScaleKey.touch(roomScale))
                .contentShape(Rectangle())
                .onTapGesture(perform: tapToy)
                .allowsHitTesting(visit.stage == .home)
                .accessibilityRepresentation {
                    Button(action: tapToy) { Color.clear }
                        .disabled(visit.stage != .home)
                        .accessibilityLabel("Yarn ball")
                }
                .accessibilityHint(visit.stage == .home ? "Rolls the ball. Tap again to invite the cat to play." : "")
                .accessibilityIdentifier("loungeToy")
            .position(x: floor.toy + 10, y: RoomMotion.Floor.floorY - 10)

            TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : 1 / 26, paused: phase != .active ||
                                    visit.stage == .away || visit.stage == .recalling || settled)) { _ in
                if currentPose == nil {
                    emptyCushion
                }
                if let pose = currentPose {
                    cat(pose)
                    if MotionPreference.showsCatPosition, visit.stage != .away, visit.stage != .recalling {
                        // The clip and where the cat stands, in hundredths of the room's width.
                        Text("\(place(pose)) \(Int((pose.x / 3.9).rounded()))")
                            .font(.system(size: 1))
                            .frame(width: 2, height: 2)
                            .opacity(0.02)
                            .accessibilityIdentifier("loungeCatPosition")
                    }
                    if RoomMotion.inBox(pose, floor: floor) {
                        // The box's front stays in front of a cat sitting inside it.
                        prop("prop-box-front", at: floor.box, size: CGSize(width: 118, height: 100), lift: 88)
                    }
                }
                if MotionPreference.showsCatPosition, visit.stage == .away, let departure {
                    // The pose the cat left from, readable after a slow menu dismissal.
                    Text("\(place(departure)) \(Int((departure.x / 3.9).rounded()))")
                        .font(.system(size: 1))
                        .frame(width: 2, height: 2)
                        .opacity(0.02)
                        .accessibilityIdentifier("loungeDeparturePose")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("loungeFloor")
        .accessibilityValue(LoungeItem.allCases.sorted { spot($0) < spot($1) }.map(\.title).joined(separator: ", "))
        .onChange(of: visit.stage) { _, stage in
            if stage == .leaving { departure = homePose }
            reaction = nil
            trip = nil
            running = nil
            homeward = nil
            settled = false
            if stage == .home {
                departure = nil
                start = now
                // Back from the Mac: the signal that waited meanwhile is told now, from the cushion.
                run(errand, fresh: true)
            }
        }
        .onAppear { run(errand, fresh: false) }
        .onChange(of: errand) { _, next in run(next, fresh: false) }
        .task(id: bellToAnswer) {
            guard let id = bellToAnswer else { return }
            if answeredBells.insert(id).inserted {
                respond(toward: ReadGapBell.x)
                if !reduceMotion, let reaction {
                    do { try await Task.sleep(for: .seconds(max(0, reaction.end - now))) }
                    catch { return }
                }
            }
            if !Task.isCancelled, bellToAnswer == id { errandArrived?(id) }
        }
        .task(id: running?.start) {
            guard let running else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, running.start + running.path.duration - now)))
                settled = true
                errandArrived?(running.errand.id)
            } catch { return }
        }
        .task(id: homeward?.start) {
            guard let homeward else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, homeward.start + homeward.path.duration - now)))
                start = now
                self.homeward = nil
            } catch { return }
        }
        .task(id: trip?.start) {
            guard let trip else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, trip.start + trip.path.duration - now)))
                // Back on the cushion, where the day starts again.
                start = now
                self.trip = nil
            } catch { return }
        }
        .onChange(of: floor) { _, _ in
            // The Mac moved the room. A cat playing goes on playing and comes back to the cushion's new spot; otherwise
            // it starts its day again from there.
            guard visit.stage == .home else { return }
            reaction = nil
            if let trip {
                let from = reduceMotion ? trip.path.still(at: now - trip.start) : trip.path.pose(at: now - trip.start)
                self.trip = (RoomMotion.Trip(from: from, floor: floor), now)
            } else {
                start = now
            }
        }
        .task(id: reaction?.start) {
            guard let reaction else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, reaction.end - now)))
                start += reaction.end - reaction.start
                self.reaction = nil
            } catch { return }
        }
    }

    private func spot(_ item: LoungeItem) -> Double {
        switch item {
        case .cushion: floor.cushion
        case .box: floor.box
        case .toy: floor.toy
        }
    }

    /// A prop from the Mac's room, standing on the floor at its spot. `lift` is how far its top is above the floor.
    private func prop(_ name: String, at x: Double, size: CGSize, lift: Double) -> some View {
        LoungeImages.swiftUI(name)?.resizable()
            .frame(width: size.width, height: size.height)
            .position(x: x, y: RoomMotion.Floor.floorY - lift + size.height / 2)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    /// Starts the errand for a new signal, or the way home when the signal has ended. `fresh` runs it again for a
    /// signal already told, after a visit to the Mac took the cat away.
    private func run(_ next: RoomErrand?, fresh: Bool) {
        guard visit.stage == .home else { return }
        if let next {
            guard running?.errand != next else { return }
            let from = homePose
            reaction = nil
            trip = nil
            homeward = nil
            let path = RoomMotion.Errand(from: from, to: next.spot, floor: floor)
            let first = RoomErrand.firstTime(next.id) || fresh
            let begin = first && !reduceMotion ? now : now - path.duration
            running = (next, path, begin)
            settled = begin + path.duration <= now
            if settled { errandArrived?(next.id) }
        } else if let ended = running {
            running = nil
            settled = false
            if reduceMotion {
                start = now
            } else {
                homeward = (ended.path.homeward(floor: floor), now)
            }
        }
    }

    private var homePose: RoomMotion.Pose {
        if let running {
            let t = now - running.start
            return reduceMotion ? running.path.hold : running.path.pose(at: t, graph: graph)
        }
        if let homeward {
            let t = now - homeward.start
            if t < homeward.path.duration {
                return reduceMotion ? homeward.path.still(at: t) : homeward.path.pose(at: t, graph: graph)
            }
            return RoomMotion.resting(on: floor)
        }
        if let reaction, now >= reaction.start {
            return reaction.pose(at: now, still: reduceMotion)
        }
        if let trip {
            let t = now - trip.start
            if t < trip.path.duration {
                return reduceMotion ? trip.path.still(at: t) : trip.path.pose(at: t, graph: graph)
            }
        }
        if MotionPreference.catStaysOnCushion { return RoomMotion.resting(on: floor) }
        var time = now - start
        #if DEBUG
        // UI tests that invite the cat from the box keep it there once it has sat down inside.
        if MotionPreference.holdsBox { time = min(time, RoomMotion.boxTime(floor)) }
        #endif
        // Reduce Motion keeps the routine's clock and shows it as still poses.
        return reduceMotion ? RoomMotion.still(at: time, floor: floor)
            : RoomMotion.pose(at: time, graph: graph, floor: floor)
    }

    private func tapToy() {
        guard visit.stage == .home else { return }
        let again = now - lastRoll < 4
        lastRoll = again ? -10 : now
        if !reduceMotion {
            withAnimation(.easeInOut(duration: again ? 0.7 : 0.42).repeatCount(2, autoreverses: true)) {
                rolling = true
            } completion: { rolling = false }
        }
        // The first tap catches the cat's eye; a second one soon after invites it to play.
        if again { comePlay() } else { respond(toward: floor.toy) }
    }

    private func comePlay() {
        guard visit.stage == .home, trip == nil, running == nil, homeward == nil else { return }
        let from = homePose
        reaction = nil
        let path = RoomMotion.Trip(from: from, floor: floor)
        trip = (path, now)
    }

    private var currentPose: RoomMotion.Pose? {
        switch visit.stage {
        case .home: return homePose
        case .away, .recalling: return nil
        case .leaving, .coming:
            let leaving = visit.stage == .leaving
            var pose = leaving ? (departure ?? homePose) : RoomMotion.pose(at: 0, floor: floor)
            guard !reduceMotion else { return pose }
            let duration = max(0.01, visit.stageEndsAt - visit.stageStartedAt)
            let t = min(1, max(0, (now - visit.stageStartedAt) / duration))
            if leaving { return RoomMotion.departure(from: pose, progress: t) }
            let distance = pose.x + 70
            pose.x = -70 + distance * t
            pose.frame = Int(distance * t * 16 / 40.96) % 16
            pose.clip = "walk"
            pose.tilt = 0
            pose.y = RoomMotion.Floor.floorY
            return pose
        }
    }

    private func cat(_ pose: RoomMotion.Pose) -> some View {
        let dining = ["lower", "eat", "sip"].contains(pose.clip)
        let empty = (pose.x < 200 ? cpu : water)?.remaining ?? 0
        let depth = dining ? (pose.y - 664) * (empty > 0 ? 1 : 0.4) : 0
        let y = dining ? 664 + depth : pose.y
        let image = dining && empty == 0 && pose.clip != "lower" ? "living-lower@7" : pose.image
        return ZStack {
            if pose.clip != "leap" {
                Ellipse().fill(.black.opacity(dining ? 0.09 : 0.25)).blur(radius: 3)
                    .frame(width: 74, height: 9)
                    .position(x: pose.x, y: y - 2)
                    .allowsHitTesting(false)
            }
            LoungeImages.swiftUI(image)?.resizable()
                .frame(width: 128, height: 102.4)
                .scaleEffect(x: pose.direction, y: 1)
                .rotationEffect(.radians(pose.tilt))
                .mask {
                    if dining { RimCutout(depth: depth) } else { Rectangle() }
                }
                .contentShape(Ellipse().inset(by: pose.x < 120 && y >= 660 ? 25 : 10))
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    guard !stroked, hypot(drag.translation.width, drag.translation.height) >= 12 else { return }
                    stroked = true
                    if running == nil { respond(toward: nil) }
                }.onEnded { drag in
                    // A tap pets the cat, as a stroke does; while it tells about a signal, a tap asks what it is.
                    if running != nil || listeningFor != nil, !stroked { errandTap?() } else if !stroked { respond(toward: nil) }
                    stroked = false
                })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Cat")
                .accessibilityValue("\(theme.title), \(activity(pose))")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { if running != nil || listeningFor != nil { errandTap?() } else { respond(toward: nil) } }
                .accessibilityIdentifier("loungeCat")
                .position(x: pose.x, y: y - 45.44)
        }
        .allowsHitTesting(visit.stage == .home)
    }

    /// While the cat is at the Mac its place on the cushion says so, and calls it home.
    private var emptyCushion: some View {
        Color.clear
            .frame(width: 116, height: 70)
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel("Empty cushion")
            .accessibilityValue("\(theme.title), \(visit.stage == .away && visit.acknowledged ? "Visiting your Mac" : visit.stage == .away ? "Heading to your Mac…" : "Coming home…")")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(callHome == nil ? "" : "Calls the cat home.")
            .accessibilityAction { callHome?() }
            .accessibilityIdentifier("loungeCat")
            .position(x: floor.cushion, y: RoomMotion.Floor.floorY - 30)
    }

    private func onCushion(_ pose: RoomMotion.Pose) -> Bool {
        abs(pose.x - floor.cushion) < 1 && abs(pose.y - RoomMotion.Floor.cushionY) < 1
    }

    /// Where the cat is, for UI tests: on the cushion, in the box, looking at or playing with the ball.
    private func place(_ pose: RoomMotion.Pose) -> String {
        if running != nil, settled { return running?.path.spot == .tvTop ? "tv" : "box-signal" }
        if RoomMotion.inBox(pose, floor: floor) { return "box-" + (pose.clip == "listen" || pose.clip == "stand" ? "rest" : pose.clip) }
        let side = floor.toy < pose.x ? "l" : "r"
        if ["left", "right"].contains(pose.clip), reaction?.target == floor.toy {
            return (onCushion(pose) ? "cushion-look-" : "look-") + side
        }
        if pose.clip == "swat" { return "play-" + side }
        if onCushion(pose) { return ["settle", "listen", "stand", "purr"].contains(pose.clip) ? "rest" : "cushion-" + pose.clip }
        return pose.clip
    }

    /// What the cat is doing, as VoiceOver reads it after the room's theme.
    private func activity(_ pose: RoomMotion.Pose) -> String {
        if let listeningFor, answeredBells.contains(listeningFor) {
            return reaction?.target == ReadGapBell.x ? "listening to the bell" : "heard the bell"
        }
        if let running, settled {
            return running.path.spot == .tvTop ? "on the TV, telling you a request is waiting"
                : "in the paper box, telling you something on your Mac needs cleaning up"
        }
        if RoomMotion.inBox(pose, floor: floor) { return "in the paper box" }
        if ["left", "right"].contains(pose.clip), reaction?.target == floor.toy { return "watching the yarn ball" }
        if pose.clip == "swat" || (trip != nil && !onCushion(pose)) { return "playing with the yarn ball" }
        // A pet reads as purring for the whole reaction, not the frames that lead into it.
        if let reaction, reaction.target == nil, now >= reaction.start, !["sleep", "tuck"].contains(reaction.base.clip) {
            return "purring"
        }
        if onCushion(pose), ["settle", "listen", "stand"].contains(pose.clip) { return "resting" }
        return activity(pose.clip).lowercased()
    }

    private func activity(_ clip: String) -> String {
        switch clip {
        case "walk", "stride", "pivot": "Walking"
        case "leap", "spring", "land": "Jumping"
        case "eat": "Eating"
        case "sip": "Drinking"
        case "gaze": "Watching TV"
        case "groom", "wash": "Grooming"
        case "sleep", "tuck", "dream": "Sleeping"
        case "purr": "Purring"
        case "roll": "Rolling over"
        case "stretch": "Stretching"
        case "happy": "Hopping"
        case "swat": "Playing with the yarn ball"
        case "wave": "Waving"
        case "knead": "Kneading"
        case "lower": "Leaning over the bowl"
        case "stand": "Changing position"
        case "left", "right", "listen": "Listening"
        default: "Resting"
        }
    }

    // Finish a jump or turn before interrupting the route. Freeze the tour during the reaction.
    private func respond(toward x: Double?) {
        guard visit.stage == .home, reaction == nil, trip == nil, running == nil, homeward == nil else { return }
        let time = now
        var delay = 0.0
        var pose = homePose
        while !reduceMotion && delay < 5 {
            let moving = ["leap", "spring", "land", "pivot", "stride", "lower",
                          "stretch", "roll", "happy"].contains(pose.clip)
            if !moving && (pose.clip != "walk" || pose.frame == 0) { break }
            delay += 1 / 30
            pose = RoomMotion.pose(at: time - start + delay, graph: graph, floor: floor)
        }
        reaction = Reaction(base: pose, target: x, start: time + delay)
    }
}

private struct Reaction {
    let base: RoomMotion.Pose
    let start: Double
    let target: Double?
    let frames: [(String, Int)]
    var end: Double { start + Double(frames.count) / 18 }

    init(base: RoomMotion.Pose, target: Double?, start: Double) {
        self.base = base
        self.start = start
        self.target = target
        var sequence: [(String, Int)] = []
        func transition(_ clip: String, _ from: Int, to: Int) {
            for i in stride(from: from, to: to, by: from > to ? -1 : 1) { sequence.append((clip, i)) }
        }
        switch base.clip {
        case "walk":
            transition("stride", 5, to: 0)
            transition("stand", 5, to: 0)
        case "eat", "sip":
            transition("lower", 7, to: 0)
            transition("stand", 5, to: 0)
        case "wash": transition("wash", base.frame, to: 7)
        case "gaze": transition("gaze", min(7, base.frame), to: 0)
        case "tuck": transition("tuck", base.frame, to: 4)
        case "sleep": break
        default: transition(base.clip, base.frame, to: 0)
        }
        let action: String
        let indices: [Int]
        if (base.clip == "sleep" || base.clip == "tuck") && target != ReadGapBell.x {
            action = "dream"
            indices = [0,0,0,1,3,5,7,7,6,5,4,3,2,1,0]
        } else if let target {
            if target == ReadGapBell.x, base.clip == "sleep" || base.clip == "tuck" {
                transition("tuck", 4, to: 7)
            }
            action = (target - base.x) * base.direction < 0 ? "left" : "right"
            // A look that holds long enough to be seen and read out.
            indices = [0,1,2,3,4,5,6,7] + Array(repeating: 8, count: 30) + [7,6,5,3,2,0]
        } else {
            action = "purr"
            indices = [0,1,1,2,2,3,3,3,3,4,4,4,4,3,3,3,4,4,4,5,5,6,6,7]
        }
        frames = sequence + indices.map { (action, $0) } + sequence.reversed()
    }

    func pose(at time: Double, still: Bool) -> RoomMotion.Pose {
        var pose = base
        let i = still ? frames.count / 2 : min(frames.count - 1, max(0, Int((time - start) * 18)))
        (pose.clip, pose.frame) = frames[i]
        if base.clip == "eat" || base.clip == "sip" {
            pose.y = pose.clip == "lower" ? 664 + 18 * Double(pose.frame) / 7 : 664
        }
        return pose
    }
}

private struct RimCutout: Shape {
    let depth: Double
    func path(in rect: CGRect) -> Path {
        let rim = 97 - depth
        let chin = 77 + (18 - depth) * 0.88
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 128, y: 0))
        path.addLine(to: CGPoint(x: 128, y: rim + 5))
        path.addQuadCurve(to: CGPoint(x: chin + 21, y: rim), control: CGPoint(x: 113, y: rim))
        path.addQuadCurve(to: CGPoint(x: chin - 21, y: rim), control: CGPoint(x: chin, y: rim + depth * 1.34))
        path.addQuadCurve(to: CGPoint(x: 0, y: rim + 4), control: CGPoint(x: 20, y: rim))
        path.closeSubpath()
        return path
    }
}

/// A signal the cat runs to tell about.
struct RoomErrand: Equatable {
    let id: String
    let spot: RoomMotion.Spot

    /// Whether this is the first time the cat goes for this signal on this iPhone. A signal already told, including
    /// before the app was closed, finds the cat in its spot instead of drawing the user's eye again.
    static func firstTime(_ id: String) -> Bool {
        let key = storeKey
        var told = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !told.contains(id) else { return false }
        told.append(id)
        UserDefaults.standard.set(Array(told.suffix(40)), forKey: key)
        return true
    }

    /// UI tests keep what the cat told apart for each run, or under a name a test reopens the app with.
    private static let storeKey: String = {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-MacLoungeUITestSignalStore"), index + 1 < arguments.count {
            return "catToldSignals." + arguments[index + 1]
        }
        if arguments.contains(where: { $0.hasPrefix("-MacLoungeUITest") }) { return "catToldSignals." + UUID().uuidString }
        #endif
        return "catToldSignals"
    }()
}
