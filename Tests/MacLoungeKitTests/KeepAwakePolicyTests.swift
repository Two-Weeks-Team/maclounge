import Foundation
@testable import MacLoungeKit
import XCTest

final class KeepAwakePolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func run(_ events: [KeepAwakeEvent], from state: KeepAwakeState = KeepAwakeState()) -> KeepAwakeState {
        events.reduce(state, KeepAwakePolicy.reduce)
    }

    func testOffByDefaultAndNothingWithoutAgreement() {
        let fresh = KeepAwakeState()
        XCTAssertEqual(fresh.mode, .off)
        XCTAssertNil(KeepAwakePolicy.status(fresh, at: now))
        XCTAssertFalse(KeepAwakePolicy.holds(run([.tasks(["agent:1": .running])]), at: now))
        let chosen = run([.choose(.untilStopped)])
        XCTAssertFalse(KeepAwakePolicy.holds(chosen, at: now))
        XCTAssertEqual(KeepAwakePolicy.status(chosen, at: now), "Keep Awake is waiting for your OK")
        XCTAssertTrue(KeepAwakePolicy.holds(run([.agree], from: chosen), at: now))
        // Changing the choice asks again.
        XCTAssertFalse(KeepAwakePolicy.holds(run([.agree, .choose(.timed, until: now + 600)], from: chosen), at: now))
    }

    func testTaskHoldCoversOnlyThePickedTask() {
        var state = run([.tasks(["agent:1": .running, "lounge:a": .running]), .choose(.task("agent:1")), .agree])
        XCTAssertTrue(KeepAwakePolicy.holds(state, at: now))
        // The other task ending changes nothing.
        state = KeepAwakePolicy.reduce(state, .tasks(["agent:1": .running]))
        XCTAssertTrue(KeepAwakePolicy.holds(state, at: now))
        // Waiting for approval or a reply releases; resuming takes it again for the same task.
        state = KeepAwakePolicy.reduce(state, .tasks(["agent:1": .paused]))
        XCTAssertFalse(KeepAwakePolicy.holds(state, at: now))
        XCTAssertEqual(KeepAwakePolicy.status(state, at: now), "Keep Awake paused while the task waits")
        state = KeepAwakePolicy.reduce(state, .tasks(["agent:1": .running]))
        XCTAssertTrue(KeepAwakePolicy.holds(state, at: now))
        // When it ends the choice ends, and the next, unrelated task does not inherit the agreement.
        state = run([.tasks([:]), .tasks(["agent:2": .running])], from: state)
        XCTAssertEqual(state.mode, .off)
        XCTAssertFalse(KeepAwakePolicy.holds(state, at: now))
        // A task that is not running cannot be agreed to.
        XCTAssertFalse(run([.choose(.task("agent:9")), .agree]).agreed)
    }

    func testTimedHoldEndsOnTheClockEvenWithoutATick() {
        for duration in KeepAwakePolicy.durations + [45 * 60] {
            let end = now + duration
            let state = run([.choose(.timed, until: end), .agree])
            XCTAssertTrue(KeepAwakePolicy.holds(state, at: now))
            XCTAssertEqual(KeepAwakePolicy.secondsLeft(state, at: now), Int(duration))
            // The link loop may be stuck waiting on the phone; the hold still ends at its time.
            XCTAssertTrue(KeepAwakePolicy.holds(state, at: end - 1))
            XCTAssertFalse(KeepAwakePolicy.holds(state, at: end))
            let expired = KeepAwakePolicy.reduce(state, .tick(end))
            XCTAssertEqual(expired.mode, .off, "An expired hold does not come back.")
            XCTAssertFalse(KeepAwakePolicy.holds(KeepAwakePolicy.reduce(expired, .agree), at: end))
        }
        XCTAssertFalse(run([.choose(.timed), .agree]).agreed, "A timed hold needs its end.")
    }

    func testBatteryIsASeparateChoice() {
        let plugged = run([.choose(.untilStopped), .agree])
        let battery = KeepAwakePolicy.reduce(plugged, .power(onBattery: true))
        XCTAssertFalse(KeepAwakePolicy.holds(battery, at: now))
        XCTAssertEqual(KeepAwakePolicy.status(battery, at: now), "Keep Awake paused: on battery power")
        XCTAssertTrue(KeepAwakePolicy.holds(KeepAwakePolicy.reduce(battery, .power(onBattery: false)), at: now))
        let allowed = run([.power(onBattery: true), .choose(.untilStopped, onBatteryToo: true), .agree])
        XCTAssertTrue(KeepAwakePolicy.holds(allowed, at: now))
    }

    func testStopQuitAndFailureRelease() {
        let held = run([.choose(.untilStopped), .agree])
        XCTAssertFalse(KeepAwakePolicy.holds(run([.stop], from: held), at: now))
        XCTAssertEqual(run([.quit], from: held), KeepAwakeState(), "Nothing carries over to the next launch.")
        XCTAssertNil(run([.quit], from: held).id)
        let failed = run([.failed("caffeinate stopped early")], from: held)
        XCTAssertFalse(KeepAwakePolicy.holds(failed, at: now))
        XCTAssertEqual(KeepAwakePolicy.status(failed, at: now), "Keep Awake failed: caffeinate stopped early")
        XCTAssertFalse(KeepAwakePolicy.holds(run([.tick(now), .agree], from: failed), at: now), "Not retried on its own.")
        XCTAssertTrue(KeepAwakePolicy.holds(run([.choose(.untilStopped), .agree], from: failed), at: now))
    }

    func testAStopFromThePhoneEndsOnlyTheChoiceItNames() throws {
        let first = run([.choose(.untilStopped), .agree])
        let a = try XCTUnwrap(first.id)
        XCTAssertEqual(KeepAwakePolicy.phoneStatus(first, at: now)?.id, a)
        // The phone's stop for A was lost; A ended on the Mac and the user agreed to B before it arrived.
        var second = run([.stop, .choose(.timed, until: now + 1800), .agree], from: first)
        let b = try XCTUnwrap(second.id)
        XCTAssertNotEqual(a, b)
        second = KeepAwakePolicy.reduce(second, .stopChoice(a))
        XCTAssertTrue(KeepAwakePolicy.holds(second, at: now), "A late stop for A leaves B alone.")
        // A stop the phone sends for B ends B.
        second = KeepAwakePolicy.reduce(second, .stopChoice(b))
        XCTAssertFalse(KeepAwakePolicy.holds(second, at: now))
        XCTAssertNil(KeepAwakePolicy.phoneStatus(second, at: now))
    }

    func testStatusAndStopTravelBetweenMacAndPhone() throws {
        let metrics = Metrics(cpuPercent: 1, memoryUsed: 1, memoryTotal: 2, diskFree: 1, memoryPressure: .normal, diskTotal: 2)
        let line = KeepAwakeStatus(id: UUID(), text: "Mac stays awake until this task ends")
        let poll = MacPoll(metrics: metrics, receipt: nil, keepAwake: line)
        let decoded = try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(poll))
        XCTAssertEqual(decoded.keepAwake, line)
        let stop = UUID()
        let status = try JSONDecoder().decode(PhoneStatus.self, from: JSONEncoder().encode(PhoneStatus(action: nil, keepAwakeStop: stop)))
        XCTAssertEqual(status.keepAwakeStop, stop)
        // Apps from before Keep Awake send neither field.
        let older = try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil)))
        XCTAssertNil(older.keepAwake)
        XCTAssertNil(try JSONDecoder().decode(PhoneStatus.self, from: Data("{}".utf8)).keepAwakeStop)
    }

    /// The bridge frames from replaying the customer and internal scenes, then approving A and rejecting B.
    func testLoungeTasksFollowTheLedgerEvenWhenALinkUpdateIsMissed() {
        var lounge = LoungeTasks()
        var state = KeepAwakeState()
        lounge.catState("work", event: "A")
        state = KeepAwakePolicy.reduce(state, .tasks(lounge.tasks))
        state = run([.choose(.task("lounge:A")), .agree], from: state)
        XCTAssertTrue(KeepAwakePolicy.holds(state, at: now))
        // A starts waiting and B starts before the Mac's next update reads them.
        lounge.catState("wait", event: "A")
        lounge.catState("work", event: "B")
        state = KeepAwakePolicy.reduce(state, .tasks(lounge.tasks))
        XCTAssertEqual(state.mode, .task("lounge:A"), "Waiting keeps A's choice.")
        XCTAssertFalse(KeepAwakePolicy.holds(state, at: now), "B does not take A's agreement.")
        lounge.catState("wait", event: "B")
        // Approving A runs its action: the hold comes back for A alone.
        lounge.catState("work", event: "A")
        lounge.catState("sleep", event: "B")
        state = KeepAwakePolicy.reduce(state, .tasks(lounge.tasks))
        XCTAssertTrue(KeepAwakePolicy.holds(state, at: now))
        XCTAssertEqual(lounge.tasks, ["lounge:A": .running])
        // A cat state with no event (a focus summary or a flow proposal) names no task.
        lounge.catState("bring", event: nil)
        XCTAssertEqual(lounge.tasks, ["lounge:A": .running])
        lounge.catState("sleep", event: "A")
        state = KeepAwakePolicy.reduce(state, .tasks(lounge.tasks))
        XCTAssertEqual(state.mode, .off, "The settled receipt ends A, and the choice with it.")
    }

    func testLoungeTasksReadAsTheirSubjectAndStartTime() {
        var lounge = LoungeTasks()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let nine = Date(timeIntervalSince1970: 1_797_206_400) // 09:00 KST
        lounge.catState("work", event: "A", title: "고객 제안 회의", at: nine)
        lounge.catState("work", event: "B", title: "고객 제안 회의", at: nine + 300)
        lounge.catState("wait", event: "A", title: nil, at: nine + 600)
        XCTAssertEqual(lounge.title("lounge:A", calendar: calendar), "고객 제안 회의 · since 09:00")
        XCTAssertEqual(lounge.title("lounge:B", calendar: calendar), "고객 제안 회의 · since 09:05")
        // Same subject in the same minute: numbered by start order, and only while both are there.
        lounge.catState("work", event: "C", title: "고객 제안 회의", at: nine + 5)
        XCTAssertEqual(lounge.title("lounge:A", calendar: calendar), "고객 제안 회의 · since 09:00 (1)")
        XCTAssertEqual(lounge.title("lounge:C", calendar: calendar), "고객 제안 회의 · since 09:00 (2)")
        lounge.catState("sleep", event: "A")
        XCTAssertNil(lounge.title("lounge:A", calendar: calendar))
        XCTAssertEqual(lounge.title("lounge:C", calendar: calendar), "고객 제안 회의 · since 09:00")
    }

    func testTheCatOffersOnceOnlyForALongTaskWithAnEstimateWhileKeepAwakeIsOff() {
        var offer = KeepAwakeOffer()
        XCTAssertFalse(offer.consider(key: "lounge:a", estimate: nil, mode: .off), "no estimate, no offer")
        XCTAssertFalse(offer.consider(key: "lounge:a", estimate: 5 * 60, mode: .off), "short task")
        XCTAssertFalse(offer.consider(key: "lounge:a", estimate: 40 * 60, mode: .untilStopped), "already on")
        XCTAssertTrue(offer.consider(key: "lounge:a", estimate: 40 * 60, mode: .off))
        XCTAssertEqual(offer.text, "This task may take about 40 minutes. Keep your Mac awake while it runs?")
        XCTAssertFalse(offer.consider(key: "lounge:b", estimate: 60 * 60, mode: .off), "one offer at a time")
        offer.close("lounge:a")
        for _ in 0..<100 { XCTAssertFalse(offer.consider(key: "lounge:a", estimate: 40 * 60, mode: .off)) }
        XCTAssertNil(offer.text, "a task is offered once")
        XCTAssertTrue(offer.consider(key: "lounge:b", estimate: 60 * 60, mode: .off))
    }

    func testATaskKeepsTheHostsEstimateOnlyWhileItRuns() {
        var tasks = LoungeTasks()
        tasks.catState("work", event: "e1", title: "시안 회신", estimateMinutes: 40)
        tasks.catState("work", event: "e2", title: "짧은 일")
        XCTAssertEqual(tasks.estimates, [LoungeTasks.key("e1"): 2400])
        tasks.catState("wait", event: "e1")
        XCTAssertEqual(tasks.estimates[LoungeTasks.key("e1")], 2400, "a pause keeps it")
        tasks.catState("sleep", event: "e1")
        XCTAssertTrue(tasks.estimates.isEmpty)
    }

    func testTheOfferNamesItsTaskWhenAskedTo() {
        var offer = KeepAwakeOffer()
        XCTAssertTrue(offer.consider(key: "lounge:a", estimate: 40 * 60, mode: .off))
        XCTAssertEqual(
            offer.text(title: "시안 회신 · since 14:03"),
            "“시안 회신 · since 14:03” may take about 40 minutes. Keep your Mac awake while it runs?")
    }
}
