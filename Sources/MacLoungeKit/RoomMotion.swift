import Foundation

/// Positions in the 390 × 844 artwork are paw contacts. The sprite canvas never changes size.
public enum RoomMotion {
    public struct Pose: Sendable {
        public var clip: String
        public var frame: Int
        public var x, y, direction, tilt: Double

        public var image: String {
            switch clip {
            case "walk": "walk-\(frame)"
            case "gaze", "lower", "eat", "sip", "left", "right", "dream": "living-\(clip)@\(frame)"
            default: "cat-\(clip)@\(frame)"
            }
        }
    }

    struct Step: Sendable {
        let clip: String
        let start, end: Double
        let first, last, repeats: Int
        let x, y, targetX, targetY, direction, rise: Double
    }

    /// Where the cushion, the box and the yarn ball stand on the living room floor, from the Mac's room. The spots are
    /// the Mac's left, middle and right, in the same order; x is the paw line of the 390-point room.
    public struct Floor: Hashable, Sendable {
        public static let spots: [Double] = [70, 195, 320]
        /// The floor the cat walks on.
        public static let floorY = 664.0
        /// Where the cat sits on the cushion and inside the box.
        public static let cushionY = 652.0
        public static let boxY = 622.0

        public let cushion, box, toy: Double

        public init(_ layout: LoungeLayout) {
            cushion = Self.spots[layout.spot(of: .cushion).rawValue]
            box = Self.spots[layout.spot(of: .box).rawValue]
            toy = Self.spots[layout.spot(of: .toy).rawValue]
        }

        public static let standard = Floor(.standard())
    }

    private static var tours: [Floor: [Step]] = [:]
    private static let lock = NSLock()

    private static func tour(_ floor: Floor) -> [Step] {
        lock.lock()
        defer { lock.unlock() }
        if let made = tours[floor] { return made }
        let made = makeTour(floor)
        tours[floor] = made
        return made
    }

    /// Writes a track of steps from where the cat is: walks keep one pace, jumps arc, turns pivot in place.
    struct Track {
        var steps: [Step] = []
        var x, y, direction: Double
        var time = 0.0

        mutating func play(_ clip: String, _ seconds: Double, _ first: Int, _ last: Int, times: Int = 1,
                           toX: Double? = nil, toY: Double? = nil, rise: Double = 0) {
            steps.append(Step(clip: clip, start: time, end: time + seconds, first: first, last: last,
                              repeats: times, x: x, y: y, targetX: toX ?? x, targetY: toY ?? y,
                              direction: direction, rise: rise))
            time += seconds
            x = toX ?? x
            y = toY ?? y
        }
        mutating func pivot() {
            play("stride", 0.16, 0, 5)
            play("pivot", 0.64, 0, 16)
            direction *= -1
            play("stride", 0.16, 5, 0)
        }
        mutating func face(_ target: Double) {
            if (target - x) * direction < 0 { pivot() }
        }
        /// Walks at the one walking speed. The last cycle may be short, so the cat stops on the spot itself.
        mutating func walk(to target: Double) {
            guard abs(target - x) > 0.5 else { return }
            face(target)
            let distance = abs(target - x)
            play("stride", 0.2, 0, 5)
            play("walk", distance / speed, 0, 15, times: max(1, Int((distance / 40.96).rounded(.up))), toX: target)
            play("stride", 0.2, 5, 0)
        }
        mutating func jump(_ targetX: Double, _ targetY: Double, _ height: Double) {
            play("spring", 0.32, 0, 7)
            play("leap", 0.34 + abs(targetY - y) * 0.0013, 0, 8, toX: targetX, toY: targetY, rise: height)
            play("land", 0.36, 0, 7)
        }
        mutating func stand() { play("stand", 0.38, 0, 5) }
        mutating func sit() { play("stand", 0.42, 5, 0) }
        mutating func meal(_ name: String, _ seconds: Double, _ count: Int) {
            play("lower", 0.61, 0, 7, toY: 682)
            play(name, seconds, 0, 7, times: count)
            play("lower", 0.59, 7, 0, toY: Floor.floorY)
        }
        /// Off the cushion or out of the box, onto the floor beside it.
        mutating func down() {
            if y < Floor.floorY { jump(x + direction * 24, Floor.floorY, 10) }
        }
        /// From the floor onto the cushion, seated and facing into the room.
        /// The side of `target` the cat is on, so it walks up to things without crossing them.
        func side(of target: Double) -> Double { x > target ? 1 : -1 }

        mutating func toCushion(_ floor: Floor) {
            walk(to: floor.cushion + side(of: floor.cushion) * 24)
            face(floor.cushion)
            jump(floor.cushion, Floor.cushionY, 8)
            if direction < 0 { pivot() }
            sit()
        }
        /// A few swats at the yarn ball from beside it.
        mutating func play(with floor: Floor) {
            walk(to: floor.toy + side(of: floor.toy) * 34)
            face(floor.toy)
            sit()
            play("swat", 1.1, 0, 5, times: 3)
            play("happy", 0.6, 0, 5)
            stand()
        }
    }

    /// The day in the living room: meals at the two bowls, the box, the yarn ball and a nap on the cushion where the
    /// Mac put them, then the TV and the window. It starts and ends seated on the cushion.
    private static func makeTour(_ floor: Floor) -> [Step] {
        var t = Track(x: floor.cushion, y: Floor.cushionY, direction: 1)
        t.play("listen", 1.55, 0, 7)
        t.stand()
        t.down()
        t.walk(to: 93)
        t.meal("eat", 2.6, 3)
        t.walk(to: 93 + 5 * 40.96)
        t.meal("sip", 2.4, 5)
        t.sit()
        t.play("groom", 0.91, 0, 7)
        t.play("wash", 1.25, 0, 7)
        t.stand()
        // The box: in, a short rest with only the head above its front, and out.
        t.walk(to: floor.box + t.side(of: floor.box) * 30)
        t.face(floor.box)
        t.jump(floor.box, Floor.boxY, 12)
        t.sit()
        t.play("listen", 1.2, 0, 7)
        t.play("tuck", 0.48, 0, 4)
        t.play("sleep", 3.2, 0, 7)
        t.play("tuck", 0.48, 4, 7)
        t.stand()
        t.down()
        t.play(with: floor)
        // The nap on the cushion.
        t.walk(to: floor.cushion + t.side(of: floor.cushion) * 24)
        t.face(floor.cushion)
        t.jump(floor.cushion, Floor.cushionY, 8)
        t.sit()
        t.play("knead", 2.1, 0, 7, times: 2)
        t.play("settle", 0.54, 0, 5)
        t.play("tuck", 0.48, 0, 4)
        t.play("sleep", 9.6, 0, 7, times: 3)
        t.play("tuck", 0.48, 4, 7)
        t.play("roll", 1.55, 0, 16)
        t.play("settle", 0.54, 5, 0)
        t.stand()
        t.play("stretch", 1.6, 0, 7)
        t.down()
        // The TV stand and the window, as before.
        t.walk(to: 93)
        t.face(68)
        t.jump(68, 554, 15)
        if t.direction > 0 { t.pivot() }
        t.sit()
        t.play("gaze", 0.72, 0, 7)
        t.play("gaze", 6, 7, 14, times: 2)
        t.play("gaze", 0.6, 7, 0)
        t.stand()
        t.jump(102, 253, 17)
        if t.direction < 0 { t.pivot() }
        t.play("stride", 0.2, 0, 5)
        t.play("walk", 2 * 0.61, 0, 15, times: 2, toX: 102 + 2 * 40.96)
        t.play("stride", 0.2, 5, 0)
        t.sit()
        t.play("happy", 0.6, 0, 5)
        t.play("wave", 1.25, 0, 7)
        t.stand()
        t.pivot()
        t.play("stride", 0.2, 0, 5)
        t.play("walk", 2 * 0.61, 0, 15, times: 2, toX: 102)
        t.play("stride", 0.2, 5, 0)
        t.jump(66, 554, 19)
        t.pivot()
        t.jump(93, Floor.floorY, 15)
        t.toCushion(floor)
        return t.steps
    }

    /// Where the cat goes to tell the user about a signal.
    public enum Spot: String, Sendable { case tvTop, box }

    /// An errand for a signal: from wherever the cat is to its spot, the moves that draw the user's eye, and a still
    /// seated pose it keeps while the signal lasts. Only clips the routine already draws are used.
    public struct Errand: Sendable {
        /// The TV's top, where the routine walks between x 102 and 184. The cat sits left of the TV's middle so the
        /// fishing wand's feather can hang to its right.
        public static let tvSeat = 122.0
        public static let tvTopY = 253.0

        fileprivate let steps: [Step]
        public let spot: Spot
        /// The seated pose held until the signal ends. It does not move, so the room can stop redrawing.
        public let hold: Pose
        public var duration: Double { steps.last?.end ?? 0 }

        public init(from pose: Pose, to spot: Spot, floor: Floor) {
            self.spot = spot
            var t = Track(x: pose.x, y: pose.y, direction: pose.direction)
            if t.y > Floor.floorY { t.play("lower", 0.4, 7, 0, toY: Floor.floorY) }
            switch spot {
            case .tvTop:
                if abs(t.y - Self.tvTopY) > 1 {
                    Self.toFloor(&t)
                    // The routine's own way up: the TV stand, then the TV's top.
                    t.walk(to: 93)
                    t.face(68)
                    t.jump(68, 554, 15)
                    t.jump(102, Self.tvTopY, 17)
                }
                if t.direction < 0 { t.pivot() }
                t.walk(to: Self.tvSeat)
                t.face(Self.tvSeat + 60)
                t.sit()
                t.play("swat", 1.1, 0, 5, times: 2)
                t.play("wave", 1.25, 0, 7)
            case .box:
                let inside = abs(t.x - floor.box) < 1 && abs(t.y - Floor.boxY) < 1
                if !inside {
                    Self.toFloor(&t)
                    t.walk(to: floor.box + t.side(of: floor.box) * 30)
                    t.face(floor.box)
                    t.jump(floor.box, Floor.boxY, 12)
                    t.sit()
                }
                t.play("wave", 1.25, 0, 7)
            }
            steps = t.steps
            hold = Pose(clip: "listen", frame: 0, x: t.x, y: t.y, direction: t.direction, tilt: 0)
        }

        public func pose(at time: Double, graph: Double? = nil) -> Pose {
            guard time < duration, !steps.isEmpty else { return hold }
            return RoomMotion.pose(in: steps, at: max(0, time), graph: graph)
        }

        /// Back down to the cushion once the signal ends, where the day starts again.
        public func homeward(floor: Floor) -> Trip {
            var t = Track(x: hold.x, y: hold.y, direction: hold.direction)
            t.stand()
            Self.toFloor(&t)
            t.toCushion(floor)
            return Trip(steps: t.steps)
        }

        /// Down to the floor the way the routine comes down: from the TV's top by the stand, from the stand, or a hop
        /// out of the box or off the cushion.
        fileprivate static func toFloor(_ t: inout Track) {
            if abs(t.y - tvTopY) < 1 {
                if t.direction > 0 { t.pivot() }
                t.walk(to: 102)
                t.jump(66, 554, 19)
                t.pivot()
                t.jump(93, Floor.floorY, 15)
            } else if abs(t.y - 554) < 1 {
                t.jump(93, Floor.floorY, 15)
            } else {
                t.down()
            }
        }
    }

    /// A trip the user starts by tapping the yarn ball twice: from where the cat is to the ball, a few swats, and back
    /// to the cushion, where the day starts again.
    public struct Trip: Sendable {
        fileprivate let steps: [Step]
        public var duration: Double { steps.last?.end ?? 0 }

        fileprivate init(steps: [Step]) { self.steps = steps }

        public init(from pose: Pose, floor: Floor) {
            var t = Track(x: pose.x, y: pose.y, direction: pose.direction)
            if t.y > Floor.floorY { t.play("lower", 0.4, 7, 0, toY: Floor.floorY) }
            if t.y < Floor.floorY {
                t.jump(t.x + t.direction * 24, Floor.floorY, abs(t.y - Floor.floorY) > 30 ? 15 : 10)
            }
            t.play(with: floor)
            t.toCushion(floor)
            steps = t.steps
        }

        public func pose(at time: Double, graph: Double? = nil) -> Pose {
            RoomMotion.pose(in: steps, at: min(max(0, time), duration - 0.0001), graph: graph)
        }

        public func still(at time: Double) -> Pose {
            RoomMotion.still(in: steps, at: min(max(0, time), duration - 0.0001))
        }
    }

    /// The pose to show with Reduce Motion: the routine keeps its clock, but the cat is shown at its last still pose
    /// while it walks, jumps or turns, so it moves from place to place without travel frames.
    public static func still(at time: Double, floor: Floor = .standard) -> Pose {
        let tour = tour(floor)
        return still(in: tour, at: max(0, time).truncatingRemainder(dividingBy: tour.last!.end))
    }

    private static func still(in steps: [Step], at t: Double) -> Pose {
        let now = steps.firstIndex(where: { t < $0.end }) ?? steps.count - 1
        // The last still step, or for a trip that starts on the move, the first one ahead.
        let index = steps[...now].lastIndex { !moving.contains($0.clip) }
            ?? steps.firstIndex { !moving.contains($0.clip) } ?? now
        let step = steps[index]
        return pose(in: [step], at: step.start + (step.end - step.start) / 2)
    }

    /// Clips that carry the cat from one place or pose to another.
    public static let moving: Set<String> = ["walk", "stride", "pivot", "spring", "leap", "land", "stand", "lower"]

    /// The pose seated on the cushion that UI tests and Reduce Motion's first frame hold.
    public static func resting(on floor: Floor) -> Pose {
        Pose(clip: "settle", frame: 5, x: floor.cushion, y: Floor.cushionY, direction: 1, tilt: 0)
    }

    /// When the cat has sat down inside the box in the day's routine.
    public static func boxTime(_ floor: Floor = .standard) -> Double {
        let tour = tour(floor)
        let inside = tour.first { abs($0.x - floor.box) < 1 && abs($0.y - Floor.boxY) < 1 && $0.clip == "listen" }
        return inside.map { ($0.start + $0.end) / 2 } ?? 0
    }

    /// Points per second of walking.
    public static let speed = 40.96 / 0.61

    public static func duration(_ floor: Floor = .standard) -> Double { tour(floor).last!.end }

    /// A visit can interrupt any part of the tour, even a leap. Land before taking a step.
    public static func departure(from start: Pose, progress: Double) -> Pose {
        let t = min(1, max(0, progress))
        let exit = start.direction > 0 ? 460.0 : -70.0
        var pose = start
        pose.tilt = 0
        let drop = max(0, 664 - start.y)
        let jump = drop > 0 || abs(exit - start.x) > 240
        let landing = jump ? exit - start.direction * 137 : start.x
        if start.y > 664 && t < 0.1 {
            pose.clip = "lower"
            pose.frame = Int(7 * (1 - t * 10))
            pose.y = 664 + (start.y - 664) * (1 - t * 10)
            return pose
        }
        let walkStart = jump ? 0.44 : (start.y > 664 ? 0.1 : 0)
        if jump && t < walkStart {
            let ready = start.y > 664 ? 0.1 : 0
            let airborne = start.clip == "leap"
            let launch = airborne ? 0.0 : ready + 0.10
            if t < launch {
                pose.clip = "spring"
                pose.frame = min(7, Int((t - ready) * 80))
                pose.y = min(664, start.y)
            } else if t < 0.34 {
                let f = (t - launch) / (0.34 - launch)
                let arc = pow(sqrt(18.0) + sqrt(18 + drop), 2)
                pose.clip = "leap"
                let first = airborne ? start.frame : 0
                pose.frame = min(8, first + Int(f * Double(9 - first)))
                pose.x = start.x + (landing - start.x) * f
                pose.y = 664 - drop * (1 - f) - arc * f * (1 - f)
                pose.tilt = sin(.pi * f) * atan2(drop - arc * (1 - 2 * f), abs(landing - start.x) + 35)
                    * 0.49 * start.direction
            } else {
                pose.clip = "land"
                pose.frame = min(7, Int((t - 0.34) * 80))
                pose.x = landing
                pose.y = 664
            }
            return pose
        }
        pose.clip = "walk"
        pose.x = landing + (exit - landing) * (t - walkStart) / (1 - walkStart)
        pose.y = 664
        pose.frame = Int(abs(pose.x - landing) * 16 / 40.96) % 16
        return pose
    }

    /// Whether the cat sits inside the box at this pose, behind its front.
    public static func inBox(_ pose: Pose, floor: Floor) -> Bool {
        abs(pose.x - floor.box) < 1 && abs(pose.y - Floor.boxY) < 1
    }

    public static func pose(at time: Double, graph: Double? = nil, floor: Floor = .standard) -> Pose {
        let tour = tour(floor)
        return pose(in: tour, at: max(0, time).truncatingRemainder(dividingBy: tour.last!.end), graph: graph)
    }

    private static func pose(in tour: [Step], at t: Double, graph: Double? = nil) -> Pose {
        let step = tour.first { t < $0.end } ?? tour[tour.count - 1]
        let f = (t - step.start) / (step.end - step.start)
        let phase = (f * Double(step.repeats)).truncatingRemainder(dividingBy: 1)
        let span = step.last - step.first
        var frame = step.first + span.signum() * Int(phase * Double(abs(span) + 1))
        if step.clip == "walk" {
            // The feet keep the walking pace whatever the distance.
            frame = Int(abs(step.targetX - step.x) * f * 16 / 40.96) % 16
        }
        if step.clip == "gaze", step.repeats > 1 {
            let down = max(-1, min(1, 1 - 2 * (graph ?? 0.5))) * min(1, f * 6, (1 - f) * 6)
            let offset = Int((asin(down) * 4 / .pi).rounded())
            frame = 7 + (offset + 8) % 8
        }
        let dx = step.targetX - step.x, dy = step.targetY - step.y
        let arc = step.rise > 0 ? pow(sqrt(step.rise) + sqrt(step.rise + abs(dy)), 2) : 0
        let tilt = arc > 0 ? sin(.pi * f) * atan2(dy - arc * (1 - 2 * f), abs(dx) + 35) * 0.49 * step.direction : 0
        return Pose(clip: step.clip, frame: frame, x: step.x + dx * f, y: step.y + dy * f - arc * f * (1 - f),
                    direction: step.direction, tilt: tilt)
    }
}
