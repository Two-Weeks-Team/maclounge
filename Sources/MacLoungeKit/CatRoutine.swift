import Foundation

/// Where the props stand and how the rendered cat clips move, in room widths. Read from the art's manifest.
public struct LoungeStage: Sendable {
    public struct Clip: Sendable {
        public let frames: Int
        public let cyclic: Bool
        /// Where the cat stands at the first and last frame, relative to the clip's spot.
        public let start: Double
        public let end: Double
        /// Frames where a paw touches the yarn ball.
        public let contacts: [Int]
        let ground: [[Double]]

        public init(frames: Int, cyclic: Bool, start: Double, end: Double, contacts: [Int] = [], ground: [[Double]] = []) {
            self.frames = frames
            self.cyclic = cyclic
            self.start = start
            self.end = end
            self.contacts = contacts
            self.ground = ground
        }
    }

    public let spots: [Double]
    public let clips: [String: Clip]
    public let fps: Double
    /// Room widths per second.
    public let walkSpeed: Double

    public init(spots: [Double], clips: [String: Clip], fps: Double, walkSpeed: Double) {
        self.spots = spots
        self.clips = clips
        self.fps = fps
        self.walkSpeed = walkSpeed
    }

    /// Finish an interrupted jump on its recorded path before starting a new action.
    /// Only the anchor moves when the original clip was sliding into the box.
    public struct Landing: Sendable {
        let start: CatFrame
        let last: Int
        let anchor: Double
        let contacts: [Int]
        let fps: Double
        public let duration: TimeInterval
        public let place: CatPlan.Place

        public var restFacesLeft: Bool { start.clip.hasSuffix("-from-r") }

        /// Relative to the next plan. The landing ends at zero on the motion clock.
        public static func motionTime(_ time: TimeInterval, pausedAt: TimeInterval?) -> TimeInterval {
            min(time, pausedAt ?? time)
        }

        public func keepsTarget(from oldItems: [LoungeItem], to layout: LoungeLayout) -> Bool {
            let item: LoungeItem = start.clip.hasPrefix("box-") ? .box
                : (start.clip.hasPrefix("cushion-") ? .cushion : .toy)
            return oldItems.firstIndex(of: item) == layout.spot(of: item).rawValue
        }

        /// A shortened reach still pushes the yarn on the same frames as the paw.
        public func toyNudge(at elapsed: TimeInterval) -> Double {
            guard !contacts.isEmpty, elapsed >= 0, elapsed < duration else { return 0 }
            let position = Double(start.frame) + elapsed / duration * Double(last - start.frame + 1)
            return CatPlan.toyNudge(name: start.clip, contacts: contacts, fps: fps, local: position / fps)
        }

        public func frame(at elapsed: TimeInterval) -> CatFrame? {
            guard elapsed < duration else { return nil }
            let progress = max(0, elapsed / duration)
            var frame = start
            // A visit can resume a reach that was held under the hand.
            frame.isPurringOnFloor = false
            frame.frame = min(last, start.frame + Int(progress * Double(last - start.frame + 1)))
            // Compression can advance two or three drawings in a single tick. Keep a paw
            // on the ball for one display interval from the instant the push starts.
            for contact in contacts where contact >= start.frame && contact <= last {
                let began = Double(contact - start.frame) / Double(last - start.frame + 1) * duration
                if elapsed >= began && elapsed < began + 1 / fps { frame.frame = contact }
            }
            frame.x += (anchor - start.x) * progress
            return frame
        }
    }

    public func landing(from frame: CatFrame, layout: LoungeLayout, forPetting: Bool = false) -> Landing? {
        // A reach can pause under the hand and resume at the same paw contact.
        // Other interruptions still finish the reach before changing routes.
        if forPetting && CatPlan.touchesToy(frame.clip) { return nil }
        let enteringBox = frame.clip.hasPrefix("box-enter-")
        let settling = frame.clip.hasPrefix("cushion-settle-")
        guard enteringBox || settling || CatPlan.touchesToy(frame.clip)
                || frame.clip.hasPrefix("box-leave-") || frame.clip.hasPrefix("cushion-leave-"),
              let clip = clips[frame.clip], clip.ground.count == clip.frames,
              clip.ground.indices.contains(frame.frame), fps > 0 else { return nil }
        // In the entry clip the paws land on frame 28. The remaining drawings settle into a rest.
        let last = enteringBox ? min(clip.frames - 1, max(28, frame.frame)) : clip.frames - 1
        var landed = frame
        landed.frame = last
        guard let dx = landed.drawing(on: clip.ground)?.dx else { return nil }
        let anchor: Double
        let place: CatPlan.Place
        if enteringBox || settling {
            anchor = x(of: enteringBox ? .box : .cushion, in: layout)
            place = enteringBox ? .box : .cushion
        } else {
            anchor = frame.x
            // A double reach turns back toward the approach. A single tap keeps its direction.
            let facesLeft = frame.clip.hasSuffix("-l") != frame.clip.hasPrefix("play-")
            place = .floor(x: anchor + dx, facing: facesLeft ? -1 : 1)
        }
        let duration = min(0.8, Double(last - frame.frame + 1) / fps)
        return Landing(start: frame, last: last, anchor: anchor,
                       contacts: CatPlan.touchesToy(frame.clip) ? clip.contacts : [], fps: fps,
                       duration: duration, place: place)
    }

    func x(of item: LoungeItem, in layout: LoungeLayout) -> Double { spots[layout.spot(of: item).rawValue] }

    func duration(_ clip: String) -> TimeInterval { Double(clips[clip]?.frames ?? 1) / fps }
}

/// One cat picture: the clip, its frame and where the clip's anchor sits, in room widths from the left edge.
public struct CatFrame: Equatable, Sendable {
    public var clip: String
    public var frame: Int
    public var x: Double
    public var opacity: Double
    /// A planted stance between steps when reversing direction.
    public var turning: Bool
    /// Breathing, blinking and ear movements use the side the cat settled on.
    public var restFacesLeft = false
    var dozing = false
    var isPurringOnFloor = false
    var standing = false
    /// Distance walked before climbing onto the cushion.
    var approachDistance = 0.0
    /// Stretch only the horizontal travel between the cushion and the floor.
    var cushionReach = 0.0

    public init(clip: String, frame: Int, x: Double, opacity: Double = 1, turning: Bool = false) {
        self.clip = clip
        self.frame = frame
        self.x = x
        self.opacity = opacity
        self.turning = turning
    }
}

/// The pose held under the user's hand. Its clock can start at a future touchdown.
public struct CatPetting: Sendable {
    public let at: TimeInterval
    public let place: CatPlan.Place
    public let held: [CatFrame]

    public init(at: TimeInterval, place: CatPlan.Place, held: [CatFrame]) {
        self.at = at
        self.place = place
        self.held = held
    }

    public func isVisible(at time: TimeInterval, reduceMotion: Bool) -> Bool {
        reduceMotion || time >= at
    }

    /// Once the landing is gone, a queued purr starts now. A purr already
    /// underway keeps its original deadline.
    public func followingEdit(in plan: CatPlan, at time: TimeInterval, reduceMotion: Bool) -> CatPetting {
        let started = min(time, at)
        if reduceMotion {
            // A still preview can already show the destination of a chase.
            // The purr belongs under the hand, not at that future contact.
            if case .floor = place { return CatPetting(at: started, place: place, held: held) }
            return onFloor(at: started, from: place)
        }
        let start = plan.place(at: 0)
        guard case .floor = start, let frame = plan.frames(at: 0).last else { return onFloor(at: started, from: place) }
        return CatPetting(at: started, place: start, held: [frame])
    }

    /// A removed support or toy invalidates the old animation. Capture the
    /// visible feet before discarding the landing and any remaining contacts.
    public func onFloor(at time: TimeInterval, from visible: CatPlan.Place) -> CatPetting {
        let x: Double
        let facing: Int
        switch visible {
        case let .floor(position, direction):
            x = position
            facing = direction
        case .box, .cushion:
            guard let frame = held.last else { return self }
            x = frame.x
            facing = frame.companion.facesLeft ? -1 : 1
        }
        let pose = CatFrame(clip: CatPlan.walkClip(facing), frame: 0, x: x)
        return CatPetting(at: min(time, at), place: .floor(x: x, facing: facing), held: [pose])
    }
}

/// A departure keeps the agreed visit clock, even if motion is reduced mid-step.
public enum CatDeparture: Sendable {
    case moving(CatPlan, landing: LoungeStage.Landing?)
    case still([CatFrame], since: TimeInterval = 0)

    public mutating func freeze(at elapsed: TimeInterval, duration: TimeInterval) {
        guard case .moving = self else { return }
        self = .still(frames(at: elapsed, duration: duration), since: elapsed)
    }

    public func frames(at elapsed: TimeInterval, duration: TimeInterval) -> [CatFrame] {
        switch self {
        case let .still(pose, since):
            // If already fading, continue from the captured opacity without a jump.
            let fade = min(0.4, duration - since)
            let left = fade > 0 ? max(0, min(1, (duration - elapsed) / fade)) : 0
            return pose.map { var frame = $0; frame.opacity *= left; return frame }
        case let .moving(plan, landing):
            if let frame = landing?.frame(at: elapsed) { return [frame] }
            let delay = landing?.duration ?? 0
            guard duration > delay else { return [] }
            return plan.frames(at: (elapsed - delay) * plan.duration / (duration - delay))
        }
    }
}

public enum CatActivity: String, Sendable {
    case resting, inBox = "in the paper box", walking, playing = "playing with the yarn ball",
         watching = "watching the yarn ball"
}

/// A cat plan: clips and walks one after another, with an optional part that repeats. Every frame follows from
/// the layout and the time since the plan started, so the same layout always gives the same routine.
public struct CatPlan: Sendable {
    public enum Place: Equatable, Sendable {
        case cushion, box
        /// Standing on the floor, facing right (1) or left (-1).
        case floor(x: Double, facing: Int)

        public func keepsSeat(from oldItems: [LoungeItem], to layout: LoungeLayout) -> Bool {
            let item: LoungeItem
            switch self {
            case .cushion: item = .cushion
            case .box: item = .box
            case .floor: return false
            }
            return oldItems.firstIndex(of: item) == layout.spot(of: item).rawValue
        }
    }

    enum Segment: Sendable {
        case clip(String, x: Double, duration: TimeInterval, activity: CatActivity)
        /// A clip whose anchor slides from `x + from` to `x + to`, to close a gap too short to walk.
        case slide(String, x: Double, from: Double, to: Double, activity: CatActivity)
        case walk(from: Double, to: Double)
        /// Turns around on the spot: the two walk poses cross-fade.
        case turn(x: Double, to: Int)
        /// One frame of a clip held still, as a cat that stops to look.
        case hold(String, frame: Int, x: Double, duration: TimeInterval, activity: CatActivity)

        func duration(speed: Double) -> TimeInterval {
            switch self {
            case let .clip(_, _, duration, _): duration
            case .slide: 0
            case let .walk(from, to): abs(to - from) / speed
            case .turn: CatPlan.turnTime
            case let .hold(_, _, _, duration, _): duration
            }
        }
    }

    static let turnTime: TimeInterval = 0.3
    /// Gaps up to this many room widths are closed by sliding a clip instead of walking and turning.
    static let slideLimit = 0.07
    /// Outings in one pass of the routine before it repeats; each new plan draws a new pass.
    static let episodes = 8

    /// What the cat does after a rest on the cushion.
    enum Outing: CaseIterable {
        case rest, box, boxThenToy, toy

        /// Quiet is the default: resting on is most likely, and the cat rarely does the same outing twice in a row.
        static func pick(after last: Outing, using random: inout SeededRandom) -> Outing {
            let weights: [(Outing, Int)] = [(.rest, 4), (.box, 3), (.boxThenToy, 2), (.toy, 2)]
                .map { outing, weight in (outing, outing == last && outing != .rest ? 1 : weight) }
            var roll = Int.random(in: 0..<weights.reduce(0) { $0 + $1.1 }, using: &random)
            for (outing, weight) in weights {
                if roll < weight { return outing }
                roll -= weight
            }
            return .rest
        }
    }

    let stage: LoungeStage
    let prefix: [Segment]
    let loop: [Segment]
    /// Fades the cat in or out over this long at the plan's start or end, for walking into and out of the room.
    var fadeIn: TimeInterval = 0
    var fadeOut: TimeInterval = 0
    public var initialRestFacesLeft = false

    // MARK: - Plans

    /// The routine at home. Mostly the cat rests on the cushion; now and then it gets up to sit in the box, to play
    /// with the yarn ball, or both, and comes back. `seed` picks how long it rests and where it goes next, so a
    /// fixed seed always gives the same routine. `toyFirst` goes to the yarn ball first, after it is tapped.
    public static func home(_ stage: LoungeStage, layout: LoungeLayout, from place: Place = .cushion,
                            toyFirst: Bool = false, seed: UInt64 = 0) -> CatPlan {
        let route = Route(stage: stage, layout: layout)
        var prefix: [Segment] = []
        if toyFirst {
            prefix += route.toyAndBack(start: Route.Start(place))
        } else {
            switch place {
            case .cushion: break
            case .box:
                prefix += route.boxStay(breaths: 1, peek: false)
                prefix += route.travel(start: .box, to: .cushion)
            case .floor:
                prefix += route.travel(start: Route.Start(place), to: .cushion)
            }
        }
        var random = SeededRandom(seed: seed)
        var loop: [Segment] = []
        var last = Outing.rest
        for _ in 0..<episodes {
            loop.append(route.cushionRest(breaths: Int.random(in: 4...7, using: &random)))
            let outing = Outing.pick(after: last, using: &random)
            switch outing {
            case .rest:
                loop.append(route.cushionRest(breaths: Int.random(in: 2...4, using: &random)))
            case .box:
                loop += route.travel(start: .cushion, to: .box)
                loop += route.boxStay(breaths: Int.random(in: 1...4, using: &random), peek: Bool.random(using: &random))
                loop += route.travel(start: .box, to: .cushion)
            case .boxThenToy:
                loop += route.travel(start: .cushion, to: .box)
                loop += route.boxStay(breaths: Int.random(in: 1...3, using: &random), peek: true)
                loop += route.toyAndBack(start: .box)
            case .toy:
                loop += route.toyAndBack(start: .cushion)
            }
            last = outing
        }
        return CatPlan(stage: stage, prefix: prefix, loop: loop)
    }

    /// The answer to a tap on the yarn ball, from where the cat is. On the cushion or in the box it turns its head
    /// toward the ball for a moment. On the floor close to the ball it touches it once with a forepaw; farther away
    /// it stops and faces the ball for a moment. Then the routine carries on from there, or, when `staysOnCushion`,
    /// the cat goes back to rest on the cushion.
    public static func toyTapped(_ stage: LoungeStage, layout: LoungeLayout, from place: Place,
                                 staysOnCushion: Bool = false, seed: UInt64 = 0) -> CatPlan {
        let route = Route(stage: stage, layout: layout)
        let toy = route.x(.toy)
        var reaction: [Segment] = []
        var after = place
        switch place {
        case .cushion:
            let side = toy >= route.x(.cushion) ? "r" : "l"
            reaction.append(route.clip("cushion-look-\(side)", at: .cushion, activity: .watching))
        case .box:
            let side = toy >= route.x(.box) ? "r" : "l"
            reaction.append(route.clip("box-look-\(side)", at: .box, activity: .watching))
        case let .floor(x, facing):
            let nearest = route.tapEntries.min { abs($0.x - x) < abs($1.x - x) }
            if let nearest, abs(nearest.x - x) <= nearToy {
                reaction += route.travel(start: .floor(x, facing), to: .toyTap)
                after = .floor(x: nearest.x, facing: nearest.facing)
            } else {
                let toward = toy >= x ? 1 : -1
                reaction += floorWatch(x: x, facing: facing, toward: toward)
                after = .floor(x: x, facing: toward)
            }
        }
        if staysOnCushion {
            switch after {
            case .cushion: break
            case .box:
                reaction += route.travel(start: .box, to: .cushion)
            case let .floor(x, facing):
                reaction += route.travel(start: .floor(x, facing), to: .cushion)
            }
            return CatPlan(stage: stage, prefix: reaction, loop: [route.cushionRest(breaths: 1)])
        }
        let home = home(stage, layout: layout, from: after, seed: seed)
        return CatPlan(stage: stage, prefix: reaction + home.prefix, loop: home.loop)
    }

    /// How far from where it would stand to touch the ball the cat still counts as close to it, in room widths.
    static let nearToy = 0.12
    /// How long a cat on the floor stops to face the ball.
    static let watchTime: TimeInterval = 1.0

    /// Rests on the cushion and stays there. UI tests use it so the cat is where they expect.
    public static func resting(_ stage: LoungeStage, layout: LoungeLayout) -> CatPlan {
        CatPlan(stage: stage, prefix: [], loop: [Route(stage: stage, layout: layout).cushionRest(breaths: 1)])
    }

    /// Leaves the room to the right for a visit, in `duration`, from where the cat is.
    public static func leaving(_ stage: LoungeStage, layout: LoungeLayout, from place: Place,
                               duration: TimeInterval) -> CatPlan {
        let route = Route(stage: stage, layout: layout)
        var segments: [Segment] = []
        var x: Double
        switch place {
        case .cushion:
            segments.append(route.clip("cushion-leave-r", at: .cushion, activity: .walking))
            x = route.x(.cushion) + (stage.clips["cushion-leave-r"]?.end ?? 0)
        case .box:
            segments.append(route.clip("box-leave-r", at: .box, activity: .walking))
            x = route.x(.box) + (stage.clips["box-leave-r"]?.end ?? 0)
        case let .floor(at, facing):
            x = at
            if facing < 0 { segments.append(.turn(x: x, to: 1)) }
        }
        let used = segments.reduce(0) { $0 + CatPlan.length($1, stage) }
        let walk = max(0.4, duration - used)
        segments.append(.walk(from: x, to: x + walk * stage.walkSpeed))
        return CatPlan(stage: stage, prefix: segments, loop: [], fadeOut: min(0.4, walk))
    }

    /// Walks in from the right and settles on the cushion of the current layout, in `duration`.
    public static func coming(_ stage: LoungeStage, layout: LoungeLayout, duration: TimeInterval) -> CatPlan {
        let route = Route(stage: stage, layout: layout)
        let settle = "cushion-settle-from-r"
        let entry = route.x(.cushion) + (stage.clips[settle]?.start ?? 0)
        let walk = max(0.4, duration - stage.duration(settle))
        return CatPlan(stage: stage,
                       prefix: [.walk(from: entry + walk * stage.walkSpeed, to: entry),
                                route.clip(settle, at: .cushion, activity: .walking)],
                       loop: [], fadeIn: min(0.4, walk))
    }

    // MARK: - Reading the plan

    func length(_ segment: Segment) -> TimeInterval { Self.length(segment, stage) }

    static func length(_ segment: Segment, _ stage: LoungeStage) -> TimeInterval {
        if case let .slide(name, _, _, _, _) = segment { return stage.duration(name) }
        return segment.duration(speed: stage.walkSpeed)
    }

    public var prefixDuration: TimeInterval { prefix.reduce(0) { $0 + length($1) } }
    public var loopDuration: TimeInterval { loop.reduce(0) { $0 + length($1) } }
    public var duration: TimeInterval { prefixDuration + loopDuration }

    /// What to draw `time` seconds after the plan started.
    public func frames(at time: TimeInterval) -> [CatFrame] {
        let (segment, local, index) = locate(time)
        var frames = draw(segment, at: local)
        if case let .clip(name, _, _, _) = segment, name.hasPrefix("cushion-settle-") {
            let previous: Segment?
            if index > prefix.count {
                previous = loop[index - prefix.count - 1]
            } else if index == prefix.count && time >= duration {
                previous = loop.last
            } else {
                previous = prefix.prefix(index).last
            }
            if case let .walk(from, to) = previous {
                frames[0].approachDistance = abs(to - from)
            }
        }
        if let name = frames.first?.clip,
           name == "rest" || name == "box-rest" || name == "box-peek"
            || name.contains("-look-") || name.contains("-leave-") {
            frames[0].restFacesLeft = restingLeft(before: index, repeated: time >= duration)
        }
        if fadeIn > 0, time < fadeIn { frames = frames.map { var f = $0; f.opacity *= max(0, time / fadeIn); return f } }
        if fadeOut > 0, loop.isEmpty {
            let left = duration - time
            if left < fadeOut { frames = frames.map { var f = $0; f.opacity *= max(0, left / fadeOut); return f } }
        }
        return frames
    }

    /// What the cat is doing at `time`, for VoiceOver.
    public func activity(at time: TimeInterval) -> CatActivity {
        switch locate(time).segment {
        case let .clip(_, _, _, activity), let .slide(_, _, _, _, activity), let .hold(_, _, _, _, activity): activity
        case .walk, .turn: .walking
        }
    }

    /// Where the cat is at `time`, to start another plan from there.
    public func place(at time: TimeInterval) -> Place {
        let segment = locate(time).segment
        if case let .clip(name, _, _, _) = segment {
            if name == "rest" || name == "pet" || name.hasPrefix("cushion-look") { return .cushion }
            if ["box-rest", "box-peek", "box-pet"].contains(name) || name.hasPrefix("box-look") { return .box }
        }
        // Travel can stop between two paw contacts. Continue from the very same drawing
        // and ground sample used to display it, including slides and turns.
        guard let frame = frames(at: time).first else { return .cushion }
        return floorPlace(frame)
    }

    private func floorPlace(_ frame: CatFrame) -> Place {
        let clip = stage.clips[frame.clip]
        let drawing = frame.drawing(on: clip?.ground ?? [])
        let offset = drawing?.dx ?? clip?.start ?? 0
        return .floor(x: frame.x + offset, facing: (drawing?.cel ?? frame.companion).facesLeft ? -1 : 1)
    }

    /// An occupied seat moved. Finish looking from the same spot on the floor
    /// without following the furniture or starting another turn.
    private func displacedLook(at time: TimeInterval, from oldItems: [LoungeItem],
                               to layout: LoungeLayout, seed: UInt64) -> CatPlan? {
        guard case let .clip(_, x, duration, .watching) = prefix.first, time < duration,
              !place(at: 0).keepsSeat(from: oldItems, to: layout) else { return nil }
        let toward = stage.x(of: .toy, in: layout) >= x ? 1 : -1
        let hold = Segment.hold(Self.walkClip(toward), frame: 0, x: x, duration: duration - time, activity: .watching)
        let home = Self.home(stage, layout: layout, from: .floor(x: x, facing: toward), seed: seed)
        return CatPlan(stage: stage, prefix: [hold] + home.prefix, loop: home.loop)
    }

    /// With Reduce Motion the contact pose is visible during the approach, too.
    /// Keep only its remaining time so repeated edits can't restart a tap or chase.
    public func continuingStillPlay(at time: TimeInterval, from oldItems: [LoungeItem], to layout: LoungeLayout,
                                    seed: UInt64, landing: LoungeStage.Landing? = nil) -> CatPlan? {
        guard time >= 0 || landing != nil, oldItems.firstIndex(of: .toy) == layout.spot(of: .toy).rawValue else { return nil }
        if let look = displacedLook(at: time, from: oldItems, to: layout, seed: seed) { return look }
        guard let (pose, remaining) = visibleStill(at: time), case .floor = pose.place,
              Self.touchesToy(pose.frame.clip) || pose.activity == .watching else { return nil }
        let frame = pose.frame
        // Reduce Motion shows the destination pose even before touchdown.
        // visibleStill counts from zero, so include the time until the plan starts.
        let hold = Segment.hold(frame.clip, frame: frame.frame, x: frame.x,
                                duration: remaining + max(0, -time), activity: pose.activity)
        let home = Self.home(stage, layout: layout, from: pose.place, seed: seed)
        return CatPlan(stage: stage, prefix: [hold] + home.prefix, loop: home.loop)
    }

    private func pendingReach(at time: TimeInterval) -> (index: Int, name: String)? {
        var start: TimeInterval = 0
        for (index, segment) in prefix.enumerated() {
            if case let .clip(name, _, _, _) = segment, Self.touchesToy(name) {
                return time < start ? (index, name) : nil
            }
            start += length(segment)
        }
        return nil
    }

    /// The purr starts at touchdown. Resume an accepted tap or chase from there
    /// without repeating the jump or starting another autonomous outing.
    public func afterPettingJump(at time: TimeInterval, landing: LoungeStage.Landing, layout: LoungeLayout) -> CatPlan? {
        // A request made mid-jump already starts at the landing spot,
        // including a look or a pause to watch the ball from a distance.
        if time < 0 { return self }
        guard case .floor = landing.place, let reach = pendingReach(at: time) else { return nil }
        let route = Route(stage: stage, layout: layout)
        let path = route.toyAndBack(start: Route.Start(landing.place), singleTouch: reach.name.hasPrefix("tap-"))
        return CatPlan(stage: stage, prefix: path, loop: loop)
    }

    private static func floorWatch(x: Double, facing: Int, toward: Int) -> [Segment] {
        var watch: [Segment] = []
        if toward != facing { watch.append(.turn(x: x, to: toward)) }
        watch.append(.hold(walkClip(toward), frame: 0, x: x, duration: watchTime, activity: .watching))
        return watch
    }

    /// A distant tap is a turn (if needed) followed by a one-second look
    /// from the floor. Neither part depends on the furniture behind the cat.
    private func floorLook(at time: TimeInterval) -> (index: Int, place: Place)? {
        guard time >= 0, time < prefixDuration else { return nil }
        let current = locate(time)
        var index = current.index
        if case .turn = current.segment { index += 1 }
        guard prefix.indices.contains(index), case .hold = prefix[index],
              let pose = stillPose(prefix[index]), pose.activity == .watching else { return nil }
        return (index, pose.place)
    }

    /// Keep a requested look, tap or chase and its timing, even when queued behind
    /// a landing, but rebuild the route back to the cushion.
    public func continuingApproach(at time: TimeInterval, from oldItems: [LoungeItem], to layout: LoungeLayout,
                                   seed: UInt64, landing: LoungeStage.Landing? = nil) -> (plan: CatPlan, restart: Bool)? {
        guard oldItems.firstIndex(of: .toy) == layout.spot(of: .toy).rawValue else { return nil }
        if time >= 0, let look = displacedLook(at: time, from: oldItems, to: layout, seed: seed) {
            return (look, true)
        }
        // A seat can move while the cat is jumping onto it or leaving it.
        // Keep either kind of queued look from the visible feet.
        if time < 0, let landing, !landing.keepsTarget(from: oldItems, to: layout),
           still(at: 0)?.activity == .watching,
           case let .floor(x, facing) = seenPlace(at: time, petted: nil, reduceMotion: false, landing: landing) {
            let toward = stage.x(of: .toy, in: layout) >= x ? 1 : -1
            let watch = Self.floorWatch(x: x, facing: facing, toward: toward)
            let home = Self.home(stage, layout: layout, from: .floor(x: x, facing: toward), seed: seed)
            return (CatPlan(stage: stage, prefix: watch + home.prefix, loop: home.loop), true)
        }
        if let look = floorLook(at: time < 0 && landing != nil ? 0 : time) {
            let home = Self.home(stage, layout: layout, from: look.place, seed: seed)
            return (CatPlan(stage: stage, prefix: Array(prefix[...look.index]) + home.prefix, loop: home.loop), false)
        }
        guard let (index, name) = pendingReach(at: time) else { return nil }
        let route = Route(stage: stage, layout: layout)
        let routine = Self.home(stage, layout: layout, seed: seed)
        // A departure drawn on a cushion or box cannot continue on empty air.
        // Keep the accepted reach even if the feet are still too far
        // from the yarn for a new single tap to trigger it.
        let support = time < 0 ? landing : frames(at: time).last.flatMap {
            stage.landing(from: $0, layout: layout)
        }
        if let support, !support.keepsTarget(from: oldItems, to: layout) {
            let feet = seenPlace(at: time, petted: nil, reduceMotion: false, landing: landing)
            let path = route.toyAndBack(start: Route.Start(feet), singleTouch: name.hasPrefix("tap-"))
            return (CatPlan(stage: stage, prefix: path, loop: routine.loop), true)
        }
        let back = route.travel(start: .toyPlayed(name), to: .cushion)
        return (CatPlan(stage: stage, prefix: Array(prefix[...index]) + back, loop: routine.loop,
                        initialRestFacesLeft: initialRestFacesLeft), false)
    }

    /// Keep the full reach on its original clock when only the route home changed.
    /// Restarting from a single drawing would discard the ball's motion between contacts.
    public func continuingReach(at time: TimeInterval, from oldItems: [LoungeItem], to layout: LoungeLayout,
                                seed: UInt64) -> (plan: CatPlan, elapsed: TimeInterval)? {
        let (segment, local, _) = locate(time)
        guard time >= 0, case let .clip(name, _, _, _) = segment, Self.touchesToy(name),
              let frame = draw(segment, at: local).last,
              let reach = stage.landing(from: frame, layout: layout),
              reach.keepsTarget(from: oldItems, to: layout) else { return nil }
        let home = Self.home(stage, layout: layout, from: reach.place, seed: seed)
        return (CatPlan(stage: stage, prefix: [segment] + home.prefix, loop: home.loop), local)
    }

    /// Time relative to the start of the plan is negative while a previous reach finishes.
    public func toyNudge(at time: TimeInterval, landing: LoungeStage.Landing?, pausedAt: TimeInterval?) -> Double {
        let elapsed = LoungeStage.Landing.motionTime(time, pausedAt: pausedAt)
        if let landing, elapsed < 0 { return landing.toyNudge(at: elapsed + landing.duration) }
        return toyNudge(at: elapsed)
    }

    /// How far the yarn ball is pushed at `time`, in room widths: a paw touch rolls it a little and it settles back.
    public func toyNudge(at time: TimeInterval) -> Double {
        guard case let .clip(name, _, _, _) = locate(time).segment, Self.touchesToy(name),
              let clip = stage.clips[name] else { return 0 }
        return Self.toyNudge(name: name, contacts: clip.contacts, fps: stage.fps, local: locate(time).local)
    }

    fileprivate static func toyNudge(name: String, contacts: [Int], fps: Double, local: TimeInterval) -> Double {
        let direction: Double = name.hasSuffix("-r") ? 1 : -1
        let since = contacts.map { local - Double($0) / fps }.filter { $0 >= 0 }.min()
        guard let since else { return 0 }
        // A quick push and a slower return.
        let push = min(1, since / 0.12)
        let settle = max(0, 1 - max(0, since - 0.12) / 0.5)
        return direction * 0.018 * push * settle
    }

    /// The toy contact times in the plan's first pass, for checking that the paw meets the ball.
    var contactTimes: [(time: TimeInterval, x: Double)] {
        var start: TimeInterval = 0
        var result: [(TimeInterval, Double)] = []
        for segment in prefix + loop {
            if case let .clip(name, x, _, _) = segment, Self.touchesToy(name), let clip = stage.clips[name] {
                result += clip.contacts.map { (start + Double($0) / stage.fps, x) }
            }
            start += length(segment)
        }
        return result
    }

    /// A rest can span several breathing clips, even across the end of a routine.
    private func restingLeft(before index: Int, repeated: Bool) -> Bool {
        func facing(in segments: ArraySlice<Segment>) -> Bool? {
            for segment in segments.reversed() {
                switch segment {
                case let .clip(name, _, _, _), let .slide(name, _, _, _, _):
                    if name.contains("-from-") { return name.hasSuffix("-r") }
                    if name.contains("-look-") { return name.hasSuffix("-l") }
                default: continue
                }
            }
            return nil
        }
        if index < prefix.count { return facing(in: prefix[..<index]) ?? initialRestFacesLeft }
        if let side = facing(in: loop[..<(index - prefix.count)]) { return side }
        if repeated, let side = facing(in: loop[...]) { return side }
        return facing(in: prefix[...]) ?? initialRestFacesLeft
    }

    private func locate(_ time: TimeInterval) -> (segment: Segment, local: TimeInterval, index: Int) {
        var t = max(0, time)
        if t >= prefixDuration, !loop.isEmpty {
            t = (t - prefixDuration).truncatingRemainder(dividingBy: max(0.001, loopDuration))
            for (offset, segment) in loop.enumerated() {
                let length = length(segment)
                if t < length { return (segment, t, prefix.count + offset) }
                t -= length
            }
            return (loop[loop.count - 1], 0, prefix.count + loop.count - 1)
        }
        for (offset, segment) in prefix.enumerated() {
            let length = length(segment)
            if t < length { return (segment, t, offset) }
            t -= length
        }
        let last = prefix.last ?? loop.first ?? .walk(from: 0, to: 0)
        return (last, length(last), max(0, prefix.count - 1))
    }

    private func draw(_ segment: Segment, at local: TimeInterval) -> [CatFrame] {
        switch segment {
        case let .clip(name, x, _, _):
            let frames = stage.clips[name]?.frames ?? 1
            let index = Int(local * stage.fps)
            let frame = (stage.clips[name]?.cyclic ?? false) ? index % frames : min(frames - 1, index)
            var pose = CatFrame(clip: name, frame: frame, x: x)
            pose.dozing = (name == "rest" || name == "box-rest") && (index / frames) % 4 == 2
            return [pose]
        case let .slide(name, x, from, to, _):
            let frames = stage.clips[name]?.frames ?? 1
            let index = min(frames - 1, Int(local * stage.fps))
            if name.hasPrefix("cushion-leave-") || name.hasPrefix("cushion-settle-") {
                // Keep the seat fixed. The reach survives an interrupted landing.
                let leaving = name.hasPrefix("cushion-leave-")
                var frame = CatFrame(clip: name, frame: index, x: x + (leaving ? from : to))
                if let clip = stage.clips[name],
                   let edge = (leaving ? clip.ground.last : clip.ground.first)?.first {
                    // The sampled path is rounded. Join the next segment at its exact anchor.
                    let target = leaving ? clip.end + to - from : clip.start + from - to
                    frame.cushionReach = target - edge
                }
                return [frame]
            }
            let progress = min(1, local / max(0.001, stage.duration(name)))
            return [CatFrame(clip: name, frame: index, x: x + from + (to - from) * progress)]
        case let .walk(from, to):
            let facing = to >= from ? 1 : -1
            let step = CompanionCel.step(distance: min(abs(to - from), local * stage.walkSpeed))
            return [CatFrame(clip: Self.walkClip(facing), frame: step.frame,
                             x: from + Double(facing) * step.distance)]
        case .hold:
            return stillPose(segment).map { [$0.frame] } ?? []
        case let .turn(x, to):
            let facing = local < Self.turnTime / 2 ? -to : to
            let side = abs(2 * local / Self.turnTime - 1)
            return [CatFrame(clip: Self.walkClip(facing), frame: Int((side * 5).rounded()), x: x, turning: true)]
        }
    }

    static func walkClip(_ facing: Int) -> String { facing > 0 ? "walk-r" : "walk-l" }

    /// Clips whose paw touches the yarn ball: the autonomous play and the single touch after a tap.
    static func touchesToy(_ name: String) -> Bool { name.hasPrefix("play-") || name.hasPrefix("tap-") }

    // MARK: - Still poses

    /// The same plan for Reduce Motion: what the cat is doing and where, as a still pose. Resting, the box,
    /// looking at and touching the yarn ball keep one pose each; walking, getting up and settling show where the
    /// cat is going instead of their frames, so the state changes on the same clock without motion.
    public func still(at time: TimeInterval) -> (frame: CatFrame, activity: CatActivity, place: Place)? {
        visibleStill(at: time)?.pose
    }

    private typealias StillPose = (frame: CatFrame, activity: CatActivity, place: Place)

    /// The duration of a still pose includes travel skipped on the way to it.
    private func visibleStill(at time: TimeInterval) -> (pose: StillPose, remaining: TimeInterval)? {
        let segments = prefix + loop
        guard !segments.isEmpty else { return nil }
        let position = locate(time)
        var index = position.index
        var remaining = -position.local
        var repeated = time >= duration
        for _ in 0..<segments.count {
            remaining += length(segments[index])
            if var still = stillPose(segments[index]) {
                // A walk can skip ahead to the next rest, even in the next pass.
                if still.frame.clip == "rest" || still.frame.clip == "box-rest" {
                    still.frame.restFacesLeft = restingLeft(before: index, repeated: repeated)
                }
                return (still, remaining)
            }
            index += 1
            if index >= segments.count {
                guard !loop.isEmpty else { return nil }
                index = prefix.count
                repeated = true
            }
        }
        return nil
    }

    private func stillPose(_ segment: Segment) -> StillPose? {
        switch segment {
        case let .clip(name, x, _, activity):
            if name == "rest" { return (CatFrame(clip: "rest", frame: 0, x: x), activity, .cushion) }
            if ["box-rest", "box-peek", "box-pet"].contains(name) {
                return (CatFrame(clip: "box-rest", frame: 0, x: x), .inBox, .box)
            }
            if name.hasPrefix("cushion-look") || name.hasPrefix("box-look") {
                // The middle of a look holds the head turned toward the ball.
                let frame = (stage.clips[name]?.frames ?? 2) / 2
                return (CatFrame(clip: name, frame: frame, x: x), activity, name.hasPrefix("box") ? .box : .cushion)
            }
            if Self.touchesToy(name), let clip = stage.clips[name] {
                let frame = CatFrame(clip: name, frame: clip.contacts.first ?? clip.frames / 2, x: x)
                return (frame, activity, floorPlace(frame))
            }
            return nil
        case let .hold(name, frame, x, _, activity):
            var pose = CatFrame(clip: name, frame: frame, x: x)
            if Self.touchesToy(name) { return (pose, activity, floorPlace(pose)) }
            // Keep the walk's ground anchor, but never freeze a foot mid-swing.
            pose.standing = name.hasPrefix("walk-")
            return (pose, activity, .floor(x: x, facing: name.hasSuffix("-l") ? -1 : 1))
        case .slide, .walk, .turn:
            return nil
        }
    }

    /// Where the cat is seen at `time`: where it is being petted, which holds it still while the plan's clock runs
    /// on; with Reduce Motion, the place of the still pose; otherwise where the plan has taken it. Rearranging and
    /// visits start from here, so the cat never leaves from a place it was not shown at.
    public func seenPlace(at time: TimeInterval, petted: Place?, reduceMotion: Bool,
                          landing: LoungeStage.Landing? = nil) -> Place {
        if !reduceMotion, time < 0, let landing, let frame = landing.frame(at: time + landing.duration) {
            return floorPlace(frame)
        }
        if let petted { return petted }
        if reduceMotion { return still(at: time)?.place ?? .cushion }
        return place(at: time)
    }

}

/// Chooses which side the cat leaves and approaches each prop from, so it walks the shortest way and turns least.
private struct Route {
    enum Target { case cushion, box, toy, toyTap }
    enum Start { case cushion, box, toyPlayed(String), floor(Double, Int) }

    let stage: LoungeStage
    let layout: LoungeLayout

    func x(_ target: Target) -> Double {
        switch target {
        case .cushion: stage.x(of: .cushion, in: layout)
        case .box: stage.x(of: .box, in: layout)
        case .toy, .toyTap: stage.x(of: .toy, in: layout)
        }
    }

    /// Where the cat stands to touch the ball once, from either side.
    var tapEntries: [(x: Double, facing: Int)] {
        entries(.toyTap).map { ($0.x, $0.facing) }
    }

    func clip(_ name: String, at target: Target, activity: CatActivity) -> CatPlan.Segment {
        .clip(name, x: x(target), duration: stage.duration(name), activity: activity)
    }

    func cushionRest(breaths: Int) -> CatPlan.Segment {
        .clip("rest", x: x(.cushion), duration: stage.duration("rest") * Double(breaths), activity: .resting)
    }

    func boxStay(breaths: Int, peek: Bool) -> [CatPlan.Segment] {
        let rest = CatPlan.Segment.clip("box-rest", x: x(.box), duration: stage.duration("box-rest") * Double(breaths),
                                        activity: .inBox)
        guard peek else { return [rest] }
        return [rest, clip("box-peek", at: .box, activity: .inBox),
                .clip("box-rest", x: x(.box), duration: stage.duration("box-rest"), activity: .inBox)]
    }

    /// The ways out of where the cat is: an optional clip, then where it stands and which way it faces.
    private func exits(_ start: Start) -> [(segment: CatPlan.Segment?, x: Double, facing: Int)] {
        switch start {
        case .cushion:
            return [("cushion-leave-r", 1), ("cushion-leave-l", -1)].map { name, facing in
                (clip(name, at: .cushion, activity: .walking), x(.cushion) + (stage.clips[name]?.end ?? 0), facing)
            }
        case .box:
            return [("box-leave-r", 1), ("box-leave-l", -1)].map { name, facing in
                (clip(name, at: .box, activity: .walking), x(.box) + (stage.clips[name]?.end ?? 0), facing)
            }
        case let .toyPlayed(name):
            // A chase turns back, while a single tap ends facing the ball.
            let facing = name == "play-r" || name == "tap-l" ? -1 : 1
            return [(nil, x(.toy) + (stage.clips[name]?.end ?? 0), facing)]
        case let .floor(x, facing):
            return [(nil, x, facing)]
        }
    }

    /// The ways into the target: where the cat must stand, facing which way, and the clip that follows.
    private func entries(_ target: Target) -> [(x: Double, facing: Int, segment: CatPlan.Segment)] {
        switch target {
        case .cushion:
            return [("cushion-settle-from-l", 1), ("cushion-settle-from-r", -1)].map { name, facing in
                (x(.cushion) + (stage.clips[name]?.start ?? 0), facing, clip(name, at: .cushion, activity: .walking))
            }
        case .box:
            return [("box-enter-from-l", 1), ("box-enter-from-r", -1)].map { name, facing in
                (x(.box) + (stage.clips[name]?.start ?? 0), facing, clip(name, at: .box, activity: .walking))
            }
        case .toy:
            return [("play-r", 1), ("play-l", -1)].map { name, facing in
                (x(.toy) + (stage.clips[name]?.start ?? 0), facing, clip(name, at: .toy, activity: .playing))
            }
        case .toyTap:
            return [("tap-r", 1), ("tap-l", -1)].map { name, facing in
                (x(.toy) + (stage.clips[name]?.start ?? 0), facing, clip(name, at: .toyTap, activity: .playing))
            }
        }
    }

    /// Goes to the yarn ball, plays and comes back to the cushion.
    func toyAndBack(start: Start, singleTouch: Bool = false) -> [CatPlan.Segment] {
        let there = travel(start: start, to: singleTouch ? .toyTap : .toy)
        var play = singleTouch ? "tap-r" : "play-r"
        if case let .clip(name, _, _, _)? = there.last { play = name }
        return there + travel(start: .toyPlayed(play), to: .cushion)
    }

    func travel(start: Start, to target: Target) -> [CatPlan.Segment] {
        var best: (cost: Double, segments: [CatPlan.Segment])?
        for exit in exits(start) {
            for entry in entries(target) {
                var segments: [CatPlan.Segment] = exit.segment.map { [$0] } ?? []
                var entrySegment = entry.segment
                var facing = exit.facing
                var cost = 0.0
                var distance = entry.x - exit.x
                // Where the cat stands before the entry clip starts.
                var standing = entry.x
                // A short gap is closed while the cat gets up, or while it settles, instead of by walking.
                if abs(distance) > 0.002, abs(distance) <= CatPlan.slideLimit {
                    // On the way home, shorten the approach to the cushion.
                    // Moving the box jump instead would drag the planted paws.
                    if target != .cushion, case let .clip(name, x, _, activity)? = exit.segment {
                        segments[segments.count - 1] = .slide(name, x: x, from: 0, to: distance, activity: activity)
                        cost += abs(distance) * 0.5
                        distance = 0
                    } else if case let .clip(name, x, _, activity) = entry.segment, !CatPlan.touchesToy(name) {
                        entrySegment = .slide(name, x: x, from: -distance, to: 0, activity: activity)
                        cost += abs(distance) * 0.5
                        standing = exit.x
                        distance = 0
                    }
                }
                if abs(distance) > 0.002 {
                    let direction = distance > 0 ? 1 : -1
                    if direction != facing {
                        segments.append(.turn(x: exit.x, to: direction))
                        cost += 0.12
                        facing = direction
                    }
                    segments.append(.walk(from: exit.x, to: entry.x))
                    cost += abs(distance)
                }
                if facing != entry.facing {
                    segments.append(.turn(x: abs(entry.x - exit.x) <= 0.002 ? exit.x : standing, to: entry.facing))
                    cost += 0.12
                }
                // Standing far past the room's edge hides most of the cat.
                if entry.x < 0.06 || entry.x > 0.94 { cost += 1 }
                segments.append(entrySegment)
                if best == nil || cost < best!.cost { best = (cost, segments) }
            }
        }
        return best?.segments ?? []
    }
}

private extension Route.Start {
    init(_ place: CatPlan.Place) {
        switch place {
        case .cushion: self = .cushion
        case .box: self = .box
        case let .floor(x, facing): self = .floor(x, facing)
        }
    }
}

/// A small, fixed random sequence (SplitMix64), so a seed always gives the same routine.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
