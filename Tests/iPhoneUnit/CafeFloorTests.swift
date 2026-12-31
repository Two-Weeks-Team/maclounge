import Foundation
import CoreGraphics
import XCTest

final class CafeFloorTests: XCTestCase {
    private func floor() throws -> CafeFloor {
        try XCTUnwrap(CafeFloor(folder: Bundle(for: Self.self).resourceURL))
    }

    func testManifestOriginsAndOverlapsAreInOneSpace() throws {
        let floor = try floor()
        XCTAssertEqual(floor.canvas, CGSize(width: 1170, height: 844))
        XCTAssertEqual(floor.center, 390)
        XCTAssertEqual(floor.layers("day").map(\.name),
                       ["cafe-day-left", "cafe-day-center", "cafe-day-right", "cafe-day-espresso"])
        XCTAssertEqual(floor.layers("day").map(\.rect), [
            CGRect(x: 0, y: 0, width: 400, height: 844),
            CGRect(x: 384, y: 0, width: 408, height: 844),
            CGRect(x: 768, y: 0, width: 402, height: 844),
            CGRect(x: 650, y: 250, width: 122, height: 124)
        ])
        for light in ["day", "dusk", "night"] {
            let layers = floor.layers(light)
            XCTAssertEqual(layers.map(\.clip.minX), [0, 390, 780, 650])
            XCTAssertEqual(layers.map(\.clip.maxX), [390, 780, 1170, 772])
            for x in 0...780 {
                let visible = floor.visibleLayers(light, x: Double(x))
                XCTAssertLessThanOrEqual(visible.count, 3)
                XCTAssertTrue(visible.allSatisfy { $0.name.contains("-\(light)-") })
                XCTAssertEqual(visible.contains { $0.name.hasSuffix("espresso") }, x > 260 && x < 772)
            }
        }
    }

    func testOneDominantLightingForEachSunAltitude() {
        XCTAssertEqual(CafeFloor.light(-9), "night")
        XCTAssertEqual(CafeFloor.light(-5.01), "night")
        XCTAssertEqual(CafeFloor.light(-5), "dusk")
        XCTAssertEqual(CafeFloor.light(3.49), "dusk")
        XCTAssertEqual(CafeFloor.light(3.50), "day")
        XCTAssertEqual(CafeFloor.light(20), "day")
    }

    func testStableAppearanceAndInitialPositions() throws {
        let floor = try floor()
        let first = floor.appearance(device: "mac-a", agent: "actor-11")
        XCTAssertNotEqual(first, floor.appearance(device: "mac-a", agent: "actor-12"))
        XCTAssertEqual(first, try self.floor().appearance(device: "mac-a", agent: "actor-11"))
        for count in 1...3 {
            for slot in 0..<count {
                let pose = floor.pose(slot: slot, count: count, elapsed: 0, still: false)
                XCTAssertGreaterThanOrEqual(pose.x - 64, 390)
                XCTAssertLessThanOrEqual(pose.x + 64, 780)
                XCTAssertEqual(pose.rect.minY + 302 * 128 / 400, pose.y, accuracy: 0.001)
                XCTAssertEqual(pose.rect.midX, pose.x)
                XCTAssertGreaterThanOrEqual(pose.hit.width * 284 / 390, 44)
                XCTAssertGreaterThanOrEqual(pose.hit.height * 284 / 390, 44)
            }
        }
    }

    func testTapKeepsAVisibleAnimalAcrossTheWalkToSleepBoundary() throws {
        let floor = try floor()
        let actor = "actor-11"
        let pet = floor.appearance(device: "mac-a", agent: actor)
        let before = floor.pose(slot: 0, count: 2, elapsed: 1.90, still: false)
        let after = floor.pose(slot: 0, count: 2, elapsed: 1.93, still: false)
        let point = CGPoint(x: 274.67 + floor.center, y: 663)
        for pose in [before, after] {
            XCTAssertTrue(try XCTUnwrap(pose.target(at: floor.center, scale: 1)).contains(point))
        }
        XCTAssertEqual(before.action, "walk")
        XCTAssertEqual(after.action, "sleep")
        func decoded(_ action: String) throws -> CafeFloor.Artwork<String> {
            let name = "cafe-\(pet)-\(action)"
            // Unit bundles contain the manifests only. Exercise the same tile
            // cropping with a strip in memory, without adding the app artwork.
            let width = (action == "walk" ? 16 : 8) * 400
            let strip = try XCTUnwrap(CGContext(data: nil, width: width, height: 320, bitsPerComponent: 8,
                                               bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                               bitmapInfo: CGImageAlphaInfo.none.rawValue))
            let image = try XCTUnwrap(strip.makeImage())
            return .init(images: [name: image], strips: [actor: name])
        }
        let walking = try decoded(before.action)
        let next = "cafe-\(pet)-sleep"
        XCTAssertNotNil(walking.tile(for: actor, strip: "cafe-\(pet)-walk", frame: before.frame))
        // The new pose is already on screen, but its strip has not decoded yet.
        XCTAssertNotNil(walking.tile(for: actor, strip: next, frame: after.frame))
        XCTAssertNil(walking.tile(for: "actor-12", strip: next, frame: after.frame))
        let sleeping = try decoded(after.action)
        XCTAssertNotNil(sleeping.tile(for: actor, strip: next, frame: after.frame))
    }

    func testWalkSpeedRestDistanceAndVisibility() throws {
        let floor = try floor()
        let dt = 0.61 / 16
        for count in 1...CafeFloor.capacity {
            var prior = [CafeFloor.Pose]()
            var actions = [Int: Set<String>]()
            for step in 0...1200 {
                let poses = (0..<count).map { floor.pose(slot: $0, count: count, elapsed: dt * Double(step), still: false) }
                for (i, pose) in poses.enumerated() {
                    XCTAssertTrue((70.2...1099.8).contains(pose.x))
                    XCTAssertTrue((595.02...751.16).contains(pose.y))
                    XCTAssertTrue((0..<(pose.action == "walk" ? 16 : 8)).contains(pose.frame))
                    actions[i, default: []].insert(pose.action)
                    if !prior.isEmpty {
                        let delta = pose.x - prior[i].x
                        XCTAssertLessThanOrEqual(abs(delta), 2.56 + 0.0001)
                        if pose.action == "walk" && prior[i].action == "walk" {
                            XCTAssertEqual(delta, pose.mirrored ? -2.56 : 2.56, accuracy: 0.0001)
                        }
                    }
                    for other in poses.dropFirst(i + 1) {
                        XCTAssertFalse(pose.hit.intersects(other.hit))
                    }
                }
                for x in stride(from: 0.0, through: 780.0, by: 15.0) {
                    let visible = poses.filter { $0.visible(at: x) }
                    XCTAssertLessThanOrEqual(visible.count, 4)
                }
                prior = poses
            }
            for set in actions.values {
                XCTAssertTrue(set.contains("walk") && set.isSuperset(of: ["sleep", "sit"]))
                XCTAssertFalse(set.contains("carry"))
            }
        }
    }

    func testStillFramesAndTapTargetsStayAtTheirPosition() throws {
        let floor = try floor()
        let moving = floor.pose(slot: 0, count: 1, elapsed: 1.7, still: false)
        let stopped = floor.pose(slot: 0, count: 1, elapsed: 1.7, still: true)
        XCTAssertEqual(moving.x, stopped.x)
        XCTAssertEqual(moving.y, stopped.y)
        XCTAssertEqual(stopped.action, "sit")
        XCTAssertEqual(stopped.frame, 0)
        XCTAssertFalse(stopped.visible(at: 0))
        XCTAssertTrue(stopped.visible(at: 390))
        XCTAssertNil(CafeFloor(folder: nil))
    }

    func testRosterNeedsAUsableInitialPositionEvenWhenOnlyTheHighlightIsVisible() throws {
        let floor = try floor()
        for seconds in [4.95, 6.0] {
            let pose = floor.pose(slot: 1, count: 2, elapsed: seconds, still: true)
            XCTAssertEqual(pose.visible(at: floor.center), seconds == 4.95)
            XCTAssertEqual(pose.highlight.maxX > floor.center, seconds == 4.95)
            XCTAssertEqual(pose.x, floor.pose(slot: 1, count: 2, elapsed: seconds, still: false).x)
            for width in [390.0, 393.0] {
                let scale = width / 390
                XCTAssertNil(pose.target(at: floor.center, scale: scale))
                let initial = floor.entryOffset(for: pose)
                print("Roster", seconds, pose.x, initial, pose.highlight.maxX - initial)
                XCTAssertNotNil(pose.target(at: initial, scale: scale))
            }
        }
    }

    func testRosterPlacementClampsBothEndsAndKeepsTheDefaultWithoutASelection() throws {
        let floor = try floor()
        XCTAssertEqual(floor.entryOffset(for: nil), floor.center)
        for (slot, expected) in [(0, 390.0), (5, 0.0), (6, 780.0)] {
            let pose = floor.pose(slot: slot, count: 7, elapsed: 0, still: true)
            let initial = floor.entryOffset(for: pose)
            XCTAssertEqual(initial, expected)
            for width in [320.0, 390, 393, 430] {
                let scale = width / 390
                let target = try XCTUnwrap(pose.target(at: initial, scale: scale))
                XCTAssertGreaterThanOrEqual(target.width, 44)
                XCTAssertGreaterThanOrEqual(target.height, 44)
                XCTAssertGreaterThanOrEqual(target.minX, initial * scale)
                XCTAssertLessThanOrEqual(target.maxX, (initial + 390) * scale)
            }
        }
    }

    func testFrontSelectionLeavesTheRightMemberReachableAtTwoSeconds() throws {
        let floor = try floor()
        let poses = (0..<3).map { floor.pose(slot: $0, count: 3, elapsed: 2, still: true) }
        let front = poses[0]
        let formerlyBlocked = CGPoint(x: front.x, y: front.y - 116)
        XCTAssertEqual(formerlyBlocked.x - floor.center, 276.92, accuracy: 0.001)
        XCTAssertEqual(formerlyBlocked.y, 585)
        XCTAssertEqual(poses.indices.filter { poses[$0].hit.contains(formerlyBlocked) }, [2])
        XCTAssertFalse(front.highlight.contains(formerlyBlocked))
        let feet = CGPoint(x: front.highlight.midX, y: front.highlight.midY)
        XCTAssertEqual(poses.indices.filter { poses[$0].hit.contains(feet) }, [0])
        XCTAssertTrue(front.rect.contains(front.highlight))
    }

    func testFloorHighlightStaysWithOnePetAtEveryScaleAndScrollTarget() throws {
        let floor = try floor()
        XCTAssertEqual(CafeFloor.capacity, 7)
        for count in 1...CafeFloor.capacity {
            for step in 0..<720 {
                let poses = (0..<count).map { floor.pose(slot: $0, count: count, elapsed: Double(step) / 12, still: false) }
                for (index, pose) in poses.enumerated() {
                    XCTAssertTrue(pose.rect.contains(pose.highlight))
                    XCTAssertTrue(pose.hit.contains(pose.highlight))
                    XCTAssertEqual(pose.highlight.midX, pose.x, accuracy: 0.001)
                    for (i, other) in poses.enumerated() where index != i {
                        XCTAssertFalse(pose.highlight.intersects(other.hit))
                    }
                    for width in [320.0, 375, 390, 430] {
                        XCTAssertGreaterThanOrEqual(pose.hit.width * width / 390, 44)
                        XCTAssertGreaterThanOrEqual(pose.hit.height * width / 390, 44)
                    }
                    // The roster scrolls to the member, clamped at the outer edges.
                    let left = floor.entryOffset(for: pose)
                    XCTAssertGreaterThanOrEqual(pose.rect.minX, left)
                    XCTAssertLessThanOrEqual(pose.rect.maxX, left + 390)
                }
            }
        }
    }
}
