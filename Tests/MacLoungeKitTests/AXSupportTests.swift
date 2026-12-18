import MacLoungeKit
import XCTest

final class AXSupportTests: XCTestCase {
  func testAllowedAppsAreReadInOrderKnownOrNot() {
    let profile = "# 목표\n- 답장\n# 허용 앱\n- Safari, Mail\n- Figma\n- Safari\n# 금지\n- Slack"
    XCTAssertEqual(AXSupport.allowed(profile: profile), ["Safari", "Mail", "Figma"])
    XCTAssertEqual(AXSupport.allowed(profile: "# 목표\n- 없음"), [])
  }

  func testEachAppSaysHowItIsReadOrWhyNot() {
    let notified = AXSupport.status(name: "Safari", running: true, probe: .init(notifies: true, window: true))
    XCTAssertEqual(notified.summary, "Listening for window changes")
    XCTAssertEqual(notified.reason, "")
    let sampled = AXSupport.status(name: "Xcode", running: true, probe: .init(notifies: false, window: true))
    XCTAssertEqual(AXSupport.reach(.init(notifies: false, window: true)), .sampling)
    XCTAssertTrue(sampled.summary.contains("2 seconds"))
    XCTAssertFalse(sampled.reason.isEmpty)
    let chrome = AXSupport.status(name: "Google Chrome", running: true, probe: .init(notifies: true, window: false))
    XCTAssertEqual(chrome.summary, "Unavailable")
    XCTAssertTrue(chrome.reason.contains("browser"))
    XCTAssertTrue(AXSupport.status(name: "Mail", running: false, probe: nil).reason.contains("not running"))
    XCTAssertTrue(AXSupport.status(name: "Figma", running: true, probe: nil).reason.contains("Unknown app"))
  }

  func testLockAndSecureInputPauseReadingAndARevokedPermissionStaysOff() {
    var watch = AXSupport.Watch()
    var reads = 0
    func tick(trusted: Bool = true, locked: Bool = false, secure: Bool = false) {
      watch.check(trusted: trusted, locked: locked, secureInput: secure)
      if watch.reads { reads += 1 }
    }
    tick()
    tick(locked: true)
    XCTAssertEqual(watch.reason, AXSupport.Stop.locked.reason)
    tick(secure: true)
    XCTAssertEqual(watch.reason, AXSupport.Stop.secureInput.reason)
    tick()
    XCTAssertEqual(reads, 2)
    tick(trusted: false)
    // The permission comes back on its own: nothing is read until the user turns collection on again.
    for _ in 0..<100 { tick() }
    XCTAssertEqual(reads, 2, "no read after the permission was revoked")
    XCTAssertEqual(watch.reason, AXSupport.Stop.revoked.reason)
    watch = AXSupport.Watch()
    tick()
    XCTAssertEqual(reads, 3)
  }

  func testBlockedTimeAndLongGapsAreNeverCountedAsReading() {
    let t0 = Date(timeIntervalSince1970: 10_000)
    var clock = AXSupport.Clock(now: t0)
    var counted = 0
    var now = t0
    func step(_ seconds: Double, reads: Bool = true) {
      now.addTimeInterval(seconds)
      counted += clock.tick(now, reads: reads)
    }
    step(2)
    XCTAssertEqual(counted, 2)
    step(32, reads: false)  // Locked for 32 seconds.
    step(0.01)  // The sample right after unlock.
    step(60, reads: false)  // Secure input for a minute.
    step(0.01)
    XCTAssertEqual(counted, 2, "locked and secure time count nothing")
    step(2)
    XCTAssertEqual(counted, 4)
    step(40)  // The Mac slept between samples.
    XCTAssertEqual(counted, 4)

    // Starting while locked counts nothing until two seconds after unlock.
    var locked = AXSupport.Clock(now: t0)
    XCTAssertEqual(locked.tick(t0.addingTimeInterval(30), reads: false), 0)
    XCTAssertEqual(locked.tick(t0.addingTimeInterval(30.01), reads: true), 0)
    XCTAssertEqual(locked.tick(t0.addingTimeInterval(32.01), reads: true), 2)
  }

  func testTheFirstSampleAfterABlockCountsNothingEvenOnTheRegularTimer() {
    let t0 = Date(timeIntervalSince1970: 10_000)
    var clock = AXSupport.Clock(now: t0)
    XCTAssertEqual(clock.tick(t0.addingTimeInterval(2), reads: true), 2)
    // Locked at the next sample, still locked for 1.99 seconds, then the regular 2-second sample just after unlock.
    XCTAssertEqual(clock.tick(t0.addingTimeInterval(4), reads: false), 0)
    XCTAssertEqual(clock.tick(t0.addingTimeInterval(6), reads: true), 0)
    XCTAssertEqual(clock.tick(t0.addingTimeInterval(8), reads: true), 2)
    // The same for a block noted between samples.
    clock.block(t0.addingTimeInterval(9))
    XCTAssertEqual(clock.tick(t0.addingTimeInterval(10), reads: true), 0)
    XCTAssertEqual(clock.tick(t0.addingTimeInterval(12), reads: true), 2)
    // Reading that starts again after a block (collection turned back on) counts from then.
    clock.block(t0.addingTimeInterval(13))
    clock.reset(t0.addingTimeInterval(20))
    XCTAssertEqual(clock.tick(t0.addingTimeInterval(22), reads: true), 2)
  }
}
