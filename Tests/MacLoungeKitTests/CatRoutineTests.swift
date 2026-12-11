import Foundation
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
                             contacts: action["contacts"] as? [Int] ?? [])
        }
        return LoungeStage(spots: spots, clips: clips, fps: json["fps"] as! Double,
                           walkSpeed: (json["walk"] as! [String: Double])["speed"]!)
    }()

    private static let layouts: [LoungeLayout] = {
        let orders: [[LoungeItem]] = [[.cushion, .box, .toy], [.cushion, .toy, .box], [.box, .cushion, .toy],
                                      [.box, .toy, .cushion], [.toy, .cushion, .box], [.toy, .box, .cushion]]
        return orders.map { LoungeLayout(theme: .terracotta, items: $0)! }
    }()

    private func facing(after name: String) -> Int {
        if name.hasPrefix("play-") { return name == "play-r" ? -1 : 1 }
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
                if clip.start != clip.end || name.hasPrefix("play-"), let facing {
                    let needed = name.hasPrefix("play-") ? (name == "play-r" ? 1 : -1)
                        : (name.hasSuffix("from-l") ? 1 : name.hasSuffix("from-r") ? -1 : nil)
                    if let needed { XCTAssertEqual(facing, needed, "\(label): \(name) faces its way in") }
                }
                x = at + clip.end
                if clip.start != clip.end || name.hasPrefix("play-") { facing = self.facing(after: name) }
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
