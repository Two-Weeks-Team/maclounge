import Foundation
import XCTest
@testable import MacLoungeKit

final class LivingRoomTests: XCTestCase {
    /// Every arrangement the Mac can make: three items on three spots.
    static let layouts: [LoungeLayout] = {
        let items = LoungeItem.allCases
        var all: [LoungeLayout] = []
        for a in items { for b in items where b != a { for c in items where c != a && c != b {
            for theme in LoungeTheme.allCases { all.append(LoungeLayout(theme: theme, items: [a, b, c])!) }
        } } }
        return all
    }()

    func testEveryArrangementGivesTwelveRooms() {
        XCTAssertEqual(Self.layouts.count, 12)
        XCTAssertEqual(Set(Self.layouts.map { RoomMotion.Floor($0) }).count, 6)
    }

    func testTourKeepsFeetPlantedAndClosesWithoutTeleporting() {
        for layout in Self.layouts {
            let floor = RoomMotion.Floor(layout)
            let duration = RoomMotion.duration(floor)
            var previous = RoomMotion.pose(at: 0, floor: floor)
            var clips = Set<String>()
            for tick in 1...Int(duration * 60 + 1) {
                let pose = RoomMotion.pose(at: Double(tick) / 60, floor: floor)
                clips.insert(pose.clip)
                XCTAssertTrue((30...360).contains(pose.x), "\(layout.items) at \(pose.x)")
                XCTAssertLessThan(hypot(pose.x - previous.x, pose.y - previous.y), 32, "\(layout.items) \(pose.clip)")
                if pose.clip == "walk", previous.clip == "walk" {
                    XCTAssertEqual(pose.y, previous.y)
                    XCTAssertEqual(abs(pose.x - previous.x), RoomMotion.speed / 60, accuracy: 0.001)
                }
                previous = pose
            }
            XCTAssertTrue(clips.isSuperset(of: ["eat", "sip", "gaze", "walk", "leap", "sleep", "pivot", "swat"]))
            // The loop closes where it starts: seated on the cushion.
            let start = RoomMotion.pose(at: 0, floor: floor)
            XCTAssertEqual(previous.x, start.x, accuracy: 0.001)
            XCTAssertEqual(previous.y, start.y, accuracy: 0.001)
            XCTAssertEqual(start.x, floor.cushion)
        }
    }

    /// The cat naps on the cushion, rests in the box and swats the yarn ball where the Mac put each of them, and eats
    /// and drinks at the two bowls, which do not move.
    func testTheRoutineUsesEachItemWhereTheMacPutIt() {
        for layout in Self.layouts {
            let floor = RoomMotion.Floor(layout)
            XCTAssertEqual(floor.cushion, RoomMotion.Floor.spots[layout.spot(of: .cushion).rawValue])
            XCTAssertEqual(floor.box, RoomMotion.Floor.spots[layout.spot(of: .box).rawValue])
            XCTAssertEqual(floor.toy, RoomMotion.Floor.spots[layout.spot(of: .toy).rawValue])
            var sleeping = Set<Double>(), boxed = 0, swats = Set<Double>(), meals = Set<Double>()
            for tick in 0..<Int(RoomMotion.duration(floor) * 30) {
                let pose = RoomMotion.pose(at: Double(tick) / 30, floor: floor)
                switch pose.clip {
                case "sleep" where !RoomMotion.inBox(pose, floor: floor):
                    sleeping.insert(pose.x)
                    XCTAssertEqual(pose.y, RoomMotion.Floor.cushionY)
                case "swat": swats.insert(pose.x)
                case "eat", "sip": meals.insert(pose.x)
                default: break
                }
                if RoomMotion.inBox(pose, floor: floor) { boxed += 1 }
            }
            XCTAssertEqual(sleeping, [floor.cushion], "\(layout.items)")
            XCTAssertGreaterThan(boxed, 30, "\(layout.items)")
            XCTAssertEqual(swats.count, 1)
            XCTAssertLessThanOrEqual(abs(swats.first! - floor.toy), 40, "\(layout.items)")
            XCTAssertEqual(meals.map { $0.rounded() }.sorted(), [93, 298])
        }
    }

    /// Two taps on the ball from anywhere in the day: the cat walks to the ball, swats beside it and goes back to the
    /// cushion, where the day starts again, without jumping across the room. Reduce Motion shows only still poses.
    func testATripToTheBallStartsAnywhereAndEndsOnTheCushion() {
        for layout in Self.layouts where layout.theme == .sage {
            let floor = RoomMotion.Floor(layout)
            let day = RoomMotion.duration(floor)
            for start in stride(from: 0.0, to: day, by: 1.7) {
                let from = RoomMotion.pose(at: start, floor: floor)
                let trip = RoomMotion.Trip(from: from, floor: floor)
                var previous = trip.pose(at: 0)
                XCTAssertLessThan(hypot(previous.x - from.x, previous.y - from.y), 32)
                var swats = 0
                for tick in 1...Int(trip.duration * 60) {
                    let pose = trip.pose(at: Double(tick) / 60)
                    XCTAssertLessThan(hypot(pose.x - previous.x, pose.y - previous.y), 32, "\(layout.items) from \(from.clip)")
                    if pose.clip == "swat" {
                        swats += 1
                        XCTAssertEqual(abs(pose.x - floor.toy), 34, accuracy: 0.001)
                    }
                    XCTAssertFalse(RoomMotion.moving.contains(trip.still(at: Double(tick) / 60).clip))
                    previous = pose
                }
                XCTAssertGreaterThan(swats, 0)
                let home = RoomMotion.pose(at: 0, floor: floor)
                XCTAssertEqual(previous.x, home.x, accuracy: 0.001)
                XCTAssertEqual(previous.y, home.y, accuracy: 0.001)
                XCTAssertEqual(previous.direction, home.direction)
            }
            for tick in 0..<Int(day * 4) {
                XCTAssertFalse(RoomMotion.moving.contains(RoomMotion.still(at: Double(tick) / 4, floor: floor).clip))
            }
            XCTAssertTrue(RoomMotion.inBox(RoomMotion.pose(at: RoomMotion.boxTime(floor), floor: floor), floor: floor))
        }
    }

    /// A color wash keeps the art's brightness: the wall keeps its contrast with the header's ink in either theme,
    /// and the two themes read as different hues.
    func testThemeWashKeepsContrastAndTellsThemesApart() {
        func luminance(_ c: (Double, Double, Double)) -> Double {
            func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2)
        }
        // SetLum from the color blend: the wash's hue and saturation at the wall's luminosity.
        func blend(_ base: (Double, Double, Double), _ wash: (Double, Double, Double), _ amount: Double)
            -> (Double, Double, Double) {
            func lum(_ c: (Double, Double, Double)) -> Double { 0.3 * c.0 + 0.59 * c.1 + 0.11 * c.2 }
            let d = lum(base) - lum(wash)
            var c = (wash.0 + d, wash.1 + d, wash.2 + d)
            let l = lum(c), n = min(c.0, c.1, c.2), x = max(c.0, c.1, c.2)
            if n < 0 { c = (l + (c.0 - l) * l / (l - n), l + (c.1 - l) * l / (l - n), l + (c.2 - l) * l / (l - n)) }
            if x > 1 { c = (l + (c.0 - l) * (1 - l) / (x - l), l + (c.1 - l) * (1 - l) / (x - l), l + (c.2 - l) * (1 - l) / (x - l)) }
            return (base.0 + (c.0 - base.0) * amount, base.1 + (c.1 - base.1) * amount, base.2 + (c.2 - base.2) * amount)
        }
        // The light wall behind the header in the art, and the header's ink.
        let wall = (0.93, 0.88, 0.80), ink = (0.16, 0.15, 0.14)
        let plain = (luminance(wall) + 0.05) / (luminance(ink) + 0.05)
        var washed: [(Double, Double, Double)] = []
        for theme in LoungeTheme.allCases {
            let w = theme.livingWash
            let color = blend(wall, (w.red, w.green, w.blue), 0.34)
            washed.append(color)
            let contrast = (luminance(color) + 0.05) / (luminance(ink) + 0.05)
            XCTAssertGreaterThan(contrast, 7, "\(theme)")
            XCTAssertEqual(contrast, plain, accuracy: plain * 0.08, "\(theme)")
        }
        // Terracotta warmer (more red than green), sage greener.
        XCTAssertGreaterThan(washed[0].0 - washed[0].1, washed[1].0 - washed[1].1 + 0.03)
    }

    func testInvitationFromEveryPoseReachesTheFloorBeforeWalking() {
        for layout in Self.layouts where layout.theme == .terracotta {
          let floor = RoomMotion.Floor(layout)
          for tick in 0..<Int(RoomMotion.duration(floor) * 13) {
            let start = RoomMotion.pose(at: Double(tick) / 13, floor: floor)
            var landed = false
            var crouched = false
            for step in 0...72 {
                let pose = RoomMotion.departure(from: start, progress: Double(step) / 72)
                if pose.clip == "land" { landed = true }
                if pose.clip == "spring" { crouched = true }
                if pose.clip == "leap" {
                    if start.clip == "leap" { XCTAssertGreaterThanOrEqual(pose.frame, start.frame) }
                    else { XCTAssertTrue(crouched) }
                }
                if pose.clip == "walk" {
                    XCTAssertEqual(pose.y, 664)
                    if start.y < 664 { XCTAssertTrue(landed) }
                }
                if step == 72 { XCTAssertTrue(pose.x < -64 || pose.x > 454) }
            }
          }
        }
    }

    func testAppearanceTravelsWithReadingsWithoutSharingDisk() throws {
        let m = Metrics(cpuPercent: 25, memoryUsed: 80, memoryTotal: 100, diskFree: 42)
        for dark in [nil, true, false] as [Bool?] {
            let poll = MacPoll(metrics: m.withoutDiskSpace(), receipt: nil, darkAppearance: dark)
            let decoded = try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(poll))
            XCTAssertEqual(decoded.darkAppearance, dark)
            XCTAssertNil(decoded.metrics.diskFree)
        }
    }

    func testEmptyFullAndUnavailableAreDistinct() {
        XCTAssertEqual(BowlReading(percent: 0)?.remaining, 1)
        XCTAssertEqual(BowlReading(percent: 100)?.remaining, 0)
        XCTAssertEqual(BowlReading(percent: 25.3)?.remaining, 0.75)
        XCTAssertEqual(BowlReading(percent: 80)?.remaining, 0.20)
        for value in [nil, -1, 101, .nan, .infinity] as [Double?] {
            XCTAssertNil(BowlReading(percent: value))
        }
    }

    func testSeoulSkyUsesAbsoluteTimeIncludingDaytimeMoonAndMoonset() {
        func sky(_ time: String) -> RoomSky {
            RoomSky(date: ISO8601DateFormatter().date(from: "2026-12-" + time + ":00+09:00")!)
        }
        let noon = sky("15T12:00")
        XCTAssertEqual(noon.sun.altitude, 28.9, accuracy: 0.6)
        XCTAssertEqual(noon.moon.altitude, 3.8, accuracy: 1)
        XCTAssertEqual(noon.illuminated, 0.298, accuracy: 0.01)
        XCTAssertLessThan(sky("15T23:30").moon.altitude, 0)
        XCTAssertEqual(sky("24T21:00").illuminated, 0.996, accuracy: 0.01)
        XCTAssertTrue(sky("17T20:00").towardSun.x > 0)
        XCTAssertTrue(sky("31T06:00").towardSun.x < 0)
    }
}
