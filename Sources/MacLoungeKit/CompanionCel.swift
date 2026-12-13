import Foundation

/// All poses share a 400 × 320 camera and the same floor.
public struct CompanionCel: Equatable, Sendable {
    public let name: String
    public let mirrored: Bool
    public let width: Double
    public let height: Double
    public let baseline: Double

    // The reaching drawings were drawn facing left. All other originals face right.
    var facesLeft: Bool { name.hasPrefix("reach-") ? !mirrored : mirrored }

    private init(_ name: String, mirror: Bool) {
        self.name = name
        mirrored = mirror
        width = Self.walkWidth
        height = width * 320 / 400
        baseline = width * 302 / 400
    }

    static let walkWidth = 0.38 * 400 / 370

    /// Each drawing advances eight pixels while a planted paw travels eight pixels back.
    static let walkFrames = 16
    static let stepWidth = 8 * walkWidth / 400
    public static let walkSampleInterval: TimeInterval = 1.0 / 30

    static func step(distance: Double) -> (frame: Int, distance: Double) {
        // Travel is negative on the way off the cushion, before the floor cycle starts.
        let index = floor(distance / stepWidth)
        let frame = Int(index - floor(index / Double(walkFrames)) * Double(walkFrames))
        return (frame, index * stepWidth)
    }

    static func rest(_ index: String, mirror: Bool = false) -> Self {
        Self("repose-\(index)", mirror: mirror)
    }

    static func rise(_ index: Int, left: Bool) -> Self {
        Self("rise-\(index)", mirror: left)
    }

    static func walk(_ index: Int, left: Bool) -> Self {
        Self("walk-\(index % walkFrames)", mirror: left)
    }

    static func reach(_ index: Int, left: Bool) -> Self {
        Self("reach-\(index)", mirror: !left)
    }

    static func strip(_ clip: String, _ frame: Int, left: Bool) -> Self {
        Self("cat-\(clip)@\(frame)", mirror: left)
    }
}

extension CatFrame {
    /// The fully closed blink distinguishes petting from an open-eyed look at the ball.
    public static let stillPetFrame = 15

    /// Keep the floor clip and its ground sample, changing only the drawing.
    public var pettedOnFloor: CatFrame {
        var pose = self
        pose.restFacesLeft = companion.facesLeft
        pose.isPurringOnFloor = true
        return pose
    }

    /// Cross the rim at the top of the recorded jump. Drawing the front wall
    /// for the whole clip hides the face during the approach and after landing.
    public var behindBoxFront: Bool {
        if clip.hasPrefix("box-enter-from-") { return frame >= 22 }
        if clip.hasPrefix("box-leave-") { return frame < 13 }
        return clip.hasPrefix("box-")
    }

    /// Use the room rig for travel and the companion's drawings for every pose.
    public var companion: CompanionCel {
        if isPurringOnFloor { return .rest("5", mirror: restFacesLeft) }
        let left = clip.hasSuffix("-l")
        if turning { return .strip("stand", min(5, frame), left: left) }
        if standing { return .rise(3, left: left) }
        if clip.hasPrefix("walk-") { return .walk(frame, left: left) }
        if clip == "pet" || clip == "box-pet" {
            let blink = [2, 3, 5, 13, 15, 17, 19, 26, 28, 30]
            let index = blink.prefix { frame >= $0 }.count
            return .rest(String(min(index, 10 - index)), mirror: restFacesLeft)
        }
        if clip.contains("-look-") || clip == "box-peek" {
            let end = clip == "box-peek" ? 35 : (clip.hasPrefix("box") ? 27 : 25)
            let lift = max(0, min(3, frame / 2, (end - frame) / 2))
            return .rest(String(lift), mirror: clip == "box-peek" || frame < 2 ? restFacesLeft : left)
        }
        if clip.hasPrefix("play-") || clip.hasPrefix("tap-") {
            let twice = clip.hasPrefix("play-")
            let distance = twice ? min(abs(frame - 10), abs(frame - 15)) : abs(frame - 9)
            if distance >= 6 { return .rise(min(3, distance - 5), left: twice && frame > 15 ? !left : left) }
            return .reach(max(0, 3 - distance), left: left)
        }
        if clip.contains("-leave-") {
            if frame == 0 { return .rest("0", mirror: restFacesLeft) }
            if frame < 10 { return .rise(min(3, (frame - 1) / 2), left: left) }
            if clip.hasPrefix("box-leave-") {
                // Stretch over the rim, land low, then stand up on the floor.
                let pose = frame < 15 ? 3 : (frame < 17 ? 2 : min(3, 1 + (frame - 17) / 2))
                return .rise(pose, left: left)
            }
            return .walk(frame - 10, left: left)
        }
        if clip.hasPrefix("box-enter-from-"), (0...27).contains(frame) {
            // The rig plants both feet before the jump. Hold, lean, crouch, then
            // stretch over the rim and absorb the landing without cycling a walk.
            let pose: Int
            switch frame {
            case 0...8: pose = 3
            case 9...15: pose = 2
            case 16...18: pose = 1
            case 19...20, 24...25: pose = 2
            default: pose = 3
            }
            return .rise(pose, left: !left)
        }
        if clip.contains("-from-") {
            // The cat faces right on entry from the left. It lands before settling.
            let remaining = (clip.hasPrefix("box") ? 41 : 27) - frame
            if remaining <= 1 { return .rest("0", mirror: !left) }
            if remaining < 15 { return .rise(min(3, (remaining - 2) / 3), left: !left) }
            return .walk(frame, left: !left)
        }
        if dozing {
            if frame < 5 { return .strip("tuck", frame, left: restFacesLeft) }
            if frame >= 30 { return .strip("tuck", 34 - frame, left: restFacesLeft) }
            return .strip("sleep", (frame - 5) * 8 / 25, left: restFacesLeft)
        }
        if (5...10).contains(frame) {
            return .rest(String([1, 3, 5, 5, 3, 1][frame - 5]), mirror: restFacesLeft)
        }
        if (13...20).contains(frame) { return .rest("breath", mirror: restFacesLeft) }
        if (27...28).contains(frame) { return .rest("ear", mirror: restFacesLeft) }
        return .rest("0", mirror: restFacesLeft)
    }
}

extension CatFrame {
    public func drawing(on path: [[Double]]) -> (cel: CompanionCel, dx: Double, dy: Double)? {
        // Floor walks have one fixed ground line, independent of the number of drawings.
        let sample = clip.hasPrefix("walk-") ? 0 : frame
        guard path.indices.contains(sample), path[sample].count == 2 else { return nil }
        var dx = path[sample][0]
        let dy = path[sample][1]
        // The last steps on the cushion and the steps on the rug are one walk.
        // Register both the drawing and its position without moving the plan's anchor.
        let leaving = clip.hasPrefix("cushion-leave-")
        if leaving || clip.hasPrefix("cushion-settle-"),
           let original = (leaving ? path.last : path.first)?.first, original != 0 {
            let edge = original + cushionReach
            dx += cushionReach * (dx / original)
            guard leaving ? frame >= 10 : frame < 13 else { return (companion, dx, dy) }
            let left = clip.hasSuffix("-l") == leaving
            let direction = left ? -1.0 : 1.0
            let travel = approachDistance + (dx - edge) * direction
            // Snap to the nearest step on departure so the final drawing meets the floor.
            let lead = leaving ? CompanionCel.stepWidth / 2 : 0
            let step = CompanionCel.step(distance: travel + lead)
            let pose = isPurringOnFloor ? companion : CompanionCel.walk(step.frame, left: left)
            return (pose, dx + direction * (step.distance - travel), dy)
        }
        // The box path changes depth while the original rig crouches. A flat
        // drawing must stay on the rug until takeoff and from touchdown onward.
        let entering = clip.hasPrefix("box-enter-")
        if entering || clip.hasPrefix("box-leave-") {
            let plant = entering ? 15 : 17
            let apex = entering ? 22 : 13
            if path.indices.contains(apex), path.indices.contains(plant),
               let floor = (entering ? path.first : path.last)?.last,
               let base = path[plant].last, let peak = path[apex].last, base > peak {
                if entering ? frame <= plant : frame >= plant { return (companion, dx, floor) }
                if entering ? frame < apex : frame > apex {
                    let progress = (base - dy) / (base - peak)
                    return (companion, dx, floor + (peak - floor) * progress)
                }
            }
        }
        return (companion, dx, dy)
    }
}
