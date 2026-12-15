import MacLoungeKit
import SwiftUI

struct RoomCat: View {
    let visit: PhoneVisit
    let reduceMotion: Bool
    let cpu, water: BowlReading?
    let graph: Double?
    @Environment(\.scenePhase) private var phase
    @State private var start = ProcessInfo.processInfo.systemUptime
    @State private var reaction: Reaction?
    @State private var lastRoll: Double = -10
    @State private var rolling = false
    @State private var stroked = false
    @State private var departure: RoomMotion.Pose?

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    var body: some View {
        ZStack {
            Button {
                let distance = now - lastRoll < 4
                lastRoll = distance ? -10 : now
                if !reduceMotion {
                    withAnimation(.easeInOut(duration: distance ? 0.7 : 0.42).repeatCount(2, autoreverses: true)) {
                        rolling = true
                    } completion: { rolling = false }
                }
                respond(toward: 166)
            } label: {
                LoungeImages.swiftUI("prop-yarn")?.resizable()
                    .frame(width: 75, height: 38)
                    .rotationEffect(.degrees(rolling ? 18 : 0))
                    .offset(x: rolling ? (lastRoll < 0 ? 50 : 21) : 0)
                    .frame(width: 75, height: 48)
                    .contentShape(Rectangle())
            }
            .disabled(visit.stage != .home)
            .accessibilityLabel("Yarn ball")
            .accessibilityIdentifier("loungeToy")
            .position(x: 166, y: 614)

            TimelineView(.animation(minimumInterval: 1 / 26, paused: reduceMotion || phase != .active ||
                                    visit.stage == .away || visit.stage == .recalling)) { _ in
                if let pose = currentPose {
                    cat(pose)
                }
            }
        }
        .onChange(of: visit.stage) { _, stage in
            if stage == .leaving { departure = homePose }
            if stage == .home {
                departure = nil
                start = now
            }
            reaction = nil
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

    private var homePose: RoomMotion.Pose {
        if let reaction, now >= reaction.start {
            return reaction.pose(at: now, still: reduceMotion)
        }
        return RoomMotion.pose(at: reduceMotion ? 0 : now - start, graph: graph)
    }

    private var currentPose: RoomMotion.Pose? {
        switch visit.stage {
        case .home: return homePose
        case .away, .recalling: return nil
        case .leaving, .coming:
            let leaving = visit.stage == .leaving
            var pose = leaving ? (departure ?? homePose) : RoomMotion.pose(at: 0)
            guard !reduceMotion else { return pose }
            let duration = max(0.01, visit.stageEndsAt - visit.stageStartedAt)
            let t = min(1, max(0, (now - visit.stageStartedAt) / duration))
            if leaving { return RoomMotion.departure(from: pose, progress: t) }
            let distance = pose.x + 70
            pose.x = -70 + distance * t
            pose.frame = Int(distance * t * 16 / 40.96) % 16
            pose.clip = "walk"
            pose.tilt = 0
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
                    respond(toward: nil)
                }.onEnded { drag in
                    if !stroked { respond(toward: drag.startLocation.x < 64 ? 0 : 390) }
                    stroked = false
                })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Cat")
                .accessibilityValue(activity(pose.clip))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { respond(toward: nil) }
                .accessibilityIdentifier("loungeCat")
                .position(x: pose.x, y: y - 45.44)
        }
        .allowsHitTesting(visit.stage == .home)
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
        guard visit.stage == .home, reaction == nil else { return }
        let time = now
        var delay = 0.0
        var pose = homePose
        while !reduceMotion && delay < 5 {
            let moving = ["leap", "spring", "land", "pivot", "stride", "lower",
                          "stretch", "roll", "happy"].contains(pose.clip)
            if !moving && (pose.clip != "walk" || pose.frame == 0) { break }
            delay += 1 / 30
            pose = RoomMotion.pose(at: time - start + delay, graph: graph)
        }
        reaction = Reaction(base: pose, target: x, start: time + delay)
    }
}

private struct Reaction {
    let base: RoomMotion.Pose
    let start: Double
    let frames: [(String, Int)]
    var end: Double { start + Double(frames.count) / 18 }

    init(base: RoomMotion.Pose, target: Double?, start: Double) {
        self.base = base
        self.start = start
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
        if base.clip == "sleep" || base.clip == "tuck" {
            action = "dream"
            indices = [0,0,0,1,3,5,7,7,6,5,4,3,2,1,0]
        } else if let target {
            action = (target - base.x) * base.direction < 0 ? "left" : "right"
            indices = [0,1,2,3,4,5,6,7,8,8,8,8,7,6,5,3,2,0]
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
