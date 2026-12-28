import Foundation
import XCTest

#if DEBUG
/// Debug-only, isolated from the paired-phone session and all network traffic.
/// These grants are local test inputs. The reply's own roster never grants access.
@MainActor
final class CafeTests: XCTestCase {
    private let research = ["agentID": "actor-11", "assignmentID": "assignment-51", "role": "researcher"]
    private let review = ["agentID": "actor-12", "assignmentID": "assignment-52", "role": "reviewer"]

    private func plan(_ names: [String], offline: Bool) throws -> String {
        let bundle = Bundle(for: Self.self)
        let replies = try names.map { name in
            let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"))
            return try Data(contentsOf: url).base64EncodedString()
        }
        let sources: [String: Any] = [
            "case-21": ["revision": 2, "grants": [research, review], "researcher": "actor-11", "reviewer": "actor-12"],
            "case-22": ["revision": 1, "grants": [research, review]]
        ]
        let plan: [String: Any] = ["device": "mac-a", "reader": "phone", "stream": "cache", "since": 9,
                                   "now": 65, "expires": 300, "sources": sources, "replies": replies, "offline": offline]
        return String(decoding: try JSONSerialization.data(withJSONObject: plan), as: UTF8.self)
    }

    private func launch(_ names: [String], offline: Bool = false, reduced: Bool = false,
                        large: Bool = false, missing: Bool = false) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCafe", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName",
                               large ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        if reduced { app.launchArguments.append("-MacLoungeUITestCafeReduceMotion") }
        if !missing { app.launchEnvironment["MACLOUNGE_CAFE_TEST"] = try plan(names, offline: offline) }
        app.launch()
        XCTAssertTrue(app.staticTexts["cafe-test-host"].waitForExistence(timeout: 5))
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func tap(_ app: XCUIApplication, _ name: String) throws {
        let control = app.buttons[name]
        for _ in 0..<10 where !control.isHittable {
            if !control.waitForExistence(timeout: 0.3) || !control.isHittable { app.swipeUp() }
        }
        XCTAssertTrue(control.isHittable, name)
        XCTAssertGreaterThanOrEqual(control.frame.height, 44, name)
        control.tap()
    }

    func testNoGrantNoSnapshotAndRevocationHideEntry() throws {
        for (names, absent) in [([], true), ([], false), (["cache-a-full", "cache-revoked"], false)] {
            let app = try launch(names, missing: absent)
            XCTAssertFalse(app.buttons["cafe-open"].waitForExistence(timeout: 1))
            XCTAssertFalse(app.buttons["cafe-review"].exists)
            app.terminate()
        }
    }

    func testSelectPanFindAndReturn() throws {
        let app = try launch(["cache-a-full"])
        try tap(app, "cafe-open")
        let member = app.buttons["cafe-animal-actor-11"]
        XCTAssertTrue(member.waitForExistence(timeout: 4))
        capture(app, "Two public team members")
        try tap(app, "cafe-animal-actor-11")
        XCTAssertTrue(app.buttons["cafe-marker"].exists)
        capture(app, "Researcher selected")
        try tap(app, "cafe-evidence")
        XCTAssertTrue(app.staticTexts["Asked for a review"].waitForExistence(timeout: 3))
        capture(app, "Request with linked read and reply")
        XCTAssertFalse(app.buttons["cafe-review"].exists)
        try tap(app, "cafe-related-3")
        XCTAssertTrue(app.staticTexts["Recorded an opinion"].waitForExistence(timeout: 3))
        try tap(app, "cafe-back")
        try tap(app, "cafe-clear")
        let scene = app.scrollViews["cafe-pan"]
        scene.swipeLeft()
        try tap(app, "cafe-roster")
        try tap(app, "cafe-find-actor-12")
        XCTAssertTrue(app.buttons["cafe-marker"].waitForExistence(timeout: 3))
        try tap(app, "cafe-evidence")
        XCTAssertTrue(app.staticTexts["Replied to the review request"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Read #6"].exists)
        capture(app, "Reviewer cited the read")
        try tap(app, "cafe-back")
        try tap(app, "cafe-back")
        XCTAssertTrue(app.buttons["cafe-open"].waitForExistence(timeout: 3))
        capture(app, "Return to test host")
        XCTAssertFalse(app.buttons["cafe-marker"].exists)
    }

    func testTheSamePositionsInTextWithLargeTypeAndReducedMotion() throws {
        for (large, reduced) in [(false, false), (true, false), (false, true), (true, true)] {
            let app = try launch(["cache-a-full", "cache-b-delta", "cache-empty-delta"], reduced: reduced, large: large)
            try tap(app, "cafe-open")
            if !large && !reduced { try tap(app, "cafe-mode") }
            XCTAssertTrue(app.scrollViews["cafe-history"].waitForExistence(timeout: 3))
            XCTAssertFalse(app.scrollViews["cafe-pan"].exists)
            capture(app, "Activity large \(large) reduced \(reduced)")
            try tap(app, "cafe-event-11")
            XCTAssertTrue(app.staticTexts["Candidate is still in use"].waitForExistence(timeout: 3))
            XCTAssertTrue(app.staticTexts["2030-01-01 00:00:32 UTC"].exists)
            XCTAssertFalse(app.buttons["cafe-review"].exists)
            try tap(app, "cafe-back")
            XCTAssertTrue(app.buttons["cafe-event-11"].waitForExistence(timeout: 3))
            try tap(app, "cafe-back")
            XCTAssertTrue(app.buttons["cafe-open"].exists)
            app.terminate()
        }
    }

    func testOfflineEvidenceHasNoAnimalsOrDecision() throws {
        let app = try launch(["cache-a-and-b-full"], offline: true)
        try tap(app, "cafe-open")
        XCTAssertTrue(app.staticTexts["cafe-offline"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["cafe-roster"].exists)
        XCTAssertFalse(app.scrollViews["cafe-pan"].exists)
        capture(app, "Offline last activity")
        try tap(app, "cafe-event-1")
        XCTAssertTrue(app.staticTexts["cafe-offline"].exists)
        XCTAssertFalse(app.buttons["cafe-review"].exists)
    }
}
#endif
