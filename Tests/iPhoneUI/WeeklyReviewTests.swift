#if DEBUG
import Foundation
import XCTest

/// Run in the dedicated test app. All identities and figures below are synthetic.
@MainActor
final class WeeklyReviewTests: XCTestCase {
    private let full = #"{"asOfUTC":1700603800,"earned":{"citingProposals":1,"emptyDeltaBytes":10},"fromUTC":1699999000,"observed":{"checkedProposals":1,"emptyings":1,"movedBytes":2400,"moves":3,"unknown24h":3},"spent":{"modelInputBytes":250,"modelRequests":3},"untilUTC":1700603800,"version":1}"#
    private let usage = #"{"asOfUTC":1894060800,"fromUTC":1893456000,"spent":{"modelRequests":2},"untilUTC":1894060800,"version":1}"#
    private let zero = #"{"asOfUTC":604800,"earned":{"emptyDeltaBytes":0},"fromUTC":0,"observed":{"emptyings":1,"movedBytes":800,"moves":1,"unknown24h":1},"untilUTC":604800,"version":1}"#

    private func input(_ reply: String?, start: Int64, asOf: Int64, shared: Bool, online: Bool,
                       reduced: Bool, lifetime: Int) throws -> String {
        var values: [String: Any] = ["name": "Test Mac", "zone": "Asia/Seoul", "fromUTC": start,
                                     "asOfUTC": asOf, "lifetime": lifetime, "paired": true, "live": online,
                                     "shared": shared, "reduced": reduced]
        for field in ["device", "registration", "reader", "sharing", "selection", "connection", "publication"] {
            values[field] = UUID().uuidString
        }
        if let reply { values["reply"] = Data(reply.utf8).base64EncodedString() }
        return String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
    }

    private func launch(_ reply: String?, from start: Int64 = 1_699_999_000, checked: Int64 = 1_700_603_800,
                        shared: Bool = true, live: Bool = true, large: Bool = false,
                        reduced: Bool = false, lifetime: Int = 120) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestWeeklyReview", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName",
                               large ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        app.launchEnvironment["MACLOUNGE_WEEK_TEST"] = try input(reply, start: start, asOf: checked, shared: shared,
                                                                online: live, reduced: reduced, lifetime: lifetime)
        app.launch()
        XCTAssertTrue(app.scrollViews["weekly-record"].waitForExistence(timeout: 5))
        return app
    }

    private func reveal(_ suffix: String, in app: XCUIApplication) throws -> XCUIElement {
        let id = "weekly-" + suffix
        let control = app.buttons[id]
        XCTAssertTrue(control.waitForExistence(timeout: 3), id)
        for _ in 0..<16 where !control.isHittable {
            if control.frame.midY < app.frame.midY { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(control.isHittable, id)
        XCTAssertGreaterThanOrEqual(control.frame.height, 44, id)
        XCTAssertGreaterThanOrEqual(control.frame.width, 44, id)
        XCTAssertGreaterThanOrEqual(control.frame.minX, 0, id)
        XCTAssertLessThanOrEqual(control.frame.maxX, app.frame.maxX + 1, id)
        XCTAssertEqual(control.value as? String, "Collapsed")
        control.tap()
        let details = app.descendants(matching: .any)[id + "-detail"]
        XCTAssertTrue(details.waitForExistence(timeout: 3), id)
        XCTAssertEqual(control.value as? String, "Expanded")
        return details
    }

    func testWeeklyResultsAndUsageOpenTheirOwnEvidence() throws {
        let app = try launch(full)
        XCTAssertTrue(app.buttons["weekly-space"].waitForExistence(timeout: 3))
        XCTAssertLessThan(app.buttons["weekly-space"].frame.minX, app.buttons["weekly-requests"].frame.minX)
        XCTAssertTrue(app.buttons["weekly-space"].label.contains("plus 10 bytes"))
        XCTAssertTrue(app.buttons["weekly-moved"].label.contains("2,400 bytes"))
        XCTAssertFalse(app.buttons["weekly-regenerated"].exists)
        XCTAssertFalse(app.buttons["weekly-rule"].exists)
        let details = try reveal("space", in: app)
        XCTAssertTrue(details.label.contains("Other disk activity"))
        app.buttons["weekly-space"].tap()
        XCTAssertEqual(app.buttons["weekly-space"].value as? String, "Collapsed")
        XCTAssertFalse(details.exists)
        XCTAssertTrue(try reveal("citations", in: app).label.contains("references"))
        XCTAssertTrue(try reveal("requests", in: app).label.contains("attempt"))
        XCTAssertTrue(try reveal("input", in: app).label.contains("bytes"))
        XCTAssertTrue(try reveal("moved", in: app).label.contains("unverified"))
        let times = try reveal("measurement", in: app).label
        XCTAssertTrue(times.contains("Asia/Seoul"))
        XCTAssertTrue(times.contains("6:56:40"))
        app.buttons["Done"].tap()
        XCTAssertFalse(app.buttons["weekly-space"].waitForExistence(timeout: 2))
    }

    func testLargeTextAndReducedMotionKeepOrderAndTimes() throws {
        let app = try launch(full, large: true, reduced: true)
        XCTAssertTrue(app.buttons["weekly-requests"].waitForExistence(timeout: 3))
        XCTAssertGreaterThan(app.buttons["weekly-requests"].frame.minY, app.buttons["weekly-citations"].frame.maxY)
        for name in ["space", "citations", "requests", "input", "moved", "measurement"] {
            _ = try reveal(name, in: app)
        }
    }

    func testOnlyUsageAndNoInventedInput() throws {
        let app = try launch(usage, from: 1_893_456_000, checked: 1_894_060_800)
        XCTAssertFalse(app.buttons["weekly-space"].exists)
        XCTAssertFalse(app.buttons["weekly-input"].exists)
        XCTAssertTrue(try reveal("requests", in: app).label.contains("unavailable"))
    }

    func testMeasuredZeroAndNoUsage() throws {
        let app = try launch(zero, from: 0, checked: 604_800)
        XCTAssertTrue(app.buttons["weekly-space"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["weekly-space"].label.contains("0 bytes"))
        XCTAssertFalse(app.buttons["weekly-requests"].exists)
        XCTAssertFalse(app.buttons["weekly-regenerated"].exists)
        XCTAssertTrue(try reveal("space", in: app).label.contains("unchanged"))
    }

    func testIncompleteMissingOfflineAndRevokedHaveNoFigures() throws {
        for (checked, shared, live, reply) in [(1_700_603_799, true, true, Optional(full)),
                                               (1_700_603_800, true, true, nil),
                                               (1_700_603_800, true, false, full),
                                               (1_700_603_800, false, true, full)] {
            let app = try launch(reply, checked: Int64(checked), shared: shared, live: live)
            let title = checked < 1_700_603_800 ? "Still measuring" :
                !shared ? "No weekly record" : !live ? "Mac offline" : "No verified figures"
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 3), title)
            XCTAssertFalse(app.buttons["weekly-space"].exists)
            XCTAssertFalse(app.buttons["weekly-requests"].exists)
            if checked < 1_700_603_800 {
                XCTAssertTrue(app.buttons["weekly-measurement"].exists)
            } else if !shared || !live {
                XCTAssertFalse(app.buttons["weekly-measurement"].exists)
            }
            app.terminate()
        }
    }
}
#endif
