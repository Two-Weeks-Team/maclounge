import Foundation
@testable import MacLoungeHost
import MacLoungeKit
import XCTest

@MainActor
final class KeepAwakeControllerTests: XCTestCase {
    private final class FakeHold: KeepAwakeHold {
        let pid: Int32 = 1
        var onExit: (@Sendable (Int32) -> Void)?
        var ended = false
        func end() { ended = true }
    }

    private var starts: [Int?] = []
    private var holds: [FakeHold] = []

    private var battery = false

    private func controller() -> KeepAwakeController {
        KeepAwakeController(start: { seconds in
            self.starts.append(seconds)
            let hold = FakeHold()
            self.holds.append(hold)
            return hold
        }, onBattery: { self.battery })
    }

    func testAgreeingOnBatteryStartsNothingUnlessChosen() {
        battery = true
        let keep = controller()
        keep.send(.choose(.untilStopped))
        keep.send(.agree)
        XCTAssertTrue(starts.isEmpty, "The power source is read before the first hold.")
        XCTAssertEqual(keep.status, "Keep Awake paused: on battery power")
        keep.send(.choose(.untilStopped, onBatteryToo: true))
        keep.send(.agree)
        XCTAssertEqual(starts.count, 1)
    }

    func testTaskHoldFollowsOnlyThePickedTask() {
        let keep = controller()
        keep.update(tasks: ["agent:1": .running, "lounge:a": .running], onBattery: false)
        XCTAssertTrue(starts.isEmpty, "Nothing runs before the user agrees.")
        keep.send(.choose(.task("agent:1")))
        keep.send(.agree)
        XCTAssertEqual(starts, [nil])
        keep.update(tasks: ["agent:1": .paused, "lounge:a": .running], onBattery: false)
        XCTAssertTrue(holds[0].ended, "Waiting for approval releases the hold.")
        keep.update(tasks: ["agent:1": .running], onBattery: false)
        XCTAssertEqual(starts.count, 2, "Resuming the same task takes it again.")
        keep.update(tasks: [:], onBattery: false)
        keep.update(tasks: ["agent:2": .running], onBattery: false)
        XCTAssertTrue(holds[1].ended)
        XCTAssertEqual(starts.count, 2, "A later task does not inherit the agreement.")
        XCTAssertNil(keep.status)
    }

    func testTimedHoldPassesItsSecondsAndEndsWhenTheSystemEndsIt() async {
        let keep = controller()
        let now = Date()
        keep.send(.choose(.timed, until: now + 1800), now: now)
        keep.send(.agree, now: now)
        XCTAssertEqual(starts, [1800])
        // The request ending by itself well before its time is a failure, not success.
        holds[0].onExit?(1)
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(keep.hold)
        XCTAssertEqual(keep.state.failure, "caffeinate stopped early (status 1)")
        keep.update(tasks: [:], onBattery: false)
        XCTAssertEqual(starts.count, 1, "A failed hold is not retried until the user chooses again.")
    }

    func testBatteryPausesUnlessChosen() {
        let keep = controller()
        keep.send(.choose(.untilStopped))
        keep.send(.agree)
        XCTAssertEqual(starts.count, 1)
        battery = true
        keep.update(tasks: [:])
        XCTAssertTrue(holds[0].ended)
        XCTAssertEqual(keep.status, "Keep Awake paused: on battery power")
        battery = false
        keep.update(tasks: [:])
        XCTAssertEqual(starts.count, 2)
        keep.send(.stop)
        XCTAssertTrue(holds[1].ended)
    }

    /// Runs the real caffeinate for a few seconds and reads `pmset -g assertions`: only the lounge's own request
    /// appears and goes, and another process's request is left as it was. System processes start and end their own
    /// requests at any moment, so the other request is one this test holds itself.
    func testRealRequestIsOnlyTheLoungesOwn() async throws {
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        other.arguments = ["-i", "-t", "30"]
        try other.run()
        defer { other.terminate() }
        try await Task.sleep(for: .milliseconds(300))
        let keep = KeepAwakeController()
        keep.send(.choose(.timed, until: Date() + 30))
        keep.send(.agree)
        let pid = try XCTUnwrap(keep.hold?.pid)
        try await Task.sleep(for: .milliseconds(500))
        let during = try Self.assertions()
        XCTAssertTrue(during.contains { $0.pid == pid && $0.type == "PreventUserIdleSystemSleep" }, "\(during)")
        keep.send(.stop)
        try await Task.sleep(for: .milliseconds(500))
        let after = try Self.assertions()
        XCTAssertFalse(after.contains { $0.pid == pid })
        XCTAssertTrue(after.contains { $0.pid == other.processIdentifier }, "Other requests stay. \(after)")
    }

    private struct Assertion: Hashable { let pid: Int32; let name: String; let type: String }

    private static func assertions() throws -> [Assertion] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "assertions"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        let line = try Regex(#"pid (\d+)\(([^)]*)\): \[[^\]]*\] \S+ (\w+)"#)
        return text.split(separator: "\n").compactMap { row in
            guard let m = try? line.firstMatch(in: String(row)), let pid = Int32(m.output[1].substring ?? "") else { return nil }
            return Assertion(pid: pid, name: String(m.output[2].substring ?? ""), type: String(m.output[3].substring ?? ""))
        }
    }

    func testTheCatOffersOnceForALongTaskAndYesHoldsOnlyThatTask() {
        let keep = controller()
        keep.update(tasks: ["lounge:a": .running], estimates: ["lounge:a": 40 * 60], onBattery: false)
        XCTAssertEqual(keep.offer.text, "This task may take about 40 minutes. Keep your Mac awake while it runs?")
        XCTAssertTrue(starts.isEmpty, "An offer starts nothing.")
        keep.acceptOffer()
        XCTAssertNil(keep.offer.open)
        XCTAssertEqual(keep.state.mode, .task("lounge:a"))
        XCTAssertEqual(starts, [nil])
        keep.update(tasks: [:], onBattery: false)
        XCTAssertTrue(holds[0].ended, "The hold ends with the task.")
        XCTAssertNil(keep.offer.open)
    }

    func testNoClosesTheOfferForGoodAndAnEndedTaskTakesItsOfferAway() {
        let keep = controller()
        keep.update(tasks: ["lounge:a": .running], estimates: ["lounge:a": 30 * 60], onBattery: false)
        keep.declineOffer()
        keep.update(tasks: ["lounge:a": .running], estimates: ["lounge:a": 30 * 60], onBattery: false)
        XCTAssertNil(keep.offer.open, "Not asked again after no.")
        keep.update(tasks: ["lounge:b": .running], estimates: ["lounge:b": 30 * 60], onBattery: false)
        XCTAssertNotNil(keep.offer.open)
        keep.update(tasks: [:], onBattery: false)
        XCTAssertNil(keep.offer.open, "The task ended before the user answered.")
        keep.update(tasks: ["lounge:c": .running], onBattery: false)
        XCTAssertNil(keep.offer.open, "No estimate, no offer.")
        XCTAssertTrue(starts.isEmpty)
    }
}
