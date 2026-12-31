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
                       reduced: Bool, lifetime: Int, format: Int? = nil) throws -> String {
        var values: [String: Any] = ["name": "Test Mac", "zone": "Asia/Seoul", "fromUTC": start,
                                     "asOfUTC": asOf, "lifetime": lifetime, "paired": true, "live": online,
                                     "shared": shared, "reduced": reduced]
        for field in ["device", "registration", "reader", "sharing", "selection", "connection", "publication"] {
            values[field] = UUID().uuidString
        }
        if let format { values["format"] = format }
        if let reply { values["reply"] = Data(reply.utf8).base64EncodedString() }
        return String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
    }

    private func launch(_ reply: String?, from start: Int64 = 1_699_999_000, checked: Int64 = 1_700_603_800,
                        shared: Bool = true, live: Bool = true, large: Bool = false,
                        reduced: Bool = false, lifetime: Int = 120, format: Int? = nil) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestWeeklyReview", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName",
                               large ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        app.launchEnvironment["MACLOUNGE_WEEK_TEST"] = try input(reply, start: start, asOf: checked, shared: shared,
                                                                online: live, reduced: reduced, lifetime: lifetime,
                                                                format: format)
        app.launch()
        XCTAssertTrue(app.scrollViews["weekly-record"].waitForExistence(timeout: 5))
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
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
        capture(app, "Week with removal and usage")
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
        XCTAssertTrue(times.contains("Up to, but excluding"))
        let panel = app.descendants(matching: .any)["weekly-measurement-detail"]
        if panel.frame.maxY > app.scrollViews["weekly-record"].frame.maxY - 8 { app.swipeUp() }
        XCTAssertLessThanOrEqual(panel.frame.maxY, app.scrollViews["weekly-record"].frame.maxY + 1)
        let citations = app.buttons["weekly-citations"]
        let proof = app.descendants(matching: .any)["weekly-citations-detail"]
        XCTAssertLessThanOrEqual(citations.frame.maxY, proof.frame.minY + 1)
        capture(app, "Week boundaries")
        XCTAssertTrue(times.contains("Asia/Seoul"))
        XCTAssertTrue(times.contains("6:56:40"))
        app.buttons["Done"].tap()
        XCTAssertFalse(app.buttons["weekly-space"].waitForExistence(timeout: 2))
    }

    func testLargeTextAndReducedMotionKeepOrderAndTimes() throws {
        let app = try launch(full, large: true, reduced: true)
        XCTAssertTrue(app.buttons["weekly-requests"].waitForExistence(timeout: 3))
        capture(app, "Week large type")
        XCTAssertGreaterThan(app.buttons["weekly-requests"].frame.minY, app.buttons["weekly-citations"].frame.maxY)
        for name in ["space", "citations", "requests", "input", "moved", "measurement"] {
            _ = try reveal(name, in: app)
        }
    }

    func testExpiryClearsTheDeviceAndOpenEvidenceWhileThePageStaysVisible() throws {
        let app = try launch(full, lifetime: 15)
        XCTAssertTrue(try reveal("space", in: app).label.contains("Other disk activity"))
        XCTAssertTrue(app.staticTexts["No weekly record"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["weekly-space"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["weekly-space-detail"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["weekly-device"].exists)
        XCTAssertFalse(app.buttons["weekly-measurement"].exists)
        capture(app, "Expired review with details removed")
        XCTAssertTrue(app.buttons["Done"].isHittable)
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
        capture(app, "Week measured zero")
        XCTAssertTrue(app.buttons["weekly-space"].label.contains("0 bytes"))
        XCTAssertFalse(app.buttons["weekly-requests"].exists)
        XCTAssertFalse(app.buttons["weekly-regenerated"].exists)
        XCTAssertTrue(try reveal("space", in: app).label.contains("unchanged"))
    }

    func testLastIncompleteSecondKeepsThePeriodReadableAtLargestType() throws {
        let explanation = "See results and usage after 7 verified days."
        for large in [false, true] {
            let app = try launch(full, checked: 1_700_603_799, large: large, reduced: large)
            let title = app.staticTexts["Week in progress"]
            XCTAssertTrue(title.waitForExistence(timeout: 3))
            let size = large ? "maximum" : "normal"
            capture(app, "Last incomplete second " + size)
            let elements = app.scrollViews["weekly-record"].descendants(matching: .any)
                .allElementsBoundByAccessibilityElement
            let labels = elements.map(\.label)
            XCTAssertEqual(labels.filter { $0 == title.label }.count, 1)
            XCTAssertFalse(labels.contains { $0.contains("In progress") || $0.contains("Still measuring") })
            let device = try XCTUnwrap(labels.firstIndex { $0.contains("Test Mac") })
            let period = try XCTUnwrap(labels.firstIndex { $0.contains("Nov") && $0.contains("15") && $0.contains("22") })
            let heading = try XCTUnwrap(labels.firstIndex(of: title.label))
            let body = try XCTUnwrap(labels.firstIndex(of: explanation))
            let disclosure = try XCTUnwrap(elements.firstIndex { $0.identifier == "weekly-measurement" })
            XCTAssertTrue(device < period && period < heading && heading < body && body < disclosure)
            for index in [device, period, heading, body] {
                XCTAssertTrue(app.frame.contains(elements[index].frame), labels[index])
            }
            XCTAssertFalse(app.buttons["weekly-space"].exists)
            XCTAssertFalse(app.buttons["weekly-requests"].exists)
            let details = try reveal("measurement", in: app)
            for text in ["Asia/Seoul", "From ", "Up to, but excluding", "Checked ", "6:56:39", "6:56:40"] {
                XCTAssertTrue(details.label.contains(text), details.label)
            }
            if details.frame.maxY > app.frame.maxY { app.swipeUp() }
            capture(app, "Period before the first complete week " + size)
            app.terminate()
        }
    }

    func testIncompleteMissingOfflineAndRevokedHaveNoFigures() throws {
        for (checked, shared, live, reply) in [(1_700_603_799, true, true, Optional(full)),
                                               (1_700_603_800, true, true, nil),
                                               (1_700_603_800, true, false, full),
                                               (1_700_603_800, false, true, full)] {
            let app = try launch(reply, checked: Int64(checked), shared: shared, live: live)
            let title = checked < 1_700_603_800 ? "Week in progress" :
                !shared ? "No weekly record" : !live ? "Mac offline" : "No verified figures"
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 3), title)
            capture(app, title)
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

    private func launchUsage(_ sample: String, large: Bool = false, shared: Bool = true,
                             format: Int? = 2) throws -> XCUIApplication {
        try launch(sample, from: 1_893_456_000, checked: 1_894_060_800,
                   shared: shared, large: large, reduced: large, format: format)
    }

    func testWeeklyUsageSpeaksSecondsAndCountsTheUnionOnce() throws {
        let app = try launchUsage(WeeklyUsageSamples.complete)
        let time = app.buttons["weekly-reviewTime"]
        XCTAssertTrue(time.waitForExistence(timeout: 3))
        capture(app, "Week with saved decisions")
        XCTAssertEqual(time.label, "Review time, 17 seconds, Across 3 saved answers")
        XCTAssertEqual(app.buttons["weekly-outcomes"].label, "Declines or rebuilds, 4, Distinct suggestions")
        XCTAssertFalse(app.buttons["weekly-declined"].exists)
        XCTAssertFalse(app.buttons["weekly-regenerated"].exists)
        let expected = ["weekly-reviewTime", "weekly-outcomes", "weekly-moved", "weekly-measurement"]
        let order = app.buttons.allElementsBoundByAccessibilityElement.map(\.identifier).filter(expected.contains)
        XCTAssertEqual(order, expected)
        XCTAssertTrue(try reveal("reviewTime", in: app).label.contains("first saved"))
        capture(app, "Saved answers and measured time")
        let evidence = try reveal("outcomes", in: app).label
        XCTAssertTrue(evidence.contains("declined 2"))
        XCTAssertTrue(evidence.contains("24 hours for 2 suggestions"))
        XCTAssertTrue(evidence.contains("did not overlap"))
    }

    func testWeeklyOverlapMissingIntervalAndMaximumType() throws {
        let app = try launchUsage(WeeklyUsageSamples.overlap, large: true)
        let combined = app.buttons["weekly-outcomes"]
        XCTAssertTrue(combined.waitForExistence(timeout: 3))
        XCTAssertTrue(combined.label.contains("3, Distinct suggestions"))
        for suffix in ["reviewTime", "declined", "regenerated"] {
            XCTAssertFalse(app.buttons["weekly-" + suffix].exists)
        }
        let text = try reveal("outcomes", in: app).label
        XCTAssertTrue(text.contains("1 suggestion appears in both groups"))
        XCTAssertTrue(text.contains("Review time is unavailable"))
        _ = try reveal("moved", in: app)
        let panel = try reveal("measurement", in: app)
        XCTAssertTrue(panel.label.contains("Up to, but excluding"))
        XCTAssertEqual(app.buttons["weekly-measurement"].label, "Time range")
        capture(app, "Large text measurement details")
        app.swipeUp()
        capture(app, "Large text times in the device zone")
    }

    func testWeeklyMeasuredZeroAndSeparateRowsKeepTheirOwnLabels() throws {
        let zero = try launchUsage(WeeklyUsageSamples.zeroTime, large: true)
        XCTAssertTrue(zero.buttons["weekly-reviewTime"].waitForExistence(timeout: 3))
        XCTAssertTrue(zero.buttons["weekly-reviewTime"].label.contains("0 seconds, Shown and saved in the same second"))
        XCTAssertTrue(try reveal("reviewTime", in: zero).label.contains("whole seconds"))
        _ = try reveal("declined", in: zero)
        zero.terminate()

        let app = try launchUsage(WeeklyUsageSamples.unlinked, large: true)
        XCTAssertTrue(app.buttons["weekly-declined"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["weekly-outcomes"].exists)
        XCTAssertTrue(try reveal("declined", in: app).label.contains("combined count is unavailable"))
        XCTAssertTrue(try reveal("regenerated", in: app).label.contains("24 hours"))
    }

    func testWeeklyAccessAndFormatAreSeparateFromReply() throws {
        for (data, shared, version) in [(WeeklyUsageSamples.complete, true, Optional<Int>.none),
                                        (WeeklyUsageSamples.v1, true, 2),
                                        (WeeklyUsageSamples.complete, false, 2)] {
            let app = try launchUsage(data, shared: shared, format: version)
            let title = shared ? "No verified figures" : "No weekly record"
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 3))
            for id in ["reviewTime", "declined", "regenerated", "outcomes", "moved"] {
                XCTAssertFalse(app.buttons["weekly-" + id].exists)
            }
            app.terminate()
        }
    }

    func testWeeklyReviewLayoutKeepsResultsBeforeUsage() throws {
        for large in [false, true] {
            let app = try launchUsage(WeeklyUsageSamples.mixed, large: large)
            let result = app.buttons["weekly-citations"]
            let time = app.buttons["weekly-reviewTime"]
            XCTAssertTrue(result.waitForExistence(timeout: 3))
            XCTAssertTrue(time.exists)
            if large || app.scrollViews["weekly-record"].frame.width <= 390 {
                XCTAssertGreaterThanOrEqual(time.frame.minY, result.frame.maxY)
            } else {
                XCTAssertGreaterThanOrEqual(time.frame.minX, result.frame.maxX)
            }
            let order = app.buttons.allElementsBoundByAccessibilityElement.map(\.identifier)
            XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: result.identifier)),
                              try XCTUnwrap(order.firstIndex(of: time.identifier)))
            for name in ["citations", "reviewTime", "outcomes", "moved", "measurement"] {
                _ = try reveal(name, in: app)
            }
            app.terminate()
        }
    }
}
#endif
