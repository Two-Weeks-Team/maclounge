import Foundation
import ImageIO
import XCTest
@testable import MacLoungeKit

final class CatRoutineTests: XCTestCase {
    /// The stage from the rendered art's manifest, as both apps read it.
    private static let stage: LoungeStage = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Apps/Shared/LoungeArt/lounge-art.json")
        let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let room = json["room"] as! [String: Any]
        let spots = (room["spots"] as! [[String: Double]]).map { $0["x"]! }
        let actions = json["actions"] as! [String: [String: Any]]
        let clips = actions.mapValues { action in
            LoungeStage.Clip(frames: action["frames"] as! Int, cyclic: action["cyclic"] as! Bool,
                             start: (action["start"] as! [Double])[0], end: (action["end"] as! [Double])[0],
                             contacts: action["contacts"] as? [Int] ?? [],
                             ground: action["ground"] as? [[Double]] ?? [])
        }
        return LoungeStage(spots: spots, clips: clips, fps: json["fps"] as! Double,
                           walkSpeed: (json["walk"] as! [String: Double])["speed"]!)
    }()

    func testBoxFrontOnlyCoversTheCatOnTheInsideOfEachJump() throws {
        for side in ["l", "r"] {
            for entering in [true, false] {
                let name = (entering ? "box-enter-from-" : "box-leave-") + side
                let path = try XCTUnwrap(Self.stage.clips[name]?.ground)
                let apex = try XCTUnwrap(path.indices.min { path[$0][1] < path[$1][1] })
                for i in path.indices {
                    let cat = CatFrame(clip: name, frame: i, x: 0.5)
                    XCTAssertEqual(cat.behindBoxFront, entering ? i >= apex : i < apex, "\(name) \(i)")
                    if abs(i - apex) <= 3 {
                        XCTAssertFalse(cat.companion.name.hasPrefix("walk-"), "No steps in midair")
                    }
                }
            }
        }
        XCTAssertTrue(CatFrame(clip: "box-rest", frame: 0, x: 0.5).behindBoxFront)
        XCTAssertFalse(CatFrame(clip: "walk-l", frame: 0, x: 0.5).behindBoxFront)
    }

    func testCushionStepsStayInPhaseWithTheFloorInBothDirections() throws {
        let stage = Self.stage
        for sign in [-1.0, 1.0] {
            let leave = "cushion-leave-" + (sign > 0 ? "r" : "l")
            let settle = "cushion-settle-from-" + (sign > 0 ? "l" : "r")
            let out = try XCTUnwrap(stage.clips[leave]?.ground)
            let back = try XCTUnwrap(stage.clips[settle]?.ground)
            for i in [16, 17] {
                let pose = try XCTUnwrap(CatFrame(clip: leave, frame: i, x: 0.5).drawing(on: out))
                XCTAssertEqual(pose.cel, .walk(0, left: sign < 0))
                XCTAssertEqual(pose.dx, out[17][0], accuracy: 0.00001)
            }
            // A walk ending between two drawings must not reset to a full stride.
            let distance = 90 * CompanionCel.walkWidth / 400
            let end = 0.5 + back[0][0]
            let plan = CatPlan(stage: stage, prefix: [
                .walk(from: end - sign * distance, to: end),
                .clip(settle, x: 0.5, duration: stage.duration(settle), activity: .walking)
            ], loop: [])
            let boundary = distance / stage.walkSpeed
            let last = plan.frames(at: boundary - 0.00001)[0]
            let first = plan.frames(at: boundary + 0.00001)[0]
            let pose = try XCTUnwrap(first.drawing(on: back))
            XCTAssertEqual(last.companion, .walk(11, left: sign < 0))
            XCTAssertEqual(pose.cel, last.companion)
            XCTAssertEqual(first.x + pose.dx, last.x, accuracy: 0.00001)
            XCTAssertEqual(plan.place(at: boundary + 0.00001), .floor(x: first.x + pose.dx, facing: Int(sign)))
        }
    }

    func testPetAndReplanWhileSteppingOffAnAdjacentCushion() throws {
        let stage = Self.stage
        for sign in [-1.0, 1.0] {
            let name = "cushion-leave-" + (sign > 0 ? "r" : "l")
            let path = try XCTUnwrap(stage.clips[name]?.ground)
            for gap in [0.0, -0.053846 * sign] {
                let plan = CatPlan(stage: stage, prefix: [
                    .slide(name, x: 0.5, from: 0, to: gap, activity: .walking)
                ], loop: [])
                var previous = 0.5
                // Sample between poses as well as on each 12 fps drawing.
                for i in 50..<90 {
                    let time = Double(i) / (5 * stage.fps) + 0.00001
                    let frame = plan.frames(at: time)[0]
                    let feet = frame.x + (try XCTUnwrap(frame.drawing(on: path))).dx
                    XCTAssertEqual(plan.place(at: time), .floor(x: feet, facing: Int(sign)))
                    XCTAssertGreaterThanOrEqual(sign * (feet - previous), -0.00001)
                    previous = feet
                    let landing = try XCTUnwrap(stage.landing(from: frame, layout: .standard(), forPetting: true))
                    let final = try XCTUnwrap(landing.frame(at: landing.duration - 0.00001))
                    let held = try XCTUnwrap(final.pettedOnFloor.drawing(on: path))
                    XCTAssertEqual(held.cel.name, "repose-5")
                    XCTAssertEqual(held.cel.mirrored, sign < 0)
                    XCTAssertEqual(landing.place, .floor(x: final.x + held.dx, facing: Int(sign)))
                }
            }
        }
    }

    func testShortCushionRoutesStayPlantedAcrossInterruptions() throws {
        let stage = Self.stage
        let layout = LoungeLayout.standard()
        let seat = stage.x(of: .cushion, in: layout)
        for sign in [-1.0, 1.0] {
            for leaving in [true, false] {
                let name = leaving ? "cushion-leave-" + (sign > 0 ? "r" : "l")
                    : "cushion-settle-from-" + (sign > 0 ? "l" : "r")
                let path = try XCTUnwrap(stage.clips[name]?.ground)
                for gap in [-0.053846, -0.03077, 0, 0.05] {
                    let start = leaving ? 0.0 : -sign * gap
                    let end = leaving ? sign * gap : 0.0
                    let plan = CatPlan(stage: stage, prefix: [
                        .slide(name, x: seat, from: start, to: end, activity: .walking)
                    ], loop: [])
                    let label = "\(name), gap \(gap)"
                    var previous = seat + start + path[0][0]
                    for tick in 0..<(path.count * 5) {
                        let frame = plan.frames(at: Double(tick) / 60 + 0.00001)[0]
                        let feet = frame.x + (try XCTUnwrap(frame.drawing(on: path))).dx
                        XCTAssertGreaterThanOrEqual(sign * (feet - previous), -0.00001, label)
                        previous = feet
                        guard tick % 5 == 0 else { continue }
                        let landing = try XCTUnwrap(stage.landing(from: frame, layout: layout, forPetting: true))
                        var x = feet
                        var pose = ""
                        for sample in 0..<Int(ceil(landing.duration * 60)) {
                            let t = Double(sample) / 60
                            guard let next = landing.frame(at: t) else { continue }
                            let drawing = try XCTUnwrap(next.drawing(on: path))
                            let position = next.x + drawing.dx
                            XCTAssertGreaterThanOrEqual(sign * (position - x), -0.00001, label)
                            if pose.hasPrefix("walk-"), pose == drawing.cel.name {
                                XCTAssertEqual(position, x, accuracy: 0.00001, label)
                            }
                            pose = drawing.cel.name
                            x = position
                        }
                    }
                    XCTAssertEqual(previous, seat + end + path[path.count - 1][0], accuracy: 0.00001)
                }
            }
        }
    }

    func testComingHomeFromAnAdjacentBoxKeepsTheLandingFixed() throws {
        let stage = Self.stage
        var routes = 0
        for layout in Self.layouts {
            let box = stage.x(of: .box, in: layout)
            let seat = stage.x(of: .cushion, in: layout)
            guard abs(seat - box) < 0.4 else { continue }
            let plan = CatPlan.home(stage, layout: layout, from: .box)
            let sign = seat > box ? 1.0 : -1.0
            var landing: Double?
            var previous: Double?
            for tick in 0..<Int(plan.prefixDuration * 60) {
                let frame = plan.frames(at: Double(tick) / 60)[0]
                let leaving = frame.clip.hasPrefix("box-leave-")
                guard (leaving && frame.frame >= 17) || frame.clip.hasPrefix("cushion-settle-") else { continue }
                let path = try XCTUnwrap(stage.clips[frame.clip]?.ground)
                let foot = frame.x + (try XCTUnwrap(frame.drawing(on: path))).dx
                if leaving {
                    if landing == nil { landing = foot }
                    XCTAssertEqual(foot, try XCTUnwrap(landing), accuracy: 0.00001)
                }
                if let previous { XCTAssertGreaterThanOrEqual(sign * (foot - previous), -0.00001) }
                previous = foot
            }
            XCTAssertNotNil(landing)
            XCTAssertEqual(try XCTUnwrap(previous), seat, accuracy: 0.00001)
            routes += 1
        }
        XCTAssertEqual(routes, 4)
    }

    func testBoxTakeoffAndLandingStayOnTheFloorWhilePlanted() throws {
        for side in ["l", "r"] {
            for entering in [true, false] {
                let name = (entering ? "box-enter-from-" : "box-leave-") + side
                let path = try XCTUnwrap(Self.stage.clips[name]?.ground)
                let floor = entering ? path.first![1] : path.last![1]
                for i in (entering ? 0...15 : 17...23) {
                    let pose = try XCTUnwrap(CatFrame(clip: name, frame: i, x: 0.5).drawing(on: path))
                    XCTAssertFalse(pose.cel.name.hasPrefix("walk-"))
                    XCTAssertEqual(pose.dy, floor, accuracy: 0.00001)
                }
                let apex = entering ? 22 : 13
                let leap = try XCTUnwrap(CatFrame(clip: name, frame: apex, x: 0.5).drawing(on: path))
                XCTAssertEqual(leap.dy, path[apex][1], accuracy: 0.00001)
            }
        }
    }

    func testBoxEntryPlantsThePawsBeforeTheJump() {
        for side in ["l", "r"] {
            let clip = "box-enter-from-" + side
            let poses = (0...26).map { CatFrame(clip: clip, frame: $0, x: 0.5).companion }
            XCTAssertTrue(poses[5...26].allSatisfy { !$0.name.hasPrefix("walk-") })
            XCTAssertTrue(poses[5...26].allSatisfy { $0.mirrored == (side == "r") })
            XCTAssertNotEqual(poses[18], poses[22], "Push off from a crouch before landing.")
        }
    }

    func testInterruptedEntranceKeepsTheDrawnPositionAndDirection() {
        let stage = Self.stage
        for side in ["l", "r"] {
            let name = "box-enter-from-" + side
            let plan = CatPlan(stage: stage, prefix: [.slide(name, x: 0.5, from: 0, to: 0, activity: .walking)], loop: [])
            let time = 14.1 / stage.fps
            let frame = plan.frames(at: time)[0]
            XCTAssertEqual(frame.frame, 14)
            guard case let .floor(x, facing) = plan.place(at: time) else { return XCTFail() }
            XCTAssertEqual(x, frame.x + (side == "l" ? -0.21538 : 0.21538), accuracy: 0.00001)
            XCTAssertEqual(facing, frame.companion.mirrored ? -1 : 1)
        }
    }

    func testTurnKeepsOneFullWidthPoseAtTheSameSpot() {
        for direction in [-1, 1] {
            let plan = CatPlan(stage: Self.stage, prefix: [.turn(x: 0.6, to: direction)], loop: [])
            for sample in 0..<12 {
                let poses = plan.frames(at: CatPlan.turnTime * Double(sample) / 12)
                XCTAssertEqual(poses.count, 1)
                XCTAssertEqual(poses.first?.x, 0.6)
                let facing = sample < 6 ? -direction : direction
                let pose = poses[0].companion
                XCTAssertEqual(pose.mirrored, facing < 0)
                XCTAssertEqual(pose.width, CompanionCel.walkWidth)
                XCTAssertEqual(pose.baseline, CompanionCel.walk(0, left: false).baseline)
                if sample == 0 { XCTAssertEqual(pose.name, "cat-stand@5") }
                if sample == 6 { XCTAssertEqual(pose.name, "cat-stand@0") }
            }
        }
    }

    func testDesktopWalkPivotAndTouchdownTiming() throws {
        XCTAssertEqual(16 * CatMotion.walkStep, 0.88, accuracy: 1e-8)
        for available in 0...96 {
            let steps = CatMotion.walkSteps(cycles: 4, available: available)
            XCTAssertLessThanOrEqual(steps, min(64, available))
            XCTAssertEqual(steps % 16, 0)
            XCTAssertLessThan(min(64, available) - steps, 16)
        }
        for (name, count) in [("pivot", 17), ("spring", 8), ("leap", 9), ("land", 8)] {
            let clip = try XCTUnwrap(CatMotion(rawValue: name))
            XCTAssertEqual(clip.count, count)
            for index in 0..<count {
                let t = (Double(index) + 0.5) / Double(count)
                XCTAssertEqual(clip.index(at: t, reverse: false), index)
                XCTAssertEqual(clip.index(at: t, reverse: true), count - index - 1)
            }
        }
        for i in 0...16 {
            let t = Double(i) / 16
            XCTAssertEqual(CatMotion.elevation(at: t), CatMotion.elevation(at: 1 - t))
        }
        XCTAssertEqual(CatMotion.elevation(at: 0), 0)
        XCTAssertEqual(CatMotion.elevation(at: 0.5), 1)
        XCTAssertEqual(CatMotion.elevation(at: 1), 0)
    }

    func testDesktopActionsMeetInTheirContactPoses() throws {
        let art = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Apps/Shared/LoungeArt")
        func silhouette(_ name: String, _ index: Int) throws -> [UInt8] {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(art.appendingPathComponent("cat-\(name).webp") as CFURL, nil))
            let strip = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let tile = try XCTUnwrap(strip.cropping(to: CGRect(x: 400 * index, y: 0, width: 400, height: 320)))
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 400, height: 320, bitsPerComponent: 8,
                                             bytesPerRow: 1600, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(tile, in: CGRect(x: 0, y: 0, width: 400, height: 320))
            let data = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
            return (0..<(400 * 320)).map { data[4 * $0 + 3] }
        }
        // A whisker alone can reach the floor while the sleeping body floats.
        for action in [CatMotion.tuck, .sleep, .roll] {
            let row = action == .roll ? 298 : 300
            for index in 0..<action.count {
                let frame = try silhouette(action.rawValue, index)
                let contact = frame[(row * 400)..<((row + 1) * 400)].filter { $0 >= 128 }
                XCTAssertGreaterThan(contact.count, 12, "\(action)-\(index)")
            }
        }
        let seated = try silhouette("stand", 0)
        for (name, indices) in [("groom", [0]), ("wash", [7]), ("happy", [0]), ("bow", [0]),
                                ("type", [0, 7]), ("knead", [0, 7]), ("wave", [0, 7]), ("tail", [0, 7]),
                                ("think", [0, 7]), ("purr", [0, 7]), ("scratch", [0, 7])] {
            for index in indices {
                let frame = try silhouette(name, index)
                let changed = zip(seated, frame).filter { ($0 > 127) != ($1 > 127) }.count
                XCTAssertLessThan(changed, 100, "\(name)-\(index)")
            }
        }
        // Compare the front footprints at the shared floor, excluding the hind paws.
        func footprint(_ frame: [UInt8], _ columns: Range<Int>) -> [Int] {
            columns.filter { frame[301 * 400 + $0] >= 128 }
        }
        for columns in [170..<194, 206..<230] {
            let planted = footprint(seated, columns)
            XCTAssertGreaterThan(planted.count, 5)
            for index in 0..<CatMotion.bow.count {
                let actual = footprint(try silhouette("bow", index), columns)
                XCTAssertEqual(actual, planted, "bow-\(index)")
            }
            for action in [CatMotion.knead, .type] {
                for index in 0..<action.count {
                    let lifted = columns.lowerBound < 200 ? (5...6).contains(index) : (1...3).contains(index)
                    let actual = footprint(try silhouette(action.rawValue, index), columns)
                    XCTAssertEqual(actual, lifted ? [] : planted, "\(action)-\(index)")
                }
            }
        }
        let lick = try silhouette("groom", 7)
        let wipe = try silhouette("wash", 0)
        XCTAssertLessThan(zip(lick, wipe).filter { ($0 > 127) != ($1 > 127) }.count, 100)
        XCTAssertGreaterThan(zip(lick, seated).filter { ($0 > 127) != ($1 > 127) }.count, 1000)
        let standing = try silhouette("stand", 5)
        XCTAssertGreaterThan(standing.filter { $0 > 127 }.count, 10000)
        for (name, index) in [("watch", 0), ("watch", 7), ("spring", 0), ("land", 7),
                              ("sniff", 0), ("sniff", 7), ("swat", 0), ("stretch", 0), ("stretch", 7),
                              ("stride", 0), ("lower", 0)] {
            let frame = try silhouette(name, index)
            let changed = zip(standing, frame).filter { ($0 > 127) != ($1 > 127) }.count
            XCTAssertLessThan(changed, 100, "\(name)-\(index)")
        }
        let lowered = try silhouette("lower", 7)
        for index in [0, 7] {
            let bite = try silhouette("eat", index)
            XCTAssertLessThan(zip(lowered, bite).filter { ($0 > 127) != ($1 > 127) }.count, 100)
        }
    }

    func testMotionStripsFitTheirClips() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Apps/Shared/LoungeArt")
        for clip in CatMotion.allCases {
            let url = root.appendingPathComponent("cat-\(clip.rawValue).webp")
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), clip.rawValue)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(image.width, 400 * clip.count, clip.rawValue)
            XCTAssertEqual(image.height, 320)
        }
    }

    func testCurlHoldsTheSleepingPoseAndReversesOnWake() {
        XCTAssertEqual(CatMotion.tuck.index(at: 0, reverse: false), 0)
        XCTAssertEqual(CatMotion.tuck.index(at: 1, reverse: false), 4)
        XCTAssertEqual(CatMotion.tuck.index(at: 0, reverse: true), 4)
        XCTAssertEqual(CatMotion.tuck.index(at: 1, reverse: true), 0)
    }

    func testEveryRemainingPawContactIsVisibleAtTheSceneFrameRate() throws {
        let stage = Self.stage
        for name in ["play-r", "play-l", "tap-r", "tap-l"] {
            let clip = try XCTUnwrap(stage.clips[name])
            for first in 0..<clip.frames {
                let start = CatFrame(clip: name, frame: first, x: 0.5)
                let landing = try XCTUnwrap(stage.landing(from: start, layout: .standard()))
                let drawn = (0..<clip.frames).compactMap { landing.frame(at: Double($0) / stage.fps)?.frame }
                XCTAssertEqual(drawn.first, first)
                XCTAssertEqual(drawn, drawn.sorted())
                for contact in clip.contacts where contact >= first {
                    XCTAssertTrue(drawn.contains(contact), "\(name) from \(first) missed \(contact) in \(drawn)")
                }
            }
        }
    }

    func testMovingTheSupportReplansAChaseFromTheVisibleFeet() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            for place in [CatPlan.Place.cushion, .box] {
                let plan = CatPlan.home(stage, layout: layout, from: place, toyFirst: true)
                let first = try XCTUnwrap(plan.frames(at: 0.1).last)
                let landing = try XCTUnwrap(stage.landing(from: first, layout: layout))
                for time in [-landing.duration / 2, 0.1] {
                    let revised = try XCTUnwrap(plan.continuingApproach(at: time, from: layout.items, to: swapped,
                                                                        seed: 2, landing: landing))
                    XCTAssertTrue(revised.restart)
                    let seen = plan.seenPlace(at: time, petted: nil, reduceMotion: false, landing: landing)
                    let expected = CatPlan.home(stage, layout: swapped, from: seen, toyFirst: true, seed: 2)
                    XCTAssertEqual(revised.plan.frames(at: 0), expected.frames(at: 0))
                    XCTAssertNotEqual(revised.plan.frames(at: 0).first?.clip, first.clip)
                    XCTAssertEqual(revised.plan.contactTimes.filter { $0.time < revised.plan.prefixDuration }.count, 2)
                }
            }
        }
    }

    func testEditingOtherPropsKeepsOnlyTheRemainingStillPlay() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            var moved = layout
            moved.move(.toy, to: layout.spot(of: .box))
            let toy = stage.x(of: .toy, in: layout)
            let side = toy > 0.5 ? 1 : -1
            let stand = toy + stage.clips[side > 0 ? "tap-r" : "tap-l"]!.start
            let tap = CatPlan.toyTapped(stage, layout: layout, from: .floor(x: stand, facing: side))
            let chase = CatPlan.home(stage, layout: layout, toyFirst: true)
            for original in [tap, chase] {
                for edit in [0, original.contactTimes[0].time] {
                    let pose = try XCTUnwrap(original.still(at: edit))
                    XCTAssertTrue(CatPlan.touchesToy(pose.frame.clip))
                    let result = try XCTUnwrap(original.continuingStillPlay(at: edit, from: layout.items, to: swapped, seed: 7))
                    let again = try XCTUnwrap(result.continuingStillPlay(at: 0.01, from: swapped.items, to: layout, seed: 8))
                    var elapsed = 0.02
                    while edit + elapsed < original.prefixDuration, original.still(at: edit + elapsed)?.frame == pose.frame {
                        XCTAssertEqual(result.still(at: elapsed)?.frame, pose.frame)
                        XCTAssertEqual(again.still(at: elapsed - 0.01)?.place, pose.place)
                        elapsed += 0.05
                    }
                    XCTAssertEqual(result.still(at: elapsed)?.frame.x, stage.x(of: .cushion, in: swapped))
                    XCTAssertEqual(again.still(at: elapsed - 0.01)?.frame.x, stage.x(of: .cushion, in: layout))
                    XCTAssertNil(result.continuingStillPlay(at: elapsed, from: swapped.items, to: layout, seed: 0))
                    XCTAssertNil(original.continuingStillPlay(at: edit, from: layout.items, to: moved, seed: 0))
                }
            }
        }
    }

    func testPettingAndItsAnnouncementWaitForTouchdownUnlessMotionIsReduced() {
        let pet = CatPetting(at: 4, place: .box, held: [CatFrame(clip: "box-rest", frame: 0, x: 0.5)])
        XCTAssertFalse(pet.isVisible(at: 3.99, reduceMotion: false))
        XCTAssertTrue(pet.isVisible(at: 4, reduceMotion: false))
        XCTAssertTrue(pet.isVisible(at: 3.99, reduceMotion: true))
    }

    func testPettingStaysOnUnmovedFurnitureOnly() {
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .toy))
            XCTAssertTrue(CatPlan.Place.cushion.keepsSeat(from: layout.items, to: swapped))
            XCTAssertFalse(CatPlan.Place.box.keepsSeat(from: layout.items, to: swapped))
            XCTAssertFalse(CatPlan.Place.floor(x: 0.5, facing: 1).keepsSeat(from: layout.items, to: swapped))
            swapped = layout
            swapped.move(.toy, to: layout.spot(of: .cushion))
            XCTAssertTrue(CatPlan.Place.box.keepsSeat(from: layout.items, to: swapped))
            XCTAssertFalse(CatPlan.Place.cushion.keepsSeat(from: layout.items, to: swapped))
        }
    }

    func testPettingBeforeArrivalKeepsTheChaseQueuedOnEitherSeat() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            for (item, clip) in [(LoungeItem.cushion, "cushion-settle-from-"), (.box, "box-enter-from-")] {
                for side in ["l", "r"] {
                    let frame = CatFrame(clip: clip + side, frame: 1, x: stage.x(of: item, in: layout))
                    let arrival = try XCTUnwrap(stage.landing(from: frame, layout: layout))
                    let queued = CatPlan.home(stage, layout: layout, from: arrival.place, toyFirst: true)
                    let held = try XCTUnwrap(arrival.frame(at: arrival.duration / 2))
                    let jump = try XCTUnwrap(stage.landing(from: held, layout: layout, forPetting: true))
                    let look = CatPlan.toyTapped(stage, layout: layout, from: arrival.place)
                    let watched = try XCTUnwrap(look.afterPettingJump(at: -arrival.duration / 2, landing: jump,
                                                                      layout: layout))
                    XCTAssertEqual(watched.frames(at: 0), look.frames(at: 0))
                    XCTAssertTrue(watched.frames(at: 0).last?.clip.contains("-look-") == true)
                    XCTAssertNil(look.afterPettingJump(at: 0, landing: jump, layout: layout))
                    let resumed = try XCTUnwrap(queued.afterPettingJump(at: -arrival.duration / 2, landing: jump,
                                                                        layout: layout))
                    XCTAssertEqual(resumed.frames(at: 0), queued.frames(at: 0))
                    XCTAssertEqual(resumed.contactTimes.filter { $0.time < resumed.prefixDuration }.count, 2)
                    XCTAssertEqual(resumed.frames(at: resumed.prefixDuration + 0.1).last?.x, stage.x(of: .cushion, in: layout))
                }
            }
        }
    }

    func testEditingBeforeTouchdownKeepsTheQueuedPurrAndDoesNotSkipToTheBall() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            for (item, clip) in [(LoungeItem.cushion, "cushion-settle-from-"), (.box, "box-enter-from-")] {
                let x = stage.x(of: item, in: layout)
                let frame = CatFrame(clip: clip + (x > 0.5 ? "l" : "r"), frame: 1, x: x)
                let jump = try XCTUnwrap(stage.landing(from: frame, layout: layout, forPetting: true))
                let queued = CatPlan.home(stage, layout: layout, from: jump.place, toyFirst: true)
                let landed = try XCTUnwrap(jump.frame(at: jump.duration - 0.0001))
                let pet = CatPetting(at: 3, place: jump.place, held: [landed])
                let time = -jump.duration / 2
                let edit = try XCTUnwrap(queued.continuingApproach(at: time, from: layout.items, to: swapped,
                                                                   seed: 1, landing: jump))
                XCTAssertTrue(edit.restart)
                let held = pet.followingEdit(in: edit.plan, at: 3 + time, reduceMotion: false)
                XCTAssertEqual(held.at, 3 + time)
                XCTAssertEqual(held.place, edit.plan.place(at: 0))
                XCTAssertEqual(held.held, edit.plan.frames(at: 0))
                XCTAssertEqual(edit.plan.contactTimes.filter { $0.time < edit.plan.prefixDuration }.count, 2)
                let still = try XCTUnwrap(queued.continuingStillPlay(at: time, from: layout.items, to: swapped,
                                                                    seed: 1, landing: jump))
                let reduced = pet.followingEdit(in: still, at: 3 + time, reduceMotion: true)
                XCTAssertEqual(reduced.at, 3 + time)
                XCTAssertEqual(reduced.held.last?.x, landed.x)
                guard case let .floor(at, _) = reduced.place else { return XCTFail("Seat moved") }
                XCTAssertEqual(at, landed.x)
                XCTAssertEqual(still.activity(at: 0), .playing)
            }
        }
    }

    func testInvitingWhilePettingAfterASeatSwapStartsWhereTheQueuedChaseWouldBegin() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            for (item, clip) in [(LoungeItem.cushion, "cushion-settle-from-"), (.box, "box-enter-from-")] {
                let x = stage.x(of: item, in: layout)
                let frame = CatFrame(clip: clip + (x > 0.5 ? "l" : "r"), frame: 1, x: x)
                let jump = try XCTUnwrap(stage.landing(from: frame, layout: layout, forPetting: true))
                let plan = CatPlan.home(stage, layout: layout, from: jump.place, toyFirst: true)
                let queued = try XCTUnwrap(plan.afterPettingJump(at: -0.1, landing: jump, layout: layout))
                let start = try XCTUnwrap(jump.frame(at: jump.duration - 0.0001))
                let pet = CatPetting(at: 3, place: jump.place, held: [start])
                let edit = try XCTUnwrap(queued.continuingApproach(at: 0, from: layout.items, to: swapped, seed: 1))
                XCTAssertTrue(edit.restart)
                let paused = pet.followingEdit(in: edit.plan, at: 3.1, reduceMotion: false)
                XCTAssertEqual(paused.at, pet.at)
                let visit = CatPlan.leaving(stage, layout: swapped, from: paused.place, duration: 3)
                let held = try XCTUnwrap(paused.held.last)
                XCTAssertEqual(try XCTUnwrap(visit.frames(at: 0).first).x, held.x, accuracy: 0.0001)
                XCTAssertEqual(held.x, x, accuracy: 0.0001)
                XCTAssertEqual(held.x, try XCTUnwrap(edit.plan.frames(at: 0).first).x, accuracy: 0.0001)
            }
        }
    }

    func testPettingDuringDepartureResumesOnlyThePendingPlayAfterLanding() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            for seat in [CatPlan.Place.cushion, .box] {
                let chase = CatPlan.home(stage, layout: layout, from: seat, toyFirst: true)
                let frame = try XCTUnwrap(chase.frames(at: 0.25).last)
                let jump = try XCTUnwrap(stage.landing(from: frame, layout: layout, forPetting: true))
                guard case let .floor(x, facing) = jump.place else { return XCTFail("Expected a departure") }
                let resumed = try XCTUnwrap(chase.afterPettingJump(at: 0.25, landing: jump, layout: layout))
                checkContinuity(resumed.prefix, from: (x, facing), frame.clip)
                XCTAssertEqual(resumed.contactTimes.filter { $0.time < resumed.prefixDuration }.count, 2)
                let contact = try XCTUnwrap(chase.contactTimes.first)
                XCTAssertNil(chase.afterPettingJump(at: contact.time, landing: jump, layout: layout))
                XCTAssertNil(CatPlan.home(stage, layout: layout).afterPettingJump(at: 0, landing: jump, layout: layout))
            }
        }
    }

    func testEditingTheSupportDuringLandingKeepsOneQueuedTouch() throws {
        let stage = Self.stage
        for layout in Self.layouts where layout.items[1] == .toy {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            for (item, name) in [(LoungeItem.cushion, "cushion"), (.box, "box")] {
                let side = layout.items.first == item ? "r" : "l"
                let frame = CatFrame(clip: "\(name)-leave-\(side)", frame: 0, x: stage.x(of: item, in: layout))
                let landing = try XCTUnwrap(stage.landing(from: frame, layout: layout))
                let plan = CatPlan.toyTapped(stage, layout: layout, from: landing.place)
                XCTAssertEqual(plan.contactTimes.filter { $0.time < plan.prefixDuration }.count, 1)
                for time in [-landing.duration, -landing.duration / 2, -0.01] {
                    let petted = try XCTUnwrap(plan.afterPettingJump(at: time, landing: landing, layout: layout))
                    XCTAssertEqual(petted.contactTimes.filter { $0.time < petted.prefixDuration }.count, 1)
                    let result = try XCTUnwrap(plan.continuingApproach(at: time, from: layout.items, to: swapped,
                                                                       seed: 8, landing: landing))
                    XCTAssertTrue(result.restart)
                    let updated = result.plan
                    let seen = plan.seenPlace(at: time, petted: nil, reduceMotion: false, landing: landing)
                    guard case let .floor(x, facing) = seen else { return XCTFail("Expected visible feet") }
                    checkContinuity(updated.prefix, from: (x, facing), frame.clip)
                    XCTAssertEqual(updated.contactTimes.filter { $0.time < updated.prefixDuration }.count, 1)
                    XCTAssertEqual(updated.frames(at: updated.prefixDuration + 0.1).last?.x, stage.x(of: .cushion, in: swapped))
                }
            }
        }
    }

    func testMovingTheSeatDuringArrivalKeepsTheLookFromVisibleFeet() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            var moved = layout
            moved.move(.toy, to: layout.spot(of: .box))
            for (item, clip) in [(LoungeItem.cushion, "cushion-settle-from-"), (.box, "box-enter-from-")] {
                // Approach an edge seat from inside the room.
                let sides = [["r"], ["l", "r"], ["l"]][layout.spot(of: item).rawValue]
                for side in sides {
                    let frame = CatFrame(clip: clip + side, frame: 1, x: stage.x(of: item, in: layout))
                    let landing = try XCTUnwrap(stage.landing(from: frame, layout: layout))
                    let plan = CatPlan.toyTapped(stage, layout: layout, from: landing.place)
                    let time = -landing.duration / 2
                    let feet = plan.seenPlace(at: time, petted: nil, reduceMotion: false, landing: landing)
                    guard case let .floor(x, facing) = feet else { return XCTFail("Expected visible feet") }
                    XCTAssertNil(plan.continuingApproach(at: time, from: layout.items, to: moved, seed: 1, landing: landing))
                    let result = try XCTUnwrap(plan.continuingApproach(at: time, from: layout.items, to: swapped,
                                                                       seed: 1, landing: landing))
                    XCTAssertTrue(result.restart)
                    checkContinuity(result.plan.prefix, from: (x, facing), frame.clip)
                    let look = try XCTUnwrap(result.plan.frames(at: CatPlan.turnTime + 0.01).last)
                    XCTAssertEqual(result.plan.activity(at: CatPlan.turnTime + 0.01), .watching)
                    XCTAssertEqual(look.x, x, accuracy: 0.0001)
                    XCTAssertEqual(look.companion.mirrored, stage.x(of: .toy, in: swapped) < x)
                    XCTAssertEqual(result.plan.frames(at: result.plan.prefixDuration + 0.1).last?.x,
                                   stage.x(of: .cushion, in: swapped))
                }
            }
        }
    }

    func testReducingMotionDuringLandingKeepsOnlyTheRemainingLookAcrossEdits() throws {
        let stage = Self.stage
        for layout in Self.layouts where layout.items[1] != .toy {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            let right = layout.items.last == .toy
            let seat = right ? layout.items.first! : layout.items.last!
            let clip = (seat == .box ? "box" : "cushion") + (right ? "-leave-r" : "-leave-l")
            let frame = CatFrame(clip: clip, frame: 0, x: stage.x(of: seat, in: layout))
            let landing = try XCTUnwrap(stage.landing(from: frame, layout: layout))
            let plan = CatPlan.toyTapped(stage, layout: layout, from: landing.place)
            let time = -landing.duration / 2
            let visible = try XCTUnwrap(plan.still(at: time))
            XCTAssertEqual(visible.activity, .watching)
            XCTAssertNil(plan.continuingStillPlay(at: time, from: layout.items, to: swapped, seed: 1))
            let result = try XCTUnwrap(plan.continuingStillPlay(at: time, from: layout.items, to: swapped,
                                                                seed: 1, landing: landing))
            let again = try XCTUnwrap(result.continuingStillPlay(at: 0.05, from: swapped.items, to: layout, seed: 2))
            let remaining = CatPlan.watchTime - time - 0.05
            XCTAssertEqual(again.still(at: remaining - 0.01)?.frame, visible.frame)
            XCTAssertEqual(again.still(at: remaining + 0.01)?.frame.x, stage.x(of: .cushion, in: layout))
        }
    }

    func testMovingTheSeatDuringLandingKeepsAQueuedDistantLook() throws {
        let stage = Self.stage
        for layout in Self.layouts where layout.items[1] != .toy {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            var moved = layout
            moved.move(.toy, to: layout.spot(of: .box))
            let right = layout.items.last == .toy
            let seat = right ? layout.items.first! : layout.items.last!
            let clip = (seat == .box ? "box" : "cushion") + (right ? "-leave-r" : "-leave-l")
            let frame = CatFrame(clip: clip, frame: 0, x: stage.x(of: seat, in: layout))
            let landing = try XCTUnwrap(stage.landing(from: frame, layout: layout))
            let plan = CatPlan.toyTapped(stage, layout: layout, from: landing.place)
            XCTAssertEqual(plan.activity(at: 0.5), .watching)
            for time in [-landing.duration, -landing.duration / 2, -0.01] {
                let visible = plan.seenPlace(at: time, petted: nil, reduceMotion: false, landing: landing)
                guard case let .floor(x, facing) = visible else { return XCTFail("Expected visible feet") }
                XCTAssertNil(plan.continuingApproach(at: time, from: layout.items, to: moved, seed: 4, landing: landing))
                let result = try XCTUnwrap(plan.continuingApproach(at: time, from: layout.items, to: swapped,
                                                                   seed: 4, landing: landing))
                XCTAssertTrue(result.restart)
                checkContinuity(result.plan.prefix, from: (x, facing), clip)
                let start = facing == (right ? 1 : -1) ? 0 : CatPlan.turnTime
                for elapsed in [0.01, CatPlan.watchTime - 0.01] {
                    XCTAssertEqual(result.plan.activity(at: start + elapsed), .watching)
                    let look = try XCTUnwrap(result.plan.frames(at: start + elapsed).last)
                    XCTAssertEqual(look.x, x, accuracy: 0.0001)
                    XCTAssertEqual(look.companion.mirrored, !right)
                }
                XCTAssertNotEqual(result.plan.activity(at: start + CatPlan.watchTime + 0.01), .watching)
                XCTAssertFalse(result.plan.contactTimes.contains { $0.time < result.plan.prefixDuration })
                XCTAssertEqual(result.plan.frames(at: result.plan.prefixDuration + 0.1).last?.x,
                               stage.x(of: .cushion, in: swapped))
            }
        }
    }

    func testEditingDuringADistantLookKeepsTheTurnAndOnlyTheRemainingWatch() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            var moved = layout
            moved.move(.toy, to: layout.spot(of: .box))
            let x = stage.x(of: .toy, in: layout) > 0.5 ? 0.4 : 0.9
            let toward = x < stage.x(of: .toy, in: layout) ? 1 : -1
            for facing in [toward, -toward] {
                let plan = CatPlan.toyTapped(stage, layout: layout, from: .floor(x: x, facing: facing))
                let end = CatPlan.watchTime + (facing == toward ? 0 : CatPlan.turnTime)
                for time in [0.1, end - 0.25] {
                    let result = try XCTUnwrap(plan.continuingApproach(at: time, from: layout.items, to: swapped, seed: 1))
                    XCTAssertFalse(result.restart)
                    XCTAssertEqual(result.plan.frames(at: time), plan.frames(at: time))
                    XCTAssertEqual(result.plan.activity(at: end - 0.01), .watching)
                    XCTAssertNotEqual(result.plan.activity(at: end + 0.01), .watching)
                    XCTAssertEqual(result.plan.frames(at: result.plan.prefixDuration + 0.1).last?.x,
                                   stage.x(of: .cushion, in: swapped))
                    let still = try XCTUnwrap(plan.continuingStillPlay(at: time, from: layout.items, to: swapped, seed: 1))
                    XCTAssertEqual(still.still(at: 0)?.frame, plan.still(at: time)?.frame)
                    XCTAssertEqual(still.still(at: end - time - 0.01)?.activity, .watching)
                    XCTAssertEqual(still.still(at: end - time + 0.01)?.frame.x, stage.x(of: .cushion, in: swapped))
                    XCTAssertNil(plan.continuingApproach(at: time, from: layout.items, to: moved, seed: 1))
                    XCTAssertNil(plan.continuingStillPlay(at: time, from: layout.items, to: moved, seed: 1))
                }
                XCTAssertNil(plan.continuingApproach(at: end + 0.01, from: layout.items, to: swapped, seed: 1))
            }
        }
    }

    func testEditingOtherPropsKeepsASingleTouchQueuedOrApproaching() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            let toy = stage.x(of: .toy, in: layout)
            for side in [1, -1] {
                let stand = toy + stage.clips[side > 0 ? "tap-r" : "tap-l"]!.start
                guard stand > 0.08, stand < 0.92 else { continue }
                let near = stand - Double(side) * 0.08
                let plan = CatPlan.toyTapped(stage, layout: layout, from: .floor(x: near, facing: side))
                let contact = try XCTUnwrap(plan.contactTimes.first)
                for edit in [-0.3, 0, 0.01] {
                    let result = try XCTUnwrap(plan.continuingApproach(at: edit, from: layout.items, to: swapped, seed: 8))
                    XCTAssertFalse(result.restart)
                    let updated = result.plan
                    XCTAssertEqual(updated.contactTimes.filter { $0.time < updated.prefixDuration }.map(\.time), [contact.time])
                    checkContinuity(updated.prefix, from: (near, side), "edited single tap")
                    XCTAssertEqual(updated.frames(at: updated.prefixDuration + 0.1).last?.x, stage.x(of: .cushion, in: swapped))
                }
            }
        }
    }

    func testEditingDuringAutonomousStillPlayKeepsTheRemainingPoseInEachLoop() throws {
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            let plan = CatPlan.home(Self.stage, layout: layout)
            let contact = try XCTUnwrap(plan.contactTimes.first)
            for edit in [contact.time, contact.time + 2 * plan.loopDuration] {
                let pose = try XCTUnwrap(plan.still(at: edit))
                let updated = try XCTUnwrap(plan.continuingStillPlay(at: edit, from: layout.items, to: swapped, seed: 7))
                XCTAssertEqual(updated.still(at: 0)?.frame, pose.frame)
                var elapsed = 0.05
                while elapsed < plan.loopDuration, plan.still(at: edit + elapsed)?.frame == pose.frame {
                    XCTAssertEqual(updated.still(at: elapsed)?.frame, pose.frame)
                    elapsed += 0.05
                }
                XCTAssertEqual(updated.still(at: elapsed)?.frame.x, Self.stage.x(of: .cushion, in: swapped))
            }
        }
    }

    func testEditingOtherPropsKeepsTheRequestedChaseExactlyOnce() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            var moved = layout
            moved.move(.toy, to: layout.spot(of: .box))
            let original = CatPlan.home(stage, layout: layout, toyFirst: true)
            let first = original.contactTimes[0].time
            let second = original.contactTimes[1].time
            let contactFrame = try XCTUnwrap(original.frames(at: first + 0.01).last)
            let start = first - Double(contactFrame.frame) / stage.fps
            for edit in [-0.35, 0, start * 0.5, start - 0.01] {
                let result = try XCTUnwrap(original.continuingApproach(at: edit, from: layout.items, to: swapped, seed: 7))
                let updated = result.plan
                if result.restart {
                    XCTAssertEqual(updated.contactTimes.filter { $0.time < updated.prefixDuration }.count, 2)
                    continue
                }
                XCTAssertEqual(updated.contactTimes.filter { $0.time < updated.prefixDuration }.map(\.time),
                               [first, second])
                for t in [max(edit, 0), first + 0.075, second + 0.075] {
                    XCTAssertEqual(updated.frames(at: t), original.frames(at: t))
                    XCTAssertEqual(updated.toyNudge(at: t), original.toyNudge(at: t))
                }
                XCTAssertEqual(updated.frames(at: updated.prefixDuration + 0.1).last?.x, stage.x(of: .cushion, in: swapped))
                XCTAssertNil(updated.continuingApproach(at: second + 0.1, from: swapped.items, to: layout, seed: 8))
                XCTAssertNil(original.continuingApproach(at: edit, from: layout.items, to: moved, seed: 7))
            }
            let idle = CatPlan.home(stage, layout: layout)
            XCTAssertNil(idle.continuingApproach(at: 0, from: layout.items, to: swapped, seed: 7))
        }
    }

    func testChangingOtherPropsKeepsAPettedReachThroughTheSecondContact() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            let original = CatPlan.home(stage, layout: layout, toyFirst: true)
            let first = try XCTUnwrap(original.contactTimes.first).time
            let second = original.contactTimes[1].time
            let held = first + 0.1
            let resumed = try XCTUnwrap(original.continuingReach(at: held, from: layout.items, to: swapped, seed: 42))
            for delta in [0.0, second - held + 0.01, second - held + 0.1] {
                XCTAssertEqual(resumed.plan.frames(at: resumed.elapsed + delta), original.frames(at: held + delta))
                XCTAssertEqual(resumed.plan.toyNudge(at: resumed.elapsed + delta),
                               original.toyNudge(at: held + delta), accuracy: 1e-8)
            }
            let rest = try XCTUnwrap(resumed.plan.frames(at: resumed.plan.prefixDuration + 0.1).last)
            XCTAssertEqual(rest.x, stage.x(of: .cushion, in: swapped))
            var moved = layout
            moved.move(.toy, to: layout.spot(of: .box))
            XCTAssertNil(original.continuingReach(at: held, from: layout.items, to: moved, seed: 42))
            XCTAssertNil(original.continuingReach(at: 0, from: layout.items, to: swapped, seed: 42))
        }
    }

    func testPawAndYarnPauseTogetherEvenDuringAnInterruptedReach() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            let plan = CatPlan.home(stage, layout: layout, toyFirst: true)
            let pause = try XCTUnwrap(plan.contactTimes.first).time + 0.1
            let offset = plan.toyNudge(at: pause)
            XCTAssertNotEqual(offset, 0)
            for elapsed in [0.0, 0.3, 2.6] {
                XCTAssertEqual(plan.toyNudge(at: pause + elapsed, landing: nil, pausedAt: pause), offset)
            }
            for name in ["play-l", "play-r", "tap-l", "tap-r"] {
                let contact = try XCTUnwrap(stage.clips[name]?.contacts.first)
                let start = CatFrame(clip: name, frame: contact, x: 0.5)
                let landing = try XCTUnwrap(stage.landing(from: start, layout: layout))
                let stopped = 0.08 - landing.duration
                let held = landing.toyNudge(at: 0.08)
                XCTAssertNotEqual(held, 0)
                for elapsed in [0.0, 0.3, 2.6] {
                    XCTAssertEqual(LoungeStage.Landing.motionTime(stopped + elapsed, pausedAt: stopped), stopped)
                    XCTAssertEqual(LoungeStage.Landing.motionTime(elapsed, pausedAt: nil), elapsed)
                    XCTAssertEqual(plan.toyNudge(at: stopped + elapsed, landing: landing, pausedAt: stopped),
                                   held, accuracy: 1e-8)
                }
                XCTAssertEqual(plan.toyNudge(at: stopped, landing: landing, pausedAt: nil), held, accuracy: 1e-8)
            }
        }
    }

    func testInterruptedPlayKeepsTheBallMovingOnEachRemainingContact() throws {
        let stage = Self.stage
        for name in ["play-r", "play-l", "tap-r", "tap-l"] {
            let clip = try XCTUnwrap(stage.clips[name])
            for contact in clip.contacts {
                let start = CatFrame(clip: name, frame: contact - 1, x: 0.5)
                let landing = try XCTUnwrap(stage.landing(from: start, layout: .standard()))
                let dt = landing.duration / Double(clip.frames - start.frame)
                XCTAssertEqual(landing.frame(at: dt * 1.5)?.frame, contact)
                let displacement = landing.toyNudge(at: dt * 1.5)
                XCTAssertGreaterThan(name.hasSuffix("-r") ? displacement : -displacement, 0)
                XCTAssertEqual(landing.toyNudge(at: landing.duration), 0)
            }
        }
    }

    func testLeavingDuringYarnContactFinishesTheReachOnTheWalkLine() throws {
        let stage = Self.stage
        for name in ["play-r", "play-l", "tap-r", "tap-l"] {
            let clip = try XCTUnwrap(stage.clips[name])
            let start = CatFrame(clip: name, frame: 10, x: 0.5)
            let landing = try XCTUnwrap(stage.landing(from: start, layout: .standard()), name)
            XCTAssertEqual(landing.frame(at: 0), start)
            let end = try XCTUnwrap(landing.frame(at: landing.duration - 0.0001))
            let departure = CatPlan.leaving(stage, layout: .standard(), from: landing.place, duration: 2.833)
            let first = try XCTUnwrap(departure.frames(at: 0).first)
            let ground = try XCTUnwrap(stage.clips[first.clip]?.ground.first)
            XCTAssertEqual(end.x + clip.ground[end.frame][0], first.x + ground[0], accuracy: 0.003)
            XCTAssertEqual(clip.ground[end.frame][1], ground[1], accuracy: 0.003)
        }
    }

    func testInterruptedBoxJumpLandsBeforeRunningToTheBallOrLeaving() throws {
        let stage = Self.stage
        for side in ["l", "r"] {
            for entering in [true, false] {
                let clip = (entering ? "box-enter-from-" : "box-leave-") + side
                let original = CatFrame(clip: clip, frame: entering ? 22 : 13, x: 0.5)
                let landing = try XCTUnwrap(stage.landing(from: original, layout: .standard()))
                XCTAssertEqual(landing.frame(at: 0), original)
                XCTAssertNil(landing.frame(at: landing.duration))
                let last = try XCTUnwrap(landing.frame(at: landing.duration - 0.0001))
                let path = try XCTUnwrap(stage.clips[clip]?.ground)
                let feet = path[last.frame]
                let plans = [CatPlan.toyTapped(stage, layout: .standard(), from: landing.place),
                             CatPlan.leaving(stage, layout: .standard(), from: landing.place, duration: 2.833)]
                for plan in plans {
                    let next = plan.frames(at: 0)[0]
                    let start = try XCTUnwrap(stage.clips[next.clip]?.ground.first)
                    XCTAssertEqual(last.x + feet[0], next.x + start[0], accuracy: 0.003)
                    XCTAssertEqual(feet[1], start[1], accuracy: 0.003)
                }
            }
        }
        XCTAssertNil(stage.landing(from: CatFrame(clip: "walk-r", frame: 1, x: 0.2), layout: .standard()))
    }

    func testInterruptedCushionClipsFinishAtTheirActualHeight() throws {
        let stage = Self.stage
        for name in ["cushion-leave-l", "cushion-leave-r", "cushion-settle-from-l", "cushion-settle-from-r"] {
            let original = CatFrame(clip: name, frame: 8, x: stage.spots[0])
            let landing = try XCTUnwrap(stage.landing(from: original, layout: .standard()))
            XCTAssertEqual(landing.frame(at: 0), original)
            let last = try XCTUnwrap(landing.frame(at: landing.duration - 0.0001))
            let feet = try XCTUnwrap(stage.clips[name]?.ground[last.frame])
            let next = CatPlan.leaving(stage, layout: .standard(), from: landing.place, duration: 2.833).frames(at: 0)[0]
            let start = try XCTUnwrap(stage.clips[next.clip]?.ground.first)
            XCTAssertEqual(last.x + feet[0], next.x + start[0], accuracy: 0.003)
            XCTAssertEqual(feet[1], start[1], accuracy: 0.003)
        }
    }

    func testEveryRoomPoseUsesTheCompanionArtAndReachesAtTheToyContacts() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Apps")
        var names = Set<String>()
        for (name, clip) in Self.stage.clips {
            for index in 0..<clip.frames {
                let cel = CatFrame(clip: name, frame: index, x: 0.5).companion
                names.insert(cel.name)
                if CatPlan.touchesToy(name), index == 0 || index == clip.frames - 1 {
                    XCTAssertEqual(cel.name, "rise-3", "Start and end play with all paws planted")
                }
                XCTAssertEqual(cel.name == "reach-3", clip.contacts.contains(index), "\(name) frame \(index)")
                if clip.contacts.contains(index) { XCTAssertEqual(cel.mirrored, name.hasSuffix("-r")) }
            }
        }
        for i in 0..<CompanionCel.walkFrames { names.insert(CompanionCel.walk(i, left: false).name) }
        let shipped = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Shared/Cat"),
                                                                   includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "webp" }.map { $0.deletingPathExtension().lastPathComponent }
        XCTAssertEqual(names, Set(shipped))
        XCTAssertEqual(names.count, 32)
    }

    func testWalkingClockSamplesEveryDrawingAcrossTheStride() {
        let stage = Self.stage
        let interval = CompanionCel.walkSampleInterval
        let stride = 128 * CompanionCel.walkWidth / 400 / stage.walkSpeed
        for phase in 0..<20 {
            let start = Double(phase) / 20 * interval
            let frames = Swift.stride(from: start, to: stride, by: interval).map {
                CompanionCel.step(distance: $0 * stage.walkSpeed).frame
            }
            XCTAssertEqual(Set(frames), Set(0..<16), "Phase \(phase): \(frames)")
        }
    }

    func testLoadedPawsStayCloseToTheirContactPoints() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Apps/Shared/Cat")
        // Measure the actual floor contacts in the bundled drawings, including the wraparound.
        for (start, first) in [(0, 293), (12, 178)] {
            for i in 0..<10 {
                let step = CompanionCel.step(distance: (Double(start + i) + 0.1) * CompanionCel.stepWidth)
                let url = root.appendingPathComponent("walk-\(step.frame).webp")
                let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
                let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                XCTAssertEqual(image.width, 400)
                XCTAssertEqual(image.height, 320)
                let mask = try XCTUnwrap(CGContext(data: nil, width: 400, height: 320, bitsPerComponent: 8,
                    bytesPerRow: 1600, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                mask.draw(image, in: CGRect(x: 0, y: 0, width: 400, height: 320))
                let pixels = try XCTUnwrap(mask.data).assumingMemoryBound(to: UInt8.self)
                let center = first - 8 * i
                var sum = 0, count = 0
                for y in 299...302 {
                    for x in (center - 22)...(center + 22) where pixels[4 * (400 * y + x) + 3] >= 128 {
                        sum += x
                        count += 1
                    }
                }
                XCTAssertGreaterThan(count, 25)
                let world = step.distance * 400 / CompanionCel.walkWidth + Double(sum) / Double(max(1, count))
                XCTAssertEqual(world, Double(start * 8 + first), accuracy: 1)
            }
        }
    }

    func testCompanionWalkFollowsMeasuredPawSpacingInBothDirections() {
        let stage = Self.stage
        for sign in [-1.0, 1.0] {
            let plan = CatPlan(stage: stage, prefix: [.walk(from: 0.5, to: 0.5 + sign * 0.3)], loop: [])
            for index in 0...16 {
                let pixels = Double(index) * 8
                let distance = pixels * CompanionCel.walkWidth / 400
                let pose = plan.frames(at: (distance + 0.00001) / stage.walkSpeed)[0]
                XCTAssertEqual(pose.x, 0.5 + sign * distance, accuracy: 1e-8)
                XCTAssertEqual(pose.companion.name, "walk-\(index % 16)")
                XCTAssertEqual(pose.companion.mirrored, sign < 0)
                XCTAssertNotNil(pose.drawing(on: stage.clips[pose.clip]?.ground ?? []))
            }
        }
    }

    func testMovingAnOccupiedSeatKeepsOnlyTheRemainingLookAtTheOriginalSpot() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            var moved = layout
            moved.move(.toy, to: layout.spot(of: .box))
            for place in [CatPlan.Place.cushion, .box] {
                let plan = CatPlan.toyTapped(stage, layout: layout, from: place)
                let frame = try XCTUnwrap(plan.frames(at: 0).first)
                let duration = stage.duration(frame.clip)
                let edit = duration / 2
                XCTAssertNil(plan.continuingApproach(at: edit, from: layout.items, to: moved, seed: 1))
                let result = try XCTUnwrap(plan.continuingApproach(at: edit, from: layout.items, to: swapped, seed: 1))
                XCTAssertTrue(result.restart)
                let still = try XCTUnwrap(plan.continuingStillPlay(at: edit, from: layout.items, to: swapped, seed: 1))
                for next in [result.plan, still] {
                    let look = try XCTUnwrap(next.still(at: 0))
                    XCTAssertEqual(look.frame.x, frame.x)
                    XCTAssertEqual(look.frame.companion.name, "rise-3")
                    let pet = CatPetting(at: 8, place: place, held: [frame])
                    let held = pet.followingEdit(in: next, at: 8.2, reduceMotion: false)
                    XCTAssertEqual(held.at, pet.at)
                    XCTAssertEqual(held.place, look.place)
                    XCTAssertEqual(held.held, [look.frame])
                    XCTAssertEqual(held.held.first?.pettedOnFloor.x, frame.x)
                    XCTAssertEqual(held.followingEdit(in: next, at: 8.3, reduceMotion: false).held, held.held)
                    XCTAssertEqual(look.frame.companion.mirrored, stage.x(of: .toy, in: layout) < frame.x)
                    XCTAssertEqual(next.activity(at: duration - edit - 0.01), .watching)
                    XCTAssertNotEqual(next.activity(at: duration - edit + 0.01), .watching)
                    XCTAssertEqual(next.frames(at: next.prefixDuration + 0.1).last?.x, stage.x(of: .cushion, in: swapped))
                }
            }
        }
    }

    func testLookingTowardYarnAndFollowingItFromEitherBed() throws {
        for layout in Self.layouts {
            for place in [CatPlan.Place.cushion, .box] {
                let first = CatPlan.toyTapped(Self.stage, layout: layout, from: place)
                let look = try XCTUnwrap(first.still(at: 0.5))
                XCTAssertEqual(look.activity, .watching)
                let toy = Self.stage.x(of: .toy, in: layout)
                XCTAssertEqual(look.frame.companion.mirrored, toy < look.frame.x, "Look at the ball")
                let play = CatPlan.home(Self.stage, layout: layout, from: look.place, toyFirst: true)
                let contact = try XCTUnwrap(play.contactTimes.first)
                XCTAssertLessThan(contact.time, play.prefixDuration)
                XCTAssertEqual(contact.x, toy)
                XCTAssertEqual(play.activity(at: play.prefixDuration + 0.5), .resting)
            }
        }
    }

    private static let layouts: [LoungeLayout] = {
        let orders: [[LoungeItem]] = [[.cushion, .box, .toy], [.cushion, .toy, .box], [.box, .cushion, .toy],
                                      [.box, .toy, .cushion], [.toy, .cushion, .box], [.toy, .box, .cushion]]
        return orders.map { LoungeLayout(theme: .terracotta, items: $0)! }
    }()

    private func facing(after name: String) -> Int {
        if name.hasPrefix("play-") { return name == "play-r" ? -1 : 1 }
        // A single touch ends still facing the ball.
        if name.hasPrefix("tap-") { return name == "tap-r" ? 1 : -1 }
        if name.hasSuffix("from-l") || name.hasSuffix("-r") { return 1 }
        return -1
    }

    /// Walks the segments and checks that each starts where the last ended, facing the way the cat faces.
    private func checkContinuity(_ segments: [CatPlan.Segment], from start: (x: Double, facing: Int?),
                                 _ label: String) {
        let stage = Self.stage
        var x = start.x
        var facing = start.facing
        for segment in segments {
            switch segment {
            case let .clip(name, at, _, _):
                let clip = stage.clips[name]!
                XCTAssertEqual(at + clip.start, x, accuracy: 1e-9, "\(label): \(name) starts where the cat is")
                if clip.start != clip.end || CatPlan.touchesToy(name), let facing {
                    let needed = CatPlan.touchesToy(name) ? (name.hasSuffix("-r") ? 1 : -1)
                        : (name.hasSuffix("from-l") ? 1 : name.hasSuffix("from-r") ? -1 : nil)
                    if let needed { XCTAssertEqual(facing, needed, "\(label): \(name) faces its way in") }
                }
                x = at + clip.end
                if clip.start != clip.end || CatPlan.touchesToy(name) { facing = self.facing(after: name) }
                if ["rest", "box-rest", "box-peek"].contains(name) { facing = nil }
            case let .slide(name, at, from, to, _):
                let clip = stage.clips[name]!
                XCTAssertEqual(at + from + clip.start, x, accuracy: 1e-9, "\(label): \(name) starts where the cat is")
                XCTAssertLessThanOrEqual(abs(to - from), CatPlan.slideLimit + 1e-9, "\(label): only short gaps slide")
                XCTAssertFalse(name.hasPrefix("play-"), "\(label): the paw meets the ball where it lies")
                if let facing, name.hasSuffix("from-l") || name.hasSuffix("from-r") {
                    XCTAssertEqual(facing, name.hasSuffix("from-l") ? 1 : -1, "\(label): \(name) faces its way in")
                }
                x = at + to + clip.end
                facing = self.facing(after: name)
            case let .walk(from, to):
                XCTAssertEqual(from, x, accuracy: 1e-9, "\(label): a walk starts where the cat is")
                XCTAssertEqual(facing, to > from ? 1 : -1, "\(label): the cat walks the way it faces")
                XCTAssertGreaterThanOrEqual(min(from, to), 0.06 - 1e-9, "\(label): the cat stays in the room")
                XCTAssertLessThanOrEqual(max(from, to), 0.94 + 1e-9, "\(label): the cat stays in the room")
                x = to
            case let .turn(at, to):
                XCTAssertEqual(at, x, accuracy: 1e-9)
                XCTAssertNotEqual(facing, to)
                facing = to
            case let .hold(name, _, at, _, _):
                XCTAssertEqual(at, x, accuracy: 1e-9, "\(label): the cat stops where it is")
                XCTAssertEqual(facing, name.hasSuffix("-r") ? 1 : -1, "\(label): it holds the way it faces")
            }
        }
    }

    func testEveryLayoutGivesAnUnbrokenRoutineThatFollowsTheProps() {
        let stage = Self.stage
        for layout in Self.layouts {
            let label = layout.items.map(\.rawValue).joined(separator: ",")
            let plan = CatPlan.home(stage, layout: layout, seed: 7)
            checkContinuity(plan.loop, from: (stage.x(of: .cushion, in: layout) + stage.clips["rest"]!.start, nil), label)
            // The cat rests on the cushion, climbs into the box and plays where the yarn ball is in this layout.
            var visited: [String: Double] = [:]
            for case let .clip(name, x, _, _) in plan.loop { visited[name] = x }
            XCTAssertEqual(visited["rest"], stage.x(of: .cushion, in: layout), label)
            XCTAssertEqual(visited["box-rest"], stage.x(of: .box, in: layout), label)
            XCTAssertTrue(plan.loop.contains { segment in
                switch segment {
                case let .clip(name, _, _, _), let .slide(name, _, _, _, _): name.hasPrefix("box-enter")
                default: false
                }
            }, label)
            XCTAssertFalse(plan.contactTimes.isEmpty, label)
            for contact in plan.contactTimes {
                XCTAssertEqual(contact.x, stage.x(of: .toy, in: layout), label)
                XCTAssertNotEqual(plan.toyNudge(at: contact.time + 0.1), 0, "\(label): a paw touch rolls the ball")
            }
            XCTAssertEqual(plan.activity(at: 1), .resting)
            XCTAssertEqual(plan.place(at: 1), .cushion)
        }
    }

    func testDifferentLayoutsSendTheCatToDifferentPlaces() {
        let stage = Self.stage
        let plans = Self.layouts.map { CatPlan.home(stage, layout: $0, seed: 7) }
        let toyContacts = Set(plans.map { $0.contactTimes.first!.x })
        XCTAssertEqual(toyContacts.count, 3, "The paw meets the yarn ball on each of the three spots.")
        // With the same seed the cat leaves the cushion at the same moment, and walks somewhere else when the props
        // are elsewhere.
        let time = plans[0].loop.prefix { if case .clip("rest", _, _, _) = $0 { true } else { false } }
            .reduce(0) { $0 + $1.duration(speed: stage.walkSpeed) } + 2.5
        let positions = plans.map { plan -> Double in
            if case let .floor(x, _) = plan.place(at: time) { return (x * 100).rounded() }
            return -1
        }
        XCTAssertGreaterThan(Set(positions).count, 2, "\(positions)")
    }

    func testTheRoutineVariesWithTheSeedAndStaysMostlyQuiet() {
        let stage = Self.stage
        let layout = Self.layouts[0]
        var loops: Set<String> = []
        for seed in UInt64(0)..<20 {
            let plan = CatPlan.home(stage, layout: layout, seed: seed)
            checkContinuity(plan.loop, from: (stage.x(of: .cushion, in: layout), nil), "seed \(seed)")
            // The same seed always gives the same routine.
            XCTAssertEqual(describe(plan), describe(CatPlan.home(stage, layout: layout, seed: seed)))
            loops.insert(describe(plan))
            // Quiet is the default: most of the time the cat rests on the cushion or sits in the box.
            var quiet = 0.0
            for case let .clip(name, _, duration, _) in plan.loop where ["rest", "box-rest", "box-peek"].contains(name) {
                quiet += duration
            }
            XCTAssertGreaterThan(quiet / plan.loopDuration, 0.6, "seed \(seed)")
        }
        XCTAssertGreaterThan(loops.count, 15, "Different seeds give different routines.")
        // Within one pass the outings differ: not every rest is followed by the same trip.
        let plan = CatPlan.home(stage, layout: layout, seed: 3)
        let trips = Set(plan.loop.compactMap { segment -> String? in
            if case let .clip(name, _, _, _) = segment, name.hasPrefix("box-enter") || name.hasPrefix("play-") { return name }
            return nil
        })
        XCTAssertGreaterThan(trips.count, 1)
    }

    func testNeighbouringPropsAreReachedWithoutTurningBackAndForth() {
        let stage = Self.stage
        for layout in Self.layouts {
            for plan in [CatPlan.home(stage, layout: layout, seed: 3), CatPlan.home(stage, layout: layout, toyFirst: true)] {
                let segments = plan.prefix + plan.loop
                for (a, b) in zip(segments, segments.dropFirst()) {
                    if case .turn = a, case .turn = b { XCTFail("Two turns in a row in \(layout.items)") }
                    if case .turn = a, case let .walk(from, to) = b {
                        XCTAssertGreaterThan(abs(to - from), CatPlan.slideLimit, "A turn for a step too short to walk")
                    }
                }
            }
        }
    }

    private func describe(_ plan: CatPlan) -> String {
        plan.loop.map { segment -> String in
            switch segment {
            case let .clip(name, _, duration, _): "\(name):\(duration)"
            case let .slide(name, _, from, to, _): "\(name):\(from)>\(to)"
            case let .walk(from, to): "walk:\(from)>\(to)"
            case let .turn(_, to): "turn:\(to)"
            case let .hold(name, _, _, duration, _): "hold \(name):\(duration)"
            }
        }.joined(separator: " ")
    }

    func testStartingInTheBoxOrOnTheFloorJoinsTheRoutine() {
        let stage = Self.stage
        for layout in Self.layouts {
            let label = layout.items.map(\.rawValue).joined(separator: ",")
            let fromBox = CatPlan.home(stage, layout: layout, from: .box, seed: 1)
            checkContinuity(fromBox.prefix, from: (stage.x(of: .box, in: layout), nil), label + " box")
            XCTAssertEqual(fromBox.place(at: 0.5), .box)
            for (x, facing) in [(0.3, 1), (0.7, -1), (0.5, 1)] {
                let floor = CatPlan.home(stage, layout: layout, from: .floor(x: x, facing: facing))
                checkContinuity(floor.prefix, from: (x, facing), label + " floor")
                XCTAssertEqual(floor.place(at: floor.prefixDuration + 1), .cushion, label)
            }
            let toy = CatPlan.home(stage, layout: layout, from: .cushion, toyFirst: true)
            checkContinuity(toy.prefix, from: (stage.x(of: .cushion, in: layout), nil), label + " toy")
            XCTAssertLessThan(toy.contactTimes.first!.time, 10, "\(label): a tapped ball is played with soon")
        }
    }

    func testATappedBallTurnsTheHeadOfACatOnTheCushionOrInTheBox() {
        let stage = Self.stage
        for layout in Self.layouts {
            let label = layout.items.map(\.rawValue).joined(separator: ",")
            let toy = stage.x(of: .toy, in: layout)
            for (place, item, prefix) in [(CatPlan.Place.cushion, LoungeItem.cushion, "cushion-look-"),
                                          (.box, .box, "box-look-")] {
                let x = stage.x(of: item, in: layout)
                let plan = CatPlan.toyTapped(stage, layout: layout, from: place, seed: 2)
                guard case let .clip(name, at, _, _)? = plan.prefix.first else { return XCTFail(label) }
                XCTAssertEqual(name, prefix + (toy > x ? "r" : "l"), "\(label): the head turns toward the ball")
                XCTAssertEqual(at, x)
                XCTAssertEqual(plan.activity(at: 0.5), .watching)
                XCTAssertEqual(plan.place(at: 0.5), place, "\(label): looking does not move the cat")
                let looked = stage.duration(name)
                XCTAssertTrue(plan.contactTimes.allSatisfy { $0.time > looked + 1 },
                              "\(label): a cat that only looks does not run to the ball at once")
                checkContinuity(Array(plan.prefix.dropFirst()), from: (x, nil), label)
                let quiet = CatPlan.toyTapped(stage, layout: layout, from: place, staysOnCushion: true)
                XCTAssertEqual(quiet.place(at: quiet.prefixDuration + 0.5), .cushion)
            }
        }
    }

    func testATappedBallIsTouchedOnceOnlyByACatCloseToIt() {
        let stage = Self.stage
        for layout in Self.layouts {
            let label = layout.items.map(\.rawValue).joined(separator: ",")
            let toy = stage.x(of: .toy, in: layout)
            for side in [1, -1] {
                let stand = toy + stage.clips[side > 0 ? "tap-r" : "tap-l"]!.start
                guard stand > 0.08, stand < 0.92 else { continue }
                // Close by: a short way to where the paw reaches the ball, then one touch.
                let near = stand - Double(side) * 0.08
                let plan = CatPlan.toyTapped(stage, layout: layout, from: .floor(x: near, facing: side), seed: 2)
                checkContinuity(plan.prefix, from: (near, side), "\(label) near")
                let taps = plan.prefix.filter { if case let .clip(name, _, _, _) = $0 { name.hasPrefix("tap-") } else { false } }
                XCTAssertEqual(taps.count, 1, "\(label): one touch")
                let first = plan.contactTimes.first!
                XCTAssertEqual(first.x, toy, accuracy: 1e-9, "\(label): the paw meets the ball where it lies")
                XCTAssertLessThan(first.time, 2.5, "\(label): the touch comes at once")
                XCTAssertGreaterThan(plan.contactTimes.dropFirst().first?.time ?? .infinity, first.time + 3,
                                     "\(label): a single touch, not the two-touch play")
                // Far away: the cat stops and faces the ball instead.
                let far = toy - Double(side) * 0.45
                guard far > 0.08, far < 0.92 else { continue }
                let away = CatPlan.toyTapped(stage, layout: layout, from: .floor(x: far, facing: -side), seed: 2)
                checkContinuity(away.prefix, from: (far, -side), "\(label) far")
                XCTAssertTrue(away.prefix.contains { if case .hold = $0 { true } else { false } }, label)
                XCTAssertEqual(away.activity(at: CatPlan.turnTime + 0.2), .watching)
                XCTAssertEqual(away.frames(at: CatPlan.turnTime + 0.2).first?.companion, .rise(3, left: side < 0))
                XCTAssertTrue(away.contactTimes.allSatisfy { $0.time > CatPlan.watchTime + 2 },
                              "\(label): a far cat does not cross the room to the ball at once")
            }
        }
    }

    func testReduceMotionShowsTheSameStatesAsStillPoses() {
        let stage = Self.stage
        let stillClips: (String) -> Bool = { name in
            ["rest", "box-rest"].contains(name) || CatPlan.touchesToy(name) || name.contains("-look-")
        }
        for layout in Self.layouts {
            let label = layout.items.map(\.rawValue).joined(separator: ",")
            let plan = CatPlan.home(stage, layout: layout, seed: 3)
            var states = Set<String>()
            for step in 0..<Int(plan.duration * 4) {
                let time = Double(step) / 4
                let still = plan.still(at: time)!
                XCTAssertTrue(stillClips(still.frame.clip), "\(label): \(still.frame.clip) is a still pose")
                XCTAssertNotEqual(still.activity, .walking, label)
                let moving = plan.activity(at: time)
                if moving != .walking { XCTAssertEqual(still.activity, moving, "\(label) at \(time)") }
                states.insert(still.activity.rawValue)
            }
            XCTAssertEqual(states, ["resting", "in the paper box", "playing with the yarn ball"],
                           "\(label): the cat still goes to the box and the ball by itself")
            // A tap on the ball: the head turned toward it, then back to rest on time.
            let tapped = CatPlan.toyTapped(stage, layout: layout, from: .cushion, staysOnCushion: true)
            XCTAssertEqual(tapped.still(at: 0.2)?.activity, .watching)
            XCTAssertTrue(tapped.still(at: 0.2)!.frame.clip.hasPrefix("cushion-look-"))
            let after = tapped.still(at: tapped.prefixDuration + 0.2)!
            XCTAssertEqual(after.frame.clip, "rest")
            XCTAssertEqual(after.frame.x, stage.x(of: .cushion, in: layout))
        }
    }

    func testAPettedCatLeavesAndMovesFromWhereItWasShown() {
        let stage = Self.stage
        for layout in Self.layouts {
            let label = layout.items.map(\.rawValue).joined(separator: ",")
            let plan = CatPlan.home(stage, layout: layout, seed: 3)
            // The moment the routine gets the cat up from the cushion for the first time.
            var getsUp = 0.0
            while plan.place(at: getsUp) == .cushion { getsUp += 0.05 }
            // Petted on the cushion just before: the clock runs on while the cat stays where it is shown.
            let later = getsUp + 0.5
            XCTAssertNotEqual(plan.place(at: later), .cushion, label)
            let seen = plan.seenPlace(at: later, petted: .cushion, reduceMotion: false)
            XCTAssertEqual(seen, .cushion, "\(label): a petted cat is where it was petted")
            // Invited before the petting ends, it leaves from the cushion it was shown on.
            let leaving = CatPlan.leaving(stage, layout: layout, from: seen, duration: 2.833)
            XCTAssertEqual(leaving.frames(at: 0).first?.clip, "cushion-leave-r", label)
            XCTAssertEqual(leaving.frames(at: 0).first?.x, stage.x(of: .cushion, in: layout), label)
            // A new layout during the petting starts from the cushion too.
            XCTAssertEqual(CatPlan.home(stage, layout: layout, from: seen).place(at: 0.5), .cushion, label)
            // With Reduce Motion the place is the still pose's.
            XCTAssertEqual(plan.seenPlace(at: later, petted: nil, reduceMotion: true), plan.still(at: later)?.place)
        }
    }

    func testSettlingKeepsTheSameFacingIntoRest() throws {
        let stage = Self.stage
        for layout in Self.layouts {
            let coming = CatPlan.coming(stage, layout: layout, duration: 3.233)
            let seated = try XCTUnwrap(coming.frames(at: coming.duration - 3.5 / stage.fps).last)
            let last = try XCTUnwrap(coming.frames(at: coming.duration).last)
            XCTAssertTrue(seated.companion.mirrored)
            XCTAssertEqual(last.companion.mirrored, seated.companion.mirrored)

            let home = CatPlan.home(stage, layout: layout, toyFirst: true)
            let before = try XCTUnwrap(home.frames(at: home.prefixDuration - 3.5 / stage.fps).last)
            for delay in [0.01, 0.7, 1.2] {
                let resting = try XCTUnwrap(home.frames(at: home.prefixDuration + delay).last)
                XCTAssertEqual(resting.companion.mirrored, before.companion.mirrored)
            }
        }
    }

    func testVisitFromAPettedReachRestoresThePawAtTheNextContact() throws {
        for name in ["play-l", "play-r"] {
            let touching = CatFrame(clip: name, frame: 10, x: 0.5)
            let paused = try XCTUnwrap(Self.stage.landing(from: touching.pettedOnFloor, layout: .standard()))
            let original = try XCTUnwrap(Self.stage.landing(from: touching, layout: .standard()))
            let next = original.duration * 5.5 / 16
            let resumed = try XCTUnwrap(paused.frame(at: next))
            XCTAssertEqual(resumed.frame, 15)
            XCTAssertEqual(resumed.companion.name, "reach-3")
            XCTAssertEqual(resumed.companion, original.frame(at: next)?.companion)
        }
    }

    func testScheduledPetKeepsTheLandingWhenOtherPropsMove() throws {
        let original = LoungeLayout.standard()
        let swapped = try XCTUnwrap(LoungeLayout(theme: .terracotta, items: [.toy, .box, .cushion]))
        let moved = try XCTUnwrap(LoungeLayout(theme: .terracotta, items: [.cushion, .toy, .box]))
        let frame = CatFrame(clip: "box-enter-from-l", frame: 22, x: 0.5)
        let jump = try XCTUnwrap(Self.stage.landing(from: frame, layout: original))
        XCTAssertTrue(jump.keepsTarget(from: original.items, to: swapped))
        XCTAssertFalse(jump.keepsTarget(from: original.items, to: moved))
    }

    func testPettingInterruptsAReachButFinishesAJump() throws {
        let stage = Self.stage
        for clip in ["tap-l", "tap-r", "play-l", "play-r"] {
            let contacts = try XCTUnwrap(stage.clips[clip]?.contacts)
            XCTAssertFalse(contacts.isEmpty)
            for contact in contacts {
                let pose = CatFrame(clip: clip, frame: contact, x: 0.5)
                XCTAssertNotNil(stage.landing(from: pose, layout: .standard()))
                XCTAssertNil(stage.landing(from: pose, layout: .standard(), forPetting: true))
                let held = pose.pettedOnFloor
                XCTAssertEqual(held.companion.name, "repose-5")
                XCTAssertEqual(held.companion.facesLeft, pose.companion.facesLeft)
                XCTAssertEqual(held.frame, contact)
            }
        }
        let jump = CatFrame(clip: "box-enter-from-l", frame: 5, x: 0.5)
        XCTAssertNotNil(stage.landing(from: jump, layout: .standard(), forPetting: true))
    }

    func testMovingTheSeatBeforePettingWithoutPlayUsesTheFeetStillInFlight() throws {
        let stage = Self.stage
        for (item, clip) in [(LoungeItem.cushion, "cushion-settle-from-r"), (.box, "box-enter-from-l")] {
            let layout = LoungeLayout.standard()
            let frame = CatFrame(clip: clip, frame: 5, x: stage.x(of: item, in: layout))
            let landing = try XCTUnwrap(stage.landing(from: frame, layout: layout, forPetting: true))
            let future = try XCTUnwrap(landing.frame(at: landing.duration - 0.0001))
            let pet = CatPetting(at: 3, place: landing.place, held: [future])
            let plan = CatPlan.home(stage, layout: layout, from: landing.place)
            for time in [-landing.duration, -landing.duration / 2, -0.01] {
                let visible = plan.seenPlace(at: time, petted: nil, reduceMotion: false, landing: landing)
                guard case let .floor(x, _) = visible else { return XCTFail("Expected airborne feet") }
                let held = pet.onFloor(at: 3 + time, from: visible)
                XCTAssertEqual(held.at, 3 + time)
                XCTAssertEqual(held.place, visible)
                XCTAssertEqual(held.held.last?.x, x)
            }
        }
    }

    func testMovingTheBallDuringPettingDropsTheOldContactBeforeAVisit() throws {
        let stage = Self.stage
        for clip in ["play-r", "play-l", "tap-r", "tap-l"] {
            let index = try XCTUnwrap(stage.clips[clip]?.contacts.first)
            let frame = CatFrame(clip: clip, frame: index, x: 0.5)
            let x = frame.x + (try XCTUnwrap(stage.clips[clip]?.ground[index].first))
            let place = CatPlan.Place.floor(x: x, facing: frame.companion.facesLeft ? -1 : 1)
            let pet = CatPetting(at: 1, place: place, held: [frame])
            let held = pet.onFloor(at: 1.3, from: place)
            XCTAssertEqual(held.at, 1)
            XCTAssertEqual(held.place, place)
            let pose = try XCTUnwrap(held.held.last)
            XCTAssertEqual(pose.x, x)
            XCTAssertNil(stage.landing(from: pose.pettedOnFloor, layout: .standard()))
        }
    }

    func testRearrangingDuringALandingUsesVisibleFeetInsteadOfFutureBox() throws {
        let stage = Self.stage
        let frame = CatFrame(clip: "box-enter-from-l", frame: 5, x: 0.5)
        let landing = try XCTUnwrap(stage.landing(from: frame, layout: .standard()))
        let plan = CatPlan.toyTapped(stage, layout: .standard(), from: .box)
        let feet = try XCTUnwrap(stage.clips[frame.clip]?.ground[frame.frame].first)
        let seen = plan.seenPlace(at: -landing.duration, petted: nil, reduceMotion: false, landing: landing)
        XCTAssertEqual(seen, .floor(x: frame.x + feet, facing: 1))
        XCTAssertEqual(plan.seenPlace(at: 0, petted: nil, reduceMotion: false, landing: landing), .box)
    }

    func testPettingAtTheBallClosesEyesAtTheSameGroundSample() throws {
        for clip in ["play-l", "play-r", "tap-l", "tap-r"] {
            let contact = try XCTUnwrap(Self.stage.clips[clip]?.contacts.first)
            let reaching = CatFrame(clip: clip, frame: contact, x: 0.5)
            XCTAssertTrue(reaching.companion.name.hasPrefix("reach-"))
            let pet = reaching.pettedOnFloor
            XCTAssertEqual(pet.clip, reaching.clip)
            XCTAssertEqual(pet.frame, reaching.frame)
            XCTAssertEqual(pet.x, reaching.x)
            XCTAssertEqual(pet.companion.name, "repose-5")
            XCTAssertEqual(pet.companion.mirrored, clip.hasSuffix("-l"))
        }
    }

    func testReducingMotionFreezesTheDepartureInPlaceUntilItFades() throws {
        let duration = 2.833
        let touch = CatFrame(clip: "tap-l", frame: 4, x: 0.5)
        let landing = try XCTUnwrap(Self.stage.landing(from: touch, layout: .standard()))
        for place in [CatPlan.Place.box, .floor(x: 0.4, facing: -1), landing.place] {
            let plan = CatPlan.leaving(Self.stage, layout: .standard(), from: place, duration: duration)
            for stop in [0.1, 1.3, 2.65] {
                var departure = CatDeparture.moving(plan, landing: place == landing.place ? landing : nil)
                let previous = try XCTUnwrap(departure.frames(at: stop, duration: duration).first)
                departure.freeze(at: stop, duration: duration)
                XCTAssertEqual(departure.frames(at: stop, duration: duration).first, previous)
                let later = try XCTUnwrap(departure.frames(at: stop + 0.1, duration: duration).first)
                XCTAssertEqual(later.x, previous.x)
                XCTAssertEqual(later.frame, previous.frame)
                XCTAssertEqual(later.clip, previous.clip)
                XCTAssertLessThanOrEqual(later.opacity, previous.opacity)
                XCTAssertEqual(departure.frames(at: duration, duration: duration).first?.opacity, 0)
            }
        }
    }

    func testStillPetClosesEyesWithoutChangingTheLookDirection() throws {
        for layout in Self.layouts {
            for place in [CatPlan.Place.cushion, .box] {
                let plan = CatPlan.toyTapped(Self.stage, layout: layout, from: place)
                let look = try XCTUnwrap(plan.still(at: 0.2)).frame
                let clip = place == .box ? "box-pet" : "pet"
                XCTAssertLessThan(CatFrame.stillPetFrame, try XCTUnwrap(Self.stage.clips[clip]).frames)
                var pet = CatFrame(clip: clip, frame: CatFrame.stillPetFrame, x: look.x)
                pet.restFacesLeft = look.companion.mirrored
                XCTAssertEqual(pet.companion.mirrored, look.companion.mirrored)
                XCTAssertEqual(pet.companion.name, "repose-5")
                XCTAssertNotEqual(look.companion.name, pet.companion.name)
            }
        }
    }

    func testRestFacesTheSameWayAcrossBreathsPettingAndRoutineLoops() throws {
        let stage = Self.stage
        for left in [true, false] {
            var rest = CatPlan.resting(stage, layout: Self.layouts[0])
            rest.initialRestFacesLeft = left
            XCTAssertEqual(rest.still(at: 1)?.frame.companion.mirrored, left)
            for tick in 0...80 {
                let frame = try XCTUnwrap(rest.frames(at: Double(tick) / stage.fps).first)
                XCTAssertEqual(frame.companion.mirrored, left)
                var pet = CatFrame(clip: "pet", frame: tick % 32, x: frame.x)
                pet.restFacesLeft = frame.companion.mirrored
                XCTAssertEqual(pet.companion.mirrored, left)
            }
        }
        for layout in Self.layouts {
            var plan = CatPlan.home(stage, layout: layout)
            plan.initialRestFacesLeft = true
            var expected = true
            var elapsed = 0.0
            for segment in plan.loop + plan.loop {
                let frame = try XCTUnwrap(plan.frames(at: elapsed + 0.001).first)
                if frame.clip.contains("-from-") { expected = frame.clip.hasSuffix("-r") }
                if ["rest", "box-rest", "box-peek"].contains(frame.clip) {
                    XCTAssertEqual(frame.companion.mirrored, expected, frame.clip)
                    let still = try XCTUnwrap(plan.still(at: elapsed + 0.001))
                    XCTAssertEqual(still.frame.companion.mirrored, expected, frame.clip)
                    if elapsed > 0 {
                        let approach = try XCTUnwrap(plan.still(at: elapsed - 0.001))
                        XCTAssertEqual(approach.frame.companion.mirrored, expected, frame.clip)
                    }
                }
                elapsed += plan.length(segment)
            }
        }
    }

    func testVisitsLeaveAndComeBackInTheirFixedTimes() {
        let stage = Self.stage
        for layout in Self.layouts {
            for place in [CatPlan.Place.cushion, .box, .floor(x: 0.4, facing: -1)] {
                let leaving = CatPlan.leaving(stage, layout: layout, from: place, duration: 2.833)
                XCTAssertEqual(leaving.duration, 2.833, accuracy: place == .box ? 0.2 : 0.001)
                XCTAssertEqual(leaving.frames(at: leaving.duration).first?.opacity ?? 0, 0, accuracy: 0.001,
                               "The cat has left the room at the end.")
            }
            let coming = CatPlan.coming(stage, layout: layout, duration: 3.233)
            XCTAssertEqual(coming.duration, 3.233, accuracy: 0.001)
            XCTAssertEqual(coming.frames(at: 0).first?.opacity, 0)
            let last = coming.frames(at: coming.duration).first!
            XCTAssertEqual(last.clip, "cushion-settle-from-r")
            XCTAssertEqual(last.x, stage.x(of: .cushion, in: layout), "The cat comes home to the latest cushion.")
        }
    }
}
