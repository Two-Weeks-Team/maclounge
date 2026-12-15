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

    private struct Step: Sendable {
        let clip: String
        let start, end: Double
        let first, last, repeats: Int
        let x, y, targetX, targetY, direction, rise: Double
    }

    private static let tour: [Step] = {
        var track: [Step] = []
        var x = 93.0, y = 664.0, direction = 1.0, time = 0.0
        func play(_ clip: String, _ seconds: Double, _ first: Int, _ last: Int, times: Int = 1,
                  toX: Double? = nil, toY: Double? = nil, rise: Double = 0) {
            track.append(Step(clip: clip, start: time, end: time + seconds, first: first, last: last,
                              repeats: times, x: x, y: y, targetX: toX ?? x, targetY: toY ?? y,
                              direction: direction, rise: rise))
            time += seconds
            x = toX ?? x
            y = toY ?? y
        }
        func walk(_ cycles: Int) {
            play("stride", 0.2, 0, 5)
            // Each 16-frame cycle travels 32% of the 128-point canvas.
            play("walk", 0.61 * Double(cycles), 0, 15, times: cycles, toX: x + direction * Double(cycles) * 40.96)
            play("stride", 0.2, 5, 0)
        }
        func pivot() {
            play("stride", 0.16, 0, 5)
            play("pivot", 0.64, 0, 16)
            direction *= -1
            play("stride", 0.16, 5, 0)
        }
        func jump(_ targetX: Double, _ targetY: Double, _ height: Double) {
            play("spring", 0.32, 0, 7)
            play("leap", 0.34 + abs(targetY - y) * 0.0013, 0, 8, toX: targetX, toY: targetY, rise: height)
            play("land", 0.36, 0, 7)
        }
        func stand() { play("stand", 0.38, 0, 5) }
        func sit() { play("stand", 0.42, 5, 0) }
        func meal(_ name: String, _ seconds: Double, _ count: Int) {
            play("lower", 0.61, 0, 7, toY: 682)
            play(name, seconds, 0, 7, times: count)
            play("lower", 0.59, 7, 0, toY: 664)
        }

        play("listen", 1.55, 0, 7)
        stand()
        meal("eat", 2.6, 3)
        walk(5)
        meal("sip", 2.4, 5)
        sit()
        play("groom", 0.91, 0, 7)
        play("wash", 1.25, 0, 7)
        stand()
        pivot()
        jump(284, 606, 18)
        sit()
        play("knead", 2.1, 0, 7, times: 2)
        play("settle", 0.54, 0, 5)
        play("tuck", 0.48, 0, 4)
        play("sleep", 9.6, 0, 7, times: 3)
        play("tuck", 0.48, 4, 7)
        play("roll", 1.55, 0, 16)
        play("settle", 0.54, 5, 0)
        stand()
        play("stretch", 1.6, 0, 7)
        jump(163, 630, 28)
        jump(68, 554, 15)
        pivot()
        sit()
        play("gaze", 0.72, 0, 7)
        play("gaze", 6, 7, 14, times: 2)
        play("gaze", 0.6, 7, 0)
        stand()
        jump(102, 253, 17)
        walk(2)
        sit()
        play("happy", 0.6, 0, 5)
        play("wave", 1.25, 0, 7)
        stand()
        walk(2)
        pivot()
        walk(4)
        jump(66, 554, 19)
        pivot()
        jump(93, 664, 15)
        sit()
        return track
    }()

    public static let duration = tour.last!.end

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

    public static func pose(at time: Double, graph: Double? = nil) -> Pose {
        let t = max(0, time).truncatingRemainder(dividingBy: duration)
        let step = tour.first { t < $0.end } ?? tour[0]
        let f = (t - step.start) / (step.end - step.start)
        let phase = (f * Double(step.repeats)).truncatingRemainder(dividingBy: 1)
        let span = step.last - step.first
        var frame = step.first + span.signum() * Int(phase * Double(abs(span) + 1))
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
