import XCTest
@testable import MacLoungeKit

final class CatSignalTests: XCTestCase {
    func testADecisionIsToldBeforeSomethingToCleanUp() {
        XCTAssertEqual(CatSignal.lead([.box, .wand]), .wand)
        XCTAssertEqual(CatSignal.lead([.box]), .box)
        XCTAssertNil(CatSignal.lead([]))
        // Signals without records behind them yet are not told.
        XCTAssertNil(CatSignal.lead([.yarn, .mouse]))
        XCTAssertEqual(CatSignal.lead([.yarn, .mouse, .bell]), .bell)
        XCTAssertEqual(CatSignal.lead([.bell, .box]), .box)
        XCTAssertEqual(CatSignal.lead([.bell, .box, .wand]), .wand)
    }

    func testEverySignalSaysItsMeaningInWords() {
        for signal in CatSignal.allCases {
            XCTAssertFalse(signal.name.isEmpty)
            XCTAssertFalse(signal.meaning.isEmpty)
        }
        XCTAssertEqual(CatSignal.allCases.filter(\.inUse), [.wand, .box, .bell])
    }

    func testTheCatClimbsOntoTheTVAndHoldsStill() {
        for layout in [LoungeLayout.standard(), LoungeLayout(theme: .terracotta, items: [.box, .toy, .cushion])!] {
            let floor = RoomMotion.Floor(layout)
            let errand = RoomMotion.Errand(from: RoomMotion.resting(on: floor), to: .tvTop, floor: floor)
            XCTAssertEqual(errand.hold.x, RoomMotion.Errand.tvSeat, accuracy: 0.5)
            XCTAssertEqual(errand.hold.y, RoomMotion.Errand.tvTopY, accuracy: 0.5)
            XCTAssertGreaterThan(errand.duration, 3)
            XCTAssertLessThan(errand.duration, 14, "the cat arrives while the user still looks")
            // Before arriving it is never off the room, and afterwards it holds the same pose.
            for step in stride(from: 0.0, to: errand.duration, by: 0.1) {
                let pose = errand.pose(at: step)
                XCTAssertTrue((20...370).contains(pose.x), "x \(pose.x) at \(step)")
                // The jump's arc rises up to 17 points above the TV's top, as in the routine.
                XCTAssertTrue((230...700).contains(pose.y), "y \(pose.y) at \(step)")
            }
            for later in [5.0, 60.0] {
                let pose = errand.pose(at: errand.duration + later)
                XCTAssertEqual([pose.x, pose.y, pose.direction], [errand.hold.x, errand.hold.y, errand.hold.direction])
                XCTAssertEqual(pose.clip, errand.hold.clip)
                XCTAssertEqual(pose.frame, errand.hold.frame)
            }
        }
    }

    func testTheWayBackEndsOnTheCushion() {
        let floor = RoomMotion.Floor.standard
        for spot in [RoomMotion.Spot.tvTop, .box] {
            let errand = RoomMotion.Errand(from: RoomMotion.resting(on: floor), to: spot, floor: floor)
            let back = errand.homeward(floor: floor)
            let end = back.pose(at: back.duration - 0.01)
            let rest = RoomMotion.resting(on: floor)
            XCTAssertEqual(end.x, rest.x, accuracy: 1, "\(spot)")
            XCTAssertEqual(end.y, rest.y, accuracy: 1, "\(spot)")
        }
    }

    func testTheCatGoesIntoTheBoxWhereverItIs() {
        for layout in [LoungeLayout.standard(), LoungeLayout(theme: .terracotta, items: [.box, .toy, .cushion])!] {
            let floor = RoomMotion.Floor(layout)
            let errand = RoomMotion.Errand(from: RoomMotion.resting(on: floor), to: .box, floor: floor)
            XCTAssertEqual(errand.hold.x, floor.box, accuracy: 0.5)
            XCTAssertEqual(errand.hold.y, RoomMotion.Floor.boxY, accuracy: 0.5)
            // From the TV's top it comes down by the stand rather than dropping.
            let tv = RoomMotion.Errand(from: RoomMotion.resting(on: floor), to: .tvTop, floor: floor)
            let next = RoomMotion.Errand(from: tv.hold, to: .box, floor: floor)
            XCTAssertEqual(next.hold.x, floor.box, accuracy: 0.5)
            var lowest = 0.0
            for step in stride(from: 0.0, to: 2.5, by: 0.05) { lowest = max(lowest, next.pose(at: step).y) }
            XCTAssertLessThanOrEqual(lowest, 600, "still on its way down by the stand after 2.5 s")
        }
    }
}
