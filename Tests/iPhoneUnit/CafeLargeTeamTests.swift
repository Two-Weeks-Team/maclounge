import Foundation
import XCTest

final class CafeLargeTeamTests: XCTestCase {
    func testOnlyTheSevenOriginalRoutesAreUsedAndEveryMemberCanBeFound() {
        for count in [0, 1, 6, 7, 8, 10, 32, 128] {
            let first = Array(0..<min(count, 7))
            XCTAssertEqual(CafeFloor.occupants(count: count, selected: nil), first)
            for selected in -1...count {
                let slots = CafeFloor.occupants(count: count, selected: selected)
                XCTAssertEqual(slots.count, first.count)
                XCTAssertEqual(Set(slots).count, slots.count)
                XCTAssertTrue(slots.allSatisfy((0..<count).contains))
                if selected >= 7, selected < count {
                    XCTAssertEqual(slots.first, selected)
                    XCTAssertEqual(slots.dropFirst(), first.dropFirst())
                } else {
                    XCTAssertEqual(slots, first)
                }
                if (0..<count).contains(selected) { XCTAssertTrue(slots.contains(selected)) }
            }
        }
    }

    func testASelectionFollowsTheNameWhenTheRosterGrowsOrShrinks() {
        let eight = (1...8).map { "member-\($0)" }
        let selected = "member-8"
        for roster in [Array(eight.suffix(7)), eight, Array(eight.reversed()), Array(eight.prefix(7)), []] {
            let visible = CafeFloor.occupants(count: roster.count, selected: roster.firstIndex(of: selected))
                .map { roster[$0] }
            XCTAssertEqual(visible.filter { $0 == selected }.count, roster.contains(selected) ? 1 : 0)
            XCTAssertEqual(Set(visible).count, min(roster.count, 7))
        }
    }

    func testAClippedHitNeverLeavesANarrowButtonAtTheViewportEdge() throws {
        let floor = try XCTUnwrap(CafeFloor(folder: Bundle(for: Self.self).resourceURL))
        let pose = floor.pose(slot: 0, count: 7, elapsed: 0, still: true)
        XCTAssertNil(pose.target(at: pose.hit.maxX - 43, scale: 1))
        XCTAssertNil(pose.target(at: pose.hit.minX + 43 - 390, scale: 1))
        XCTAssertEqual(pose.target(at: pose.hit.maxX - 44, scale: 1)?.width, 44)
        XCTAssertEqual(pose.target(at: pose.hit.minX + 44 - 390, scale: 1)?.width, 44)
        XCTAssertNil(pose.target(at: 0, scale: 1))
        XCTAssertEqual(pose.target(at: floor.center, scale: 1), pose.hit)
    }

    func testNarrowViewportAtTheSeamKeepsVisibleCentresTappable() throws {
        let floor = try XCTUnwrap(CafeFloor(folder: Bundle(for: Self.self).resourceURL))
        let left = 72.75
        let scale = 320.0 / 390
        let poses = (0..<7).map { floor.pose(slot: $0, count: 7, elapsed: 108.6, still: false) }
        let centred = poses.filter { (left...left + 390).contains($0.x) }
        XCTAssertEqual(centred.count, 3)
        for pose in centred {
            let button = try XCTUnwrap(pose.target(at: left, scale: scale))
            XCTAssertEqual(button.width, 44)
            XCTAssertGreaterThanOrEqual(button.minX, max(left, pose.rect.minX) * scale - 0.001)
            XCTAssertLessThanOrEqual(button.maxX, min(left + 390, pose.rect.maxX) * scale + 0.001)
        }
    }

    func testRosterSelectionFitsAndAllEligibleTargetsAreSeparate() throws {
        let floor = try XCTUnwrap(CafeFloor(folder: Bundle(for: Self.self).resourceURL))
        for time in [0.0, 1.2, 2.0, 5.1, 8.8, 17.0] {
            let poses = (0..<7).map { floor.pose(slot: $0, count: 7, elapsed: time, still: true) }
            for width in [320.0, 375, 390, 430] {
                let scale = width / 390
                for pose in poses {
                    let left = min(780, max(0, pose.x - 195))
                    let target = try XCTUnwrap(pose.target(at: left, scale: scale))
                    XCTAssertEqual(target.width, 104 * scale, accuracy: 0.001)
                    XCTAssertEqual(target.height, 78 * scale, accuracy: 0.001)
                }
                for left in stride(from: 0.0, through: 780.0, by: 5.0) {
                    let targets = poses.compactMap { $0.target(at: left, scale: scale) }
                    for (i, target) in targets.enumerated() {
                        XCTAssertGreaterThanOrEqual(target.width, 44)
                        XCTAssertGreaterThanOrEqual(target.height, 44)
                        XCTAssertGreaterThanOrEqual(target.minX, left * scale - 0.001)
                        XCTAssertLessThanOrEqual(target.maxX, left * scale + width + 0.001)
                        XCTAssertFalse(targets.dropFirst(i + 1).contains(where: target.intersects))
                    }
                }
            }
        }
    }
}
