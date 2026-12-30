import Foundation
import XCTest

#if DEBUG
/// Debug-only, isolated from the paired-phone session and all network traffic.
/// These grants are local test inputs. The reply's own roster never grants access.
@MainActor
final class CafeTests: XCTestCase {
    nonisolated private static let research = ["agentID": "actor-11", "assignmentID": "assignment-51", "role": "researcher"]
    nonisolated private static let review = ["agentID": "actor-12", "assignmentID": "assignment-52", "role": "reviewer"]

    nonisolated static func plan(_ names: [String], offline: Bool, layout: Bool) throws -> String {
        let bundle = Bundle(for: Self.self)
        var replies = try names.map { name in
            let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"))
            return try Data(contentsOf: url).base64EncodedString()
        }
        var sources: [String: Any] = [
            "case-21": ["revision": 2, "grants": [research, review], "researcher": "actor-11", "reviewer": "actor-12"],
            "case-22": ["revision": 1, "grants": [research, review]]
        ]
        if layout {
            // Layout only. Eight public readings in a sequence of ten, no extra JSON resource.
            let data = try XCTUnwrap(Data(base64Encoded: replies[0]))
            var page = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let sample = try XCTUnwrap((page["events"] as? [[String: Any]])?.first)
            var grants = [[String: String]](), agents = [[String: Any]](), events = [[String: Any]]()
            for n in 1...10 {
                let id = "actor-\(10 + n)", assignment = "assignment-\(50 + n)"
                let point: [String: Any] = ["device_id": "mac-a", "stream": "cache", "seq": n]
                var event = sample
                event["agent_id"] = id
                event["seq"] = n
                event["ref"] = point
                events.append(event)
                grants.append(["agentID": id, "assignmentID": assignment, "role": "researcher"])
                // The independent scope covers ten. Only eight have a public roster reference.
                guard n <= 8 else { continue }
                agents.append(["agent_id": id, "assignment_id": assignment, "roles": ["researcher"], "evidence": [point]])
            }
            page["agents"] = agents
            page["events"] = events
            page["seq"] = 10
            page["redacted"] = [Int]()
            page["measured_at"] = sample["measured_at"]
            replies = [try JSONSerialization.data(withJSONObject: page).base64EncodedString()]
            sources = ["case-21": ["revision": 2, "grants": grants]]
        }
        let plan: [String: Any] = ["device": "mac-a", "reader": "phone", "stream": "cache", "since": 9,
                                   "now": 65, "expires": 300, "sources": sources, "replies": replies, "offline": offline]
        return String(decoding: try JSONSerialization.data(withJSONObject: plan), as: UTF8.self)
    }

    private func launch(_ names: [String], offline: Bool = false, reduced: Bool = false,
                        large: Bool = false, missing: Bool = false,
                        layout: Bool = false, update: String? = nil, floorSeconds: Double? = nil) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCafe", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName",
                               large ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        if let floorSeconds { app.launchEnvironment["MACLOUNGE_CAFE_FLOOR_SECONDS"] = String(floorSeconds) }
        if reduced { app.launchArguments.append("-MacLoungeUITestCafeReduceMotion") }
        if !missing { app.launchEnvironment["MACLOUNGE_CAFE_TEST"] = try Self.plan(names, offline: offline, layout: layout) }
        if let update {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: update, withExtension: "json"))
            app.launchEnvironment["MACLOUNGE_CAFE_UPDATE"] = try Data(contentsOf: url).base64EncodedString()
        }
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

    func testSelectedReviewLeadsWithTheActionAtBothSizes() throws {
        for large in [false, true] {
            let app = try launch(["cache-a-full"], reduced: large, large: large)
            try tap(app, "cafe-open")
            if !large { try tap(app, "cafe-mode") }
            try tap(app, "cafe-event-7")
            XCTAssertTrue(app.scrollViews["cafe-detail"].waitForExistence(timeout: 3))
            capture(app, large ? "Reply maximum" : "Reply normal")
            let heading = app.staticTexts["cafe-heading"]
            if !heading.exists { XCTFail("Missing evidence heading"); app.terminate(); continue }
            XCTAssertEqual(heading.label, "Reviewer · Replied to the review request · actor-12 · #7")
            XCTAssertTrue(app.frame.contains(heading.frame))
            XCTAssertLessThan(heading.frame.maxY, app.staticTexts["Recorded review · mac-a · actor-12"].frame.minY)
            try tap(app, "cafe-related-6")
            XCTAssertEqual(heading.label, "Reviewer · Read the opinion · actor-12 · #6")
            XCTAssertTrue(app.frame.contains(heading.frame))
            capture(app, large ? "Read maximum" : "Read normal")
            try tap(app, "cafe-related-5")
            XCTAssertEqual(heading.label, "Researcher · Asked for a review · actor-11 · #5")
            XCTAssertTrue(app.frame.contains(heading.frame))
            capture(app, large ? "Request maximum" : "Request normal")
            app.terminate()
        }
    }

    func testRosterFindsTheEighthMemberAndShowsOnlyPublicPositions() throws {
        let app = try launch(["cache-a-full"], layout: true)
        try tap(app, "cafe-open")
        let roster = app.buttons["cafe-roster"]
        let count = NSPredicate(format: "value ENDSWITH %@", "on screen, 8 total")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: count, object: roster)],
                                      timeout: 6), .completed)
        XCTAssertEqual(roster.label, "Find a team member")
        capture(app, "Layout only - eight members")
        try tap(app, "cafe-roster")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cafe-find-'")).count, 8)
        XCTAssertFalse(app.buttons["cafe-find-actor-19"].exists)
        capture(app, "Eight member roster")
        try tap(app, "cafe-find-actor-18")
        XCTAssertTrue(app.buttons["cafe-marker"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["cafe-marker"].label, "Show evidence for actor-18")
        capture(app, "Last team member selected")
        try tap(app, "cafe-evidence")
        XCTAssertTrue(app.staticTexts["actor-18"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["cafe-review"].exists)
        capture(app, "Only reading eight")
        try tap(app, "cafe-back")
        try tap(app, "cafe-mode")
        XCTAssertTrue(app.buttons["cafe-event-8"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["cafe-event-9"].exists)
        XCTAssertFalse(app.buttons["cafe-event-10"].exists)
    }

    func testLaterPublicationClearsOpenEvidenceAndRevocationClosesTheCafe() throws {
        for change in ["cache-source-replaced", "cache-revoked"] {
            let app = try launch(["cache-a-full"], reduced: true, update: change)
            try tap(app, "cafe-open")
            let event = app.buttons["cafe-event-5"]
            XCTAssertTrue(event.waitForExistence(timeout: 3))
            XCTAssertTrue(event.label.contains("Asked for a review"))
            let actions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cafe-event-'"))
            let order = actions.allElementsBoundByAccessibilityElement.map(\.identifier)
            XCTAssertEqual(order, [1, 2, 3, 5, 6, 7].map { "cafe-event-\($0)" })
            try tap(app, "cafe-event-5")
            XCTAssertTrue(app.staticTexts["Asked for a review"].waitForExistence(timeout: 3))
            try tap(app, "cafe-test-update")
            XCTAssertTrue(app.scrollViews["cafe-detail"].waitForNonExistence(timeout: 3))
            XCTAssertFalse(app.staticTexts["Asked for a review"].exists)
            XCTAssertFalse(app.buttons["cafe-evidence"].exists)
            XCTAssertFalse(app.buttons["cafe-review"].exists)
            XCTAssertFalse(event.exists)
            if change == "cache-revoked" {
                XCTAssertTrue(app.staticTexts["cafe-test-host"].waitForExistence(timeout: 3))
                XCTAssertFalse(app.buttons["cafe-open"].exists)
            } else {
                XCTAssertTrue(app.buttons["cafe-event-10"].waitForExistence(timeout: 3))
                XCTAssertFalse(app.buttons["cafe-event-7"].exists)
            }
            capture(app, change)
            app.terminate()
        }
    }

    func testNoGrantNoSnapshotAndRevocationHideEntry() throws {
        for (names, absent) in [([], true), ([], false), (["cache-a-full", "cache-revoked"], false)] {
            let app = try launch(names, missing: absent)
            XCTAssertFalse(app.buttons["cafe-open"].waitForExistence(timeout: 1))
            XCTAssertFalse(app.buttons["cafe-review"].exists)
            app.terminate()
        }
    }

    func testRosterSwitchesBetweenBothEndsAndSurvivesRotation() throws {
        let app = try launch(["cache-a-full"], layout: true, floorSeconds: 0)
        try tap(app, "cafe-open")
        let marker = app.buttons["cafe-marker"]
        for actor in ["actor-16", "actor-17"] {
            try tap(app, "cafe-roster")
            try tap(app, "cafe-find-" + actor)
            XCTAssertTrue(marker.waitForExistence(timeout: 3))
            XCTAssertEqual(marker.label, "Show evidence for " + actor)
            XCTAssertTrue(marker.isHittable)
            XCTAssertTrue(app.frame.contains(marker.frame))
            if actor == "actor-16" {
                XCTAssertLessThan(marker.frame.midX, app.frame.width / 3)
            } else {
                XCTAssertGreaterThan(marker.frame.midX, app.frame.width * 2 / 3)
            }
            capture(app, "Roster edge " + actor)
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(waitForDisappearance(app.scrollViews["cafe-pan"]))
        XCTAssertFalse(marker.exists)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(marker.waitForExistence(timeout: 3))
        XCTAssertEqual(marker.label, "Show evidence for actor-17")
        XCTAssertTrue(marker.isHittable)
        capture(app, "Right edge after rotation")
        try tap(app, "cafe-clear")
        XCTAssertFalse(marker.exists)
    }

    func testRosterFindsClippedReviewer() throws {
        try findReviewer(at: 4.95)
    }

    func testRosterFindsOffscreenReviewer() throws {
        try findReviewer(at: 6)
    }

    private func findReviewer(at seconds: Double) throws {
        let app = try launch(["cache-a-full"], floorSeconds: seconds)
        try tap(app, "cafe-open")
        XCTAssertTrue(app.buttons["cafe-animal-actor-11"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["cafe-animal-actor-12"].exists)
        capture(app, "Before roster at \(seconds)")
        let scene = app.scrollViews["cafe-pan"]
        scene.swipeLeft()
        try tap(app, "cafe-roster")
        try tap(app, "cafe-find-actor-12")
        let marker = app.buttons["cafe-marker"]
        let located = marker.waitForExistence(timeout: 3)
        capture(app, "Reviewer from roster at \(seconds)")
        let card = app.buttons["cafe-evidence"]
        XCTAssertTrue(card.isHittable)
        XCTAssertTrue(card.label.contains("actor-12"))
        guard located else { return XCTFail("Reviewer has a card but no floor target at \(seconds)") }
        XCTAssertEqual(marker.label, "Show evidence for actor-12")
        let visible = scene.frame.intersection(app.frame).intersection(marker.frame)
        print("Reviewer", seconds, scene.frame, marker.frame, visible)
        XCTAssertGreaterThanOrEqual(visible.width, 44)
        XCTAssertGreaterThanOrEqual(visible.height, 44)
        XCTAssertTrue(marker.isHittable)
        XCTAssertEqual(marker.frame.midX, scene.frame.midX, accuracy: 1)
        marker.tap()
        XCTAssertTrue(app.staticTexts["Replied to the review request"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Read #6"].exists)
        XCTAssertTrue(app.staticTexts["Recorded review · mac-a · actor-12"].exists)
        XCTAssertTrue(app.staticTexts["Reviewer · actor-12 · #7"].exists)
        capture(app, "Reviewer reply from animal at \(seconds)")
        try tap(app, "cafe-back")
        XCTAssertTrue(marker.waitForExistence(timeout: 3))
        XCTAssertTrue(marker.isHittable)
        XCTAssertEqual(marker.label, "Show evidence for actor-12")
        capture(app, "Reviewer back from detail at \(seconds)")
        scene.swipeLeft()
        XCTAssertTrue(waitForDisappearance(marker))
        XCTAssertTrue(card.isHittable)
        capture(app, "Pan away after locating reviewer at \(seconds)")
        try tap(app, "cafe-clear")
        XCTAssertFalse(card.exists)
        try tap(app, "cafe-back")
        XCTAssertTrue(app.buttons["cafe-open"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["cafe-open"].label, "Team Café")
        capture(app, "Back to host at \(seconds)")
    }

    private func waitForDisappearance(_ element: XCUIElement) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter.wait(for: [gone], timeout: 3) == .completed
    }

    func testSelectPanFindAndReturn() throws {
        let app = try launch(["cache-a-full"])
        try tap(app, "cafe-open")
        XCTAssertEqual(app.buttons["cafe-back"].label, "Back to the living room")
        XCTAssertEqual(app.buttons["cafe-mode"].label, "Show activity in order")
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
        XCTAssertEqual(app.buttons["cafe-open"].label, "Team Café")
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
