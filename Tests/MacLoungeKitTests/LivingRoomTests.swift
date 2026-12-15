import Foundation
import XCTest
@testable import MacLoungeKit

final class LivingRoomTests: XCTestCase {
    func testTourKeepsFeetPlantedAndClosesWithoutTeleporting() {
        var previous = RoomMotion.pose(at: 0)
        var clips = Set<String>()
        for tick in 1...Int(RoomMotion.duration * 60 + 1) {
            let pose = RoomMotion.pose(at: Double(tick) / 60)
            clips.insert(pose.clip)
            XCTAssertTrue((64...326).contains(pose.x))
            XCTAssertLessThan(hypot(pose.x - previous.x, pose.y - previous.y), 32)
            if pose.clip == "walk", previous.clip == "walk" {
                XCTAssertEqual(pose.y, previous.y)
                XCTAssertEqual(abs(pose.x - previous.x), 40.96 / 0.61 / 60, accuracy: 0.001)
            }
            previous = pose
        }
        XCTAssertTrue(clips.isSuperset(of: ["eat", "sip", "gaze", "walk", "leap", "sleep", "pivot"]))
        XCTAssertEqual(previous.x, 93)
        XCTAssertEqual(previous.y, 664)
    }

    func testInvitationFromEveryPoseReachesTheFloorBeforeWalking() {
        for tick in 0..<Int(RoomMotion.duration * 26) {
            let start = RoomMotion.pose(at: Double(tick) / 26)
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
