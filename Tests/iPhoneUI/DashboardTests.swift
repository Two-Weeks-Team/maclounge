import Foundation
import MacLoungeKit
import Network
import os
import UIKit
import XCTest

final class DashboardTests: XCTestCase {
    func testFirstAssignment() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        if !app.buttons["pairingButton"].waitForExistence(timeout: 3) {
            removeRegisteredMac(in: app)
        }
        let practice = app.buttons["practice-room"]
        guard practice.waitForExistence(timeout: 5) else { return XCTFail("Missing offline practice before registration") }
        func tap(_ id: String) {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 4), id)
            for _ in 0..<6 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable, id)
            if id != "practice-room" {
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.99, id)
                XCTAssertGreaterThanOrEqual(button.frame.width, 43.99, id)
            }
            button.tap()
        }
        saveScreenshot(app, named: "Practice before registration")
        tap("practice-room")
        XCTAssertTrue(app.staticTexts["First connection"].waitForExistence(timeout: 4))
        // This full label exceeds XCTest’s 128-character identifier limit.
        let explanation = "Try assigning a schedule review with two sample profiles. "
            + "No permissions or real files are needed. Closing clears this practice session."
        let welcome = app.staticTexts.matching(NSPredicate(format: "label == %@", explanation)).element
        XCTAssertTrue(welcome.isHittable)
        XCTAssertTrue(app.buttons["practice-offline"].isHittable)
        saveScreenshot(app, named: "Practice welcome")
        tap("practice-offline")
        tap("practice-help")
        tap("practice-A")
        tap("practice-cancel")
        XCTAssertFalse(app.buttons["practice-confirm"].exists)
        XCTAssertTrue(app.staticTexts["Help requests 1 · Cancellations 1"].exists)
        saveScreenshot(app, named: "Practice after cancellation")
        tap("practice-B")
        XCTAssertTrue(app.staticTexts["No permission to review"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Blair can read back results only. No assignment or permission changed."].isHittable)
        saveScreenshot(app, named: "Practice observer")
        XCTAssertFalse(app.buttons["practice-confirm"].exists)
        tap("practice-back")
        tap("practice-A")
        XCTAssertTrue(app.staticTexts["Review only · No approval or file changes"].exists)
        XCTAssertTrue(app.buttons["practice-confirm"].isHittable)
        XCTAssertTrue(app.buttons["practice-cancel"].isHittable)
        saveScreenshot(app, named: "Practice review")
        tap("practice-confirm")
        XCTAssertTrue(app.staticTexts["Assigned to Alex · Profile A"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["Assigned to Alex · Profile A"].value as? String, "Practice room")
        XCTAssertTrue(app.staticTexts["Review pending. No approval or file changes."].isHittable)
        XCTAssertEqual(app.buttons["practice-checklist"].value as? String, "Not loaded")
        XCTAssertTrue(app.staticTexts["Blair · Profile B · No assignments"].exists)
        XCTAssertFalse(app.buttons["practice-confirm"].exists)
        tap("practice-checklist")
        // Wait for the tap recognizer to resolve a possible second tap.
        let remove = app.buttons["practice-remove"]
        guard remove.waitForExistence(timeout: 4) else { return XCTFail("Missing removal action") }
        XCTAssertEqual(remove.value as? String, "Loaded for Alex")
        XCTAssertTrue(remove.isHittable)
        XCTAssertTrue(app.staticTexts["Checklist loaded for Alex"].exists)
        XCTAssertTrue(app.staticTexts["Blair · Profile B · No assignments"].exists)
        saveScreenshot(app, named: "Practice result")
        tap("practice-close")
        XCTAssertFalse(app.staticTexts["pairingCode"].exists)
        _ = try registerTestMac(in: app)
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        openManagementMenu(in: app)
        tapMenuItem("Mac Agent", in: app)
        tap("practice-room")
        XCTAssertTrue(app.staticTexts["Reconnect"].waitForExistence(timeout: 5))
        let close = app.buttons["practice-close"]
        XCTAssertTrue(close.isHittable)
        XCTAssertLessThan(close.frame.maxY, app.frame.height / 3)
        XCTAssertLessThan(app.staticTexts["Reconnect"].frame.minY, app.frame.height / 3)
        XCTAssertFalse(app.staticTexts["First connection"].exists)
        saveScreenshot(app, named: "Practice reconnect at accessibility size")
        tap("practice-offline")
        tap("practice-A")
        XCTAssertTrue(app.staticTexts["Review only · No approval or file changes"].exists)
        tap("practice-confirm")
        XCTAssertTrue(app.staticTexts["Assigned to Alex · Profile A"].waitForExistence(timeout: 4))
        saveScreenshot(app, named: "Practice result at accessibility size")
    }

    func testMaximumTextChecklistScroll() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let entry = app.buttons.matching(NSPredicate(
            format: "identifier IN %@", ["practice-room", "managementMenu"]
        )).firstMatch
        guard entry.waitForExistence(timeout: 6) else { return XCTFail("Missing practice entry point") }
        let registered = entry.identifier == "managementMenu"
        if registered {
            openManagementMenu(in: app)
            tapMenuItem("Mac Agent", in: app)
        }
        func drag(at x: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.77))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.51))
            start.press(forDuration: 0.1, thenDragTo: end,
                        withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        for id in ["practice-room", "practice-offline", "practice-A", "practice-confirm"] {
            let button = app.buttons[id]
            guard button.waitForExistence(timeout: 6) else { return XCTFail(id) }
            for _ in 0..<15 where !button.isHittable { drag(at: 0.025) }
            guard button.isHittable else { return XCTFail(id) }
            button.tap()
            if id == "practice-room" {
                let title = registered ? "Reconnect" : "First connection"
                XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5), title)
            }
        }
        let load = app.buttons["practice-checklist"]
        let remove = app.buttons["practice-remove"]
        guard load.waitForExistence(timeout: 6) else { return XCTFail("Missing checklist") }
        let screen = app.frame
        for _ in 0..<15 {
            if load.frame.minY <= screen.minY + screen.height * 0.7 { break }
            drag(at: 0.025)
        }
        XCTAssertEqual(load.label, "Load checklist for Alex")
        XCTAssertEqual(load.value as? String, "Not loaded")
        // The button is the last control, so at the largest text it can already rest at the end of the scroll view (no
        // room to move up on a 402-point-wide iPhone). The steps above it always leave room to scroll down, so the slow
        // drag starts inside the button and moves the content down, the whole way, and lifts inside the button.
        let before = load.frame
        let scroll = app.scrollViews.containing(.button, identifier: load.identifier).firstMatch
        guard scroll.exists else { return XCTFail("Missing practice scroll view") }
        let start = CGPoint(x: screen.minX + screen.width * 0.72, y: before.minY + 24)
        let end = CGPoint(x: start.x, y: min(start.y + screen.height * 0.26, scroll.frame.maxY - 24, screen.maxY - 60))
        guard before.contains(start), scroll.frame.contains(start), load.isHittable, !remove.exists else {
            return XCTFail("Drag must start inside the unloaded button: \(start) in \(before)")
        }
        guard end.y - start.y >= 60 else { return XCTFail("No room for the drag: \(start) to \(end)") }
        saveScreenshot(app, named: "Checklist before drag")
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: start.x, dy: start.y)).press(
            forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: end.x, dy: end.y)),
            withVelocity: .slow, thenHoldForDuration: 0.15)
        saveScreenshot(app, named: "Checklist after drag")
        XCTAssertFalse(remove.exists)
        guard load.exists else { return XCTFail("Dragging loaded the checklist") }
        let after = load.frame
        print("Checklist scroll", screen, start, end, before, after)
        // The content must follow most of the finger, not just settle back at the same place.
        XCTAssertGreaterThan(after.minY - before.minY, (end.y - start.y) / 2)
        XCTAssertTrue(after.contains(end), "The drag must lift inside the button: \(end) in \(after)")
        XCTAssertTrue(load.isHittable)
        func checkFeedback(_ message: String, _ action: XCUIElement, named name: String) {
            let result = app.staticTexts[message]
            let scroll = app.scrollViews.containing(.button, identifier: action.identifier).firstMatch
            guard scroll.exists else { return XCTFail("Missing practice scroll view") }
            let viewport = scroll.frame.intersection(app.frame)
            let frame = action.frame
            saveScreenshot(app, named: name)
            let notice = result.exists ? result.frame : .zero
            print(name, viewport, message, notice, action.label, frame, action.isHittable)
            XCTAssertEqual(action.frame, frame)
            XCTAssertFalse(notice.isEmpty)
            XCTAssertTrue(viewport.contains(notice), "Clipped result: \(message)")
            XCTAssertFalse(frame.isEmpty)
            XCTAssertTrue(viewport.contains(frame), "Clipped action: \(action.label)")
            XCTAssertTrue(action.isHittable)
        }
        load.tap()
        guard remove.waitForExistence(timeout: 4) else { return XCTFail("Tap did not load the checklist") }
        XCTAssertFalse(load.exists)
        XCTAssertEqual(remove.label, "Remove practice checklist")
        XCTAssertEqual(remove.value as? String, "Loaded for Alex")
        checkFeedback("Checklist loaded for Alex", remove, named: "Checklist after tap")
        XCTAssertTrue(app.staticTexts["Blair · Profile B · No assignments"].exists)
        remove.tap()
        XCTAssertTrue(load.waitForExistence(timeout: 4))
        XCTAssertFalse(remove.exists)
        XCTAssertEqual(load.label, "Load checklist for Alex")
        XCTAssertEqual(load.value as? String, "Not loaded")
        XCTAssertFalse(app.staticTexts["Checklist loaded for Alex"].exists)
        XCTAssertTrue(app.staticTexts["Blair · Profile B · No assignments"].exists)
        checkFeedback("Checklist removed for Alex", load, named: "Checklist removed")

        // Two quick taps at one location must not undo each other.
        load.doubleTap()
        guard remove.waitForExistence(timeout: 4) else { return XCTFail("Repeated tap undid load") }
        XCTAssertEqual(remove.value as? String, "Loaded for Alex")
        remove.doubleTap()
        XCTAssertTrue(load.waitForExistence(timeout: 4))
        XCTAssertEqual(load.value as? String, "Not loaded")
        XCTAssertTrue(app.staticTexts["Blair · Profile B · No assignments"].exists)
    }

    func testHandoffPreviewIsolatesTeamDecisions() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launchEnvironment["MACLOUNGE_HANDOFF_PREVIEW"] = #"""
            {"packet":{"case_id":"a","epoch":1,"goal":"review_scoped_change",
            "refs":[{"case_id":"a","source_id":"notice","revision":2,"expires_at":80,
            "digest":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],
            "restrictions":["no_inherited_approval","no_repeat_execution"],
            "open_items":["review_required"],"execution_id":null},
            "offer":"o","viewer":"next","recipient":"next","session":"phone","validFrom":10,
            "validUntil":90,"state":"offered","current":[],"now":12}
            """#
        app.launch()
        let key = try registerTestMac(in: app)
        var card = LoungeCard(id: "team:p", kind: "team.v1", title: "Deadline", digest: "review-2",
                              fields: ["State": "awaiting_decision", "Version": "2", "Target": "schedule.md"])
        card.generation = "session"
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card)
        try withDashboardUpdates(offered, key: key, rejectLoungeReplies: true) {
            openManagementMenu(in: app)
            tapMenuItem("Mac Agent", in: app)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "schedule.md"))
                .firstMatch.waitForExistence(timeout: 5))
            let accept = app.buttons["handoff-accept"]
            XCTAssertTrue(accept.waitForExistence(timeout: 4))
            XCTAssertFalse(app.buttons["team-approve"].exists)
            XCTAssertFalse(app.buttons["team-reject"].exists)
            XCTAssertFalse(app.buttons["lounge-approve"].exists)
            if !accept.isHittable { app.swipeUp() }
            XCTAssertTrue(accept.isHittable)
            accept.tap()
            XCTAssertTrue(app.staticTexts["Acceptance selected locally. No transfer until the ledger confirms."]
                .waitForExistence(timeout: 4))
            XCTAssertFalse(app.buttons["team-approve"].exists)
        }
        XCTAssertNil(try poll(offered, key: key).loungeReply)

        app.terminate()
        let sample = try XCTUnwrap(app.launchEnvironment["MACLOUNGE_HANDOFF_PREVIEW"])
        app.launchEnvironment["MACLOUNGE_HANDOFF_PREVIEW"] = sample.replacingOccurrences(
            of: #""state":"offered""#, with: #""state":"accepted""#)
        app.launch()
        XCTAssertTrue(app.buttons["managementMenu"].waitForExistence(timeout: 5))
        openManagementMenu(in: app)
        tapMenuItem("Mac Agent", in: app)
        XCTAssertTrue(app.staticTexts["Simulated acceptance by next. No authentication or transfer verified."]
            .waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Accepted by next"].exists)
        XCTAssertFalse(app.buttons["handoff-accept"].exists)
    }

    func testTeamReviewAndReadback() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        func card(_ state: String, version: String = "2") -> LoungeCard {
            var value = LoungeCard(id: "team:p", kind: "team.v1", title: "Deadline", digest: "review-" + version,
                                   fields: ["State": state, "Version": version, "Target": "schedule.md",
                                            "Change": "2026-12-22 → 2026-12-27"])
            value.generation = "session"
            return value
        }
        let review = card("awaiting_decision")
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: review)
        try withDashboardUpdates(offered, key: key) {
            openManagementMenu(in: app)
            tapMenuItem("Mac Agent", in: app)
            let approve = app.buttons["team-approve"]
            XCTAssertTrue(approve.waitForExistence(timeout: 5))
            approve.tap()
        }
        XCTAssertEqual(try poll(offered, key: key).loungeReply, LoungeReply(card: review, choice: "approve"))
        let proof = LoungeConfirm(requestID: review.id, receiptID: review.digest, nonce: "check")
        let waiting = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card("pending_undo"), loungeConfirm: proof)
        XCTAssertEqual(try poll(waiting, key: key).loungeConfirmed, "check")
        let changed = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card("pending_undo", version: "3"), loungeConfirm: proof)
        XCTAssertNil(try poll(changed, key: key).loungeConfirmed)
        XCTAssertNil(try poll(waiting, key: key).loungeConfirmed)
        let done = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card("verified"))
        try withDashboardUpdates(done, key: key) {
            XCTAssertTrue(app.staticTexts["team-readback"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["team-approve"].exists)
            XCTAssertFalse(app.buttons["team-revoke"].exists)
        }
    }

    func testWaitingTeamDecisionShowsInTheLivingRoom() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        var card = LoungeCard(id: "team:p", kind: "team.v1", title: "Review the deadline", digest: "review-2",
                              fields: ["State": "awaiting_decision", "Version": "2", "Target": "schedule.md",
                                       "Change": "2026-12-22 → 2026-12-27"])
        card.generation = "session"
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card)
        try withDashboardUpdates(offered, key: key, rejectLoungeReplies: true) {
            // The waiting decision is in the cat's bubble in the room, not only behind the menu, once the cat is there.
            let review = app.buttons["team-review"]
            XCTAssertTrue(review.waitForExistence(timeout: 25))
            XCTAssertEqual(app.staticTexts["teamNotice"].label, "Review the deadline")
            XCTAssertFalse(app.staticTexts["loungeAnnouncement"].exists, "No fixed line over the room.")
            XCTAssertTrue(review.isHittable)
            XCTAssertGreaterThanOrEqual(review.frame.height, 43.99)
            XCTAssertFalse(app.buttons["team-approve"].exists)
            saveScreenshot(app, named: "Team notice")
            review.tap()
            XCTAssertTrue(app.buttons["team-approve"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["team-reject"].exists)
        }
        // Opening the decision sends nothing.
        XCTAssertNil(try poll(offered, key: key).loungeReply)
    }

    /// A team.v1 card as the trusted adapter sends it, with a decision deadline twenty minutes from now.
    private func teamCard(_ state: String, version: String = "2", id: String = "team:p", digest: String? = nil,
                          fields extra: [String: String] = [:]) -> LoungeCard {
        let titles = ["awaiting_decision": "Review the deadline", "pending_undo": "Approved · waiting for confirmation",
                      "held": "On hold", "unknown": "Result unconfirmed", "verified": "Saved and verified",
                      "denied": "Declined", "verifying": "Checking the saved document"]
        var fields = ["State": state, "Version": version, "Target": "schedule.md",
                      "Change": "2026-12-22 → 2026-12-27", "Executor": "worker"]
        if state == "awaiting_decision" {
            let time = ISO8601DateFormatter()
            fields["expires_at"] = time.string(from: Date().addingTimeInterval(20 * 60))
        }
        fields.merge(extra) { $1 }
        var card = LoungeCard(id: id, kind: "team.v1", title: titles[state] ?? "On hold",
                              digest: digest ?? "review-" + version, fields: fields)
        card.generation = "session"
        return card
    }

    /// Every state the decision screen shows, in one look of the room, with a picture of each.
    private func walkTeamDecision(_ app: XCUIApplication, key: Data, dark: Bool, name: String, largest: Bool = false,
                                  states: Set<String>? = nil) throws {
        func shows(_ state: String) -> Bool { states?.contains(state) ?? true }
        func update(_ card: LoungeCard) -> MacPoll {
            MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card, darkAppearance: dark)
        }
        func reach(_ element: XCUIElement) {
            for _ in 0..<6 where !element.isHittable { app.swipeUp() }
        }
        /// In the room the board keeps one place: over the bowls, below the cushion, whatever the state says.
        /// The room is drawn for a 390-point width and scales with the screen's width.
        var firstBoardTop: CGFloat?
        func boardStaysInPlace(_ state: String) {
            guard !largest else { return }
            let board = app.descendants(matching: .any)["teamBoard"].frame
            let scale = app.frame.width / 390
            XCTAssertGreaterThanOrEqual(board.minY, 640 * scale, state)
            XCTAssertLessThanOrEqual(board.minY, 662 * scale, state)
            if let firstBoardTop {
                XCTAssertEqual(board.minY, firstBoardTop, accuracy: 0.5, "The board moved for \(state)")
            } else {
                firstBoardTop = board.minY
            }
            XCTAssertFalse(app.buttons["cpuBowl"].exists, state)
        }
        let review = teamCard("awaiting_decision")
        let offered = update(review)
        try withDashboardUpdates(offered, key: key) {
            openTeamReview(app)
            let approve = app.buttons["team-approve"]
            XCTAssertTrue(approve.waitForExistence(timeout: 5))
            // The board's first sentence is in view as soon as the decision opens.
            XCTAssertTrue(app.descendants(matching: .any)["teamMessage"].isHittable)
            boardStaysInPlace("deciding")
            saveScreenshot(app, named: name + " 1 deciding")
            reach(approve)
            for id in ["team-approve", "team-reject"] {
                let button = app.buttons[id]
                XCTAssertTrue(button.isHittable, id)
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.99, id)
                XCTAssertGreaterThanOrEqual(button.frame.width, 43.99, id)
            }
            XCTAssertTrue(app.buttons["team-close"].isHittable)
            func labelled(_ text: String) -> Bool {
                app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists
            }
            XCTAssertTrue(labelled("Dec 27"))
            XCTAssertTrue(labelled("Decide by"))
            XCTAssertFalse(labelled("2026-12-27"))
            if shows("approve") { approve.tap() }
        }
        if shows("approve") {
            XCTAssertEqual(try poll(offered, key: key).loungeReply, LoungeReply(card: review, choice: "approve"))
        }
        let steps: [(String, [String: String], String)] = [
            ("pending_undo", [:], "teamMessage"),
            ("held", ["Reason": "The paired connection was lost."], "team-hold"),
            ("denied", [:], "teamMessage"),
            ("unknown", ["Reason": "No other agent has read the file back to check it yet."], "team-unconfirmed"),
            ("verified", ["Saved by": "worker", "Read by": "audit"], "team-readback"),
        ]
        /// Right after a change the TV and the board already show the new state alone: a second look a moment later
        /// sees the same picture, so the words before it are not fading out under the new ones.
        /// The inside of a rounded panel, without its corners, where the room behind it shows and the cat may move.
        /// The first row of the picture that is on the screen. Where an element reaches above the screen, its
        /// screenshot is padded with pure black.
        func firstLitRow(_ picture: CGImage) -> Int {
            let height = picture.height
            guard let context = CGContext(data: nil, width: 1, height: height, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
            context.draw(picture, in: CGRect(x: -CGFloat(picture.width / 2), y: 0,
                                             width: CGFloat(picture.width), height: CGFloat(height)))
            guard let data = context.data else { return 0 }
            let pixels = data.bindMemory(to: UInt8.self, capacity: height * 4)
            for row in 0..<height where pixels[row * 4] > 3 || pixels[row * 4 + 1] > 3 || pixels[row * 4 + 2] > 3 {
                return row
            }
            return height
        }
        func inside(_ shot: XCUIScreenshot, by inset: CGFloat, statusBar: CGFloat = 0) -> Data? {
            let image = shot.image
            guard let picture = image.cgImage else { return nil }
            let cut = inset * image.scale
            // An element that reaches above the screen also holds the status bar, whose clock may turn a minute
            // while we watch; only what lies below it is compared.
            let lit = firstLitRow(picture)
            let topCut = lit > 0 ? max(cut, CGFloat(lit) + statusBar * image.scale) : cut
            guard CGFloat(picture.height) - topCut - cut > 0 else { return nil }
            let rect = CGRect(x: cut, y: topCut, width: CGFloat(picture.width) - 2 * cut, height: CGFloat(picture.height) - topCut - cut)
            return picture.cropping(to: rect).flatMap { UIImage(cgImage: $0).pngData() }
        }
        // At maximum type the board scrolls back to its first sentence as its height changes.
        // An element screenshot can use the previous scroll offset to crop the new frame.
        // Compare a fixed strip of the app instead, including every visible row below the status bar.
        func visibleBoard(_ image: UIImage, top: CGFloat, inset: CGFloat) -> Data? {
            guard let picture = image.cgImage else { return nil }
            let side = (16 + inset) * image.scale // expanded board padding + the same horizontal inset
            let y = top * image.scale
            let rect = CGRect(x: side, y: y, width: CGFloat(picture.width) - 2 * side,
                              height: CGFloat(picture.height) - y)
            // Compare the pixels exactly. Identical opaque pixels can be encoded as RGB or RGBA.
            guard !rect.isEmpty, let strip = picture.cropping(to: rect),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: strip.width, height: strip.height,
                                          bitsPerComponent: 8, bytesPerRow: strip.width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let pixels = context.data else { return nil }
            context.draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: strip.height))
            return Data(bytes: pixels, count: context.bytesPerRow * strip.height)
        }
        /// Watches the TV and the board while a new state arrives, until a moment after it is there. Without a fade they
        /// show the old picture and then the new one; a fade adds the pictures in between, with both states' words.
        func nothingLeftOver(_ state: String, arrived: XCUIElement, within wait: TimeInterval = 8) {
            let panels = [("TV", app.descendants(matching: .any)["teamTV"], 12.0),
                          ("board", app.descendants(matching: .any)["teamBoard"], 30.0)]
            var seen: [String: [Data]] = [:]
            var shots: [String: [XCUIScreenshot]] = [:]
            // At the largest text the board reaches under the status bar, which ends where the header row begins.
            let statusBar = app.descendants(matching: .any)["linkStatus"].frame.minY
            let end = Date().addingTimeInterval(wait)
            var there: Date?
            while Date() < end {
                for (name, element, inset) in panels where element.exists {
                    let fixed = largest && name == "board"
                    let shot = fixed ? app.screenshot() : element.screenshot()
                    let sample = fixed ? visibleBoard(shot.image, top: statusBar, inset: inset)
                                       : inside(shot, by: inset, statusBar: statusBar)
                    guard let picture = sample else { return XCTFail("Missing \(name) pixels for \(state)") }
                    if seen[name, default: []].last != picture {
                        seen[name, default: []].append(picture)
                        shots[name, default: []].append(shot)
                    }
                }
                if there == nil, arrived.exists { there = Date() }
                if let there, Date().timeIntervalSince(there) > 1.2 { break }
            }
            XCTAssertNotNil(there, state)
            for (name, pictures) in shots where pictures.count > 2 {
                for (index, picture) in pictures.enumerated() {
                    let attachment = XCTAttachment(screenshot: picture)
                    attachment.name = "\(state) \(name) \(index)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
                XCTFail("The \(name) faded through \(pictures.count - 2) pictures between two states for \(state).")
            }
        }
        for (index, (state, fields, mark)) in steps.enumerated() where shows(state) {
            try withDashboardUpdates(update(teamCard(state, fields: fields)), key: key) {
                let element = app.descendants(matching: .any)[mark]
                // The undo time keeps the decision's mark; its Undo button is what arrives with it.
                nothingLeftOver(state, arrived: state == "pending_undo" ? app.buttons["team-revoke"] : element)
                XCTAssertTrue(element.waitForExistence(timeout: 5), state)
                // A new state starts at its sentence, even after the user scrolled down to the buttons.
                XCTAssertTrue(element.isHittable, state)
                if largest && state == "pending_undo" {
                    XCTAssertTrue(element.label.contains("Nothing has changed on your Mac yet. Undo stops it."))
                    let change = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "From Dec 22")).firstMatch
                    XCTAssertTrue(change.exists)
                    XCTAssertLessThan(element.frame.maxY, change.frame.minY)
                }
                XCTAssertFalse(app.buttons["team-approve"].exists, state)
                if state == "pending_undo" { XCTAssertTrue(app.buttons["team-revoke"].exists) }
                else { XCTAssertFalse(app.buttons["team-revoke"].exists, state) }
                if state == "unknown" { XCTAssertFalse(app.descendants(matching: .any)["team-readback"].exists) }
                boardStaysInPlace(state)
                saveScreenshot(app, named: name + " \(index + 2) " + state)
                if state != "pending_undo" {
                    reach(app.buttons["team-back"])
                    // A swipe's bounce settles before the next state arrives, so the next look sees only that state.
                    Thread.sleep(forTimeInterval: 1)
                }
            }
        }
        if shows("disconnected") {
            // No update for five seconds: the screen says so and offers nothing to send.
            let lost = app.descendants(matching: .any)["team-disconnected"]
            nothingLeftOver("disconnected", arrived: lost, within: 15)
            XCTAssertTrue(lost.waitForExistence(timeout: 15))
            XCTAssertTrue(lost.isHittable)
            XCTAssertFalse(app.buttons["team-approve"].exists)
            boardStaysInPlace("disconnected")
            saveScreenshot(app, named: name + " 7 disconnected")
        }
        let close = app.buttons["team-close"]
        if close.exists {
            close.tap()
            XCTAssertFalse(app.descendants(matching: .any)["teamBoard"].waitForExistence(timeout: 2))
        }
    }

    /// Approved, then the connection drops in the undo time: the phone cannot send Undo and says what it cannot know.
    func testLostConnectionDuringUndoTime() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision"))
        try withDashboardUpdates(offered, key: key) {
            openTeamReview(app)
            XCTAssertTrue(app.buttons["team-approve"].waitForExistence(timeout: 5))
            app.buttons["team-approve"].tap()
        }
        _ = try poll(offered, key: key)
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("pending_undo")),
                                 key: key) {
            XCTAssertTrue(app.buttons["team-revoke"].waitForExistence(timeout: 5))
        }
        let lost = app.descendants(matching: .any)["team-disconnected"]
        XCTAssertTrue(lost.waitForExistence(timeout: 15))
        XCTAssertTrue(lost.label.contains("Undo can’t be sent"), lost.label)
        XCTAssertTrue(lost.label.contains("can’t tell whether"), lost.label)
        XCTAssertFalse(app.buttons["team-revoke"].exists)
        saveScreenshot(app, named: "Lost connection during undo")
    }

    /// Approves and sends the Mac's confirmation challenge for the approval, the way AgentCottage asks once the undo
    /// time is over. Returns the nonce the iPhone sent back.
    private func approveAndConfirm(_ app: XCUIApplication, key: Data) throws -> String? {
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision"))
        try withDashboardUpdates(offered, key: key) {
            openTeamReview(app)
            XCTAssertTrue(app.buttons["team-approve"].waitForExistence(timeout: 5))
            app.buttons["team-approve"].tap()
        }
        _ = try poll(offered, key: key)
        let waiting = teamCard("pending_undo")
        let proof = LoungeConfirm(requestID: waiting.id, receiptID: waiting.digest, nonce: "confirm")
        return try poll(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: waiting, loungeConfirm: proof),
                        key: key).loungeConfirmed
    }

    /// Once the iPhone has sent the confirmation, the Mac may be making the change. The board no longer says nothing
    /// changed or offers Undo, and the room's wand and "You can still undo it." go away. The next card is followed.
    func testAConfirmedApprovalNoLongerPromisesUndo() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        XCTAssertEqual(try approveAndConfirm(app, key: key), "confirm")
        let confirmed = app.descendants(matching: .any)["team-confirmed"]
        let waiting = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("pending_undo"))
        try withDashboardUpdates(waiting, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(confirmed.waitForExistence(timeout: 5), "Right after the confirmation is sent.")
            XCTAssertTrue(confirmed.label.contains("may have started"), confirmed.label)
            XCTAssertFalse(app.buttons["team-revoke"].exists)
            XCTAssertFalse(app.staticTexts["Nothing has changed on your Mac yet. Undo stops it."].exists)
            saveScreenshot(app, named: "Approval confirmed")
            app.buttons["team-back"].tap()
            let wandGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                     object: app.buttons["signalWand"])
            XCTAssertEqual(XCTWaiter.wait(for: [wandGone], timeout: 5), .completed, "No wand once Undo is over.")
            XCTAssertFalse(app.staticTexts["You approved it. You can still undo it."].exists)
        }
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("verified")),
                                 key: key, rejectLoungeReplies: true) {
            XCTAssertFalse(confirmed.waitForExistence(timeout: 3), "The next card says where the request is.")
            XCTAssertFalse(app.buttons["team-revoke"].exists)
        }
    }

    /// The connection drops after the confirmation went out: the board says the Mac may have started, not that Undo
    /// waits for the connection.
    func testLostConnectionAfterTheConfirmationSaysTheChangeMayHaveStarted() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        XCTAssertEqual(try approveAndConfirm(app, key: key), "confirm")
        let lost = app.descendants(matching: .any)["team-disconnected"]
        XCTAssertTrue(lost.waitForExistence(timeout: 15))
        XCTAssertTrue(lost.label.contains("may have started"), lost.label)
        XCTAssertFalse(lost.label.contains("Undo can’t be sent"), lost.label)
        XCTAssertFalse(app.buttons["team-revoke"].exists)
        saveScreenshot(app, named: "Lost connection after the confirmation")
    }

    /// Back on the same pending_undo card after the connection dropped: this iPhone already confirmed it, so Undo is
    /// still not offered, and the remembered card is no reason to send a new confirmation (review 5, 1).
    func testReconnectingToTheConfirmedCardStillOffersNoUndo() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        XCTAssertEqual(try approveAndConfirm(app, key: key), "confirm")
        XCTAssertTrue(app.descendants(matching: .any)["team-disconnected"].waitForExistence(timeout: 15))
        let waiting = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("pending_undo"))
        try withDashboardUpdates(waiting, key: key, rejectLoungeReplies: true) {
            let confirmed = app.descendants(matching: .any)["team-confirmed"]
            XCTAssertTrue(confirmed.waitForExistence(timeout: 10), "Back on the card it confirmed.")
            XCTAssertTrue(confirmed.label.contains("may have started"), confirmed.label)
            XCTAssertFalse(app.buttons["team-revoke"].exists)
            XCTAssertFalse(app.staticTexts["Nothing has changed on your Mac yet. Undo stops it."].exists)
            saveScreenshot(app, named: "Reconnected to the confirmed card")
        }
        let card = teamCard("pending_undo")
        let again = LoungeConfirm(requestID: card.id, receiptID: card.digest, nonce: "again")
        XCTAssertNil(try poll(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("pending_undo"),
                                      loungeConfirm: again), key: key).loungeConfirmed,
                     "No new confirmation from the remembered card.")
    }

    /// The Mac Agent page offers no choice on a decision whose time passed, and says so, as the board does (review 5, 3).
    func testTheMacAgentPageOffersNoChoiceAfterTheDeadline() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let late = teamCard("awaiting_decision",
                            fields: ["expires_at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))])
        let update = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: late)
        try withDashboardUpdates(update, key: key, rejectLoungeReplies: true) {
            openManagementMenu(in: app)
            tapMenuItem("Mac Agent", in: app)
            let passed = app.descendants(matching: .any)["team-expired"]
            XCTAssertTrue(passed.waitForExistence(timeout: 5))
            XCTAssertTrue(passed.label.contains("The time to decide has passed"), passed.label)
            XCTAssertFalse(app.buttons["team-approve"].exists)
            XCTAssertFalse(app.buttons["team-reject"].exists)
        }
        XCTAssertNil(try poll(update, key: key).loungeReply)
    }

    /// The bubble for a request this iPhone can't decide keeps the cat's sentence, which is all it has to say; when
    /// space is short the request's title goes instead (review 5, 4).
    func testTheBubbleForARequestThisIPhoneCannotDecideKeepsItsSentence() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(metrics: loungeMetrics, receipt: nil,
                             loungeCard: teamCard("awaiting_decision", fields: ["Target": "notes.md"]))
        let bubble = app.descendants(matching: .any)["catBubble"]
        try withDashboardUpdates(update, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(catValue(app, contains: "on the TV, telling", timeout: 20))
            XCTAssertTrue(bubble.waitForExistence(timeout: 2))
            let line = bubble.staticTexts["A request came that can’t be decided on this iPhone."]
            XCTAssertTrue(line.exists, "The sentence is in the bubble.")
            XCTAssertTrue(bubble.frame.contains(line.frame), "Inside the bubble: \(line.frame) \(bubble.frame)")
            XCTAssertTrue(line.isHittable, "On screen, not cut off.")
            XCTAssertTrue(app.buttons["team-review"].exists)
            saveScreenshot(app, named: "Bubble for a request this iPhone cannot decide")
        }
    }

    /// Words said while VoiceOver is off are not heard, so they are not counted as said: VoiceOver coming on with the
    /// bubble open says them once (review 5, 2).
    func testVoiceOverComingOnSaysTheOpenBubbleOnce() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestVoiceOverAfter", "4", "-MacLoungeUITestRecordAnnouncements"]
        app.launch()
        let key = try registerTestMac(in: app)
        let bubble = app.descendants(matching: .any)["catBubble"]
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision")),
                                 key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(catValue(app, contains: "on the TV, telling", timeout: 20))
            XCTAssertTrue(bubble.waitForExistence(timeout: 2))
            XCTAssertEqual(announcedLines(app), [], "Nothing said while VoiceOver is off.")
            let said = NSPredicate { _, _ in self.announcedLines(app).count == 1 }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: said, object: nil)], timeout: 8),
                           .completed, "Said once VoiceOver is on: " + announcedLines(app).joined(separator: " | "))
            XCTAssertTrue(announcedLines(app).first?.contains("A request needs your decision.") == true)
            Thread.sleep(forTimeInterval: 3)
            XCTAssertEqual(announcedLines(app).count, 1, "Not again: " + announcedLines(app).joined(separator: " | "))
        }
    }

    /// A request this iPhone can't send a choice for shows no Approve or Reject, says why, and sends nothing.
    func testARequestThisIPhoneCannotAnswerSaysWhy() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(metrics: loungeMetrics, receipt: nil,
                             loungeCard: teamCard("awaiting_decision", fields: ["Target": "notes.md"]))
        try withDashboardUpdates(update, key: key, rejectLoungeReplies: true) {
            openTeamReview(app)
            let why = app.descendants(matching: .any)["team-cannot-decide"]
            XCTAssertTrue(why.waitForExistence(timeout: 5))
            XCTAssertTrue(why.label.contains("only on changes to schedule.md"), why.label)
            XCTAssertFalse(app.buttons["team-approve"].exists)
            XCTAssertFalse(app.buttons["team-reject"].exists)
            saveScreenshot(app, named: "Request this iPhone cannot answer")
        }
        XCTAssertNil(try poll(update, key: key).loungeReply)
    }

    /// A registration not asked yet: the cat asks once, on the same board, and the answer goes to the Mac until it says
    /// it saved the same. No card arrives before that.
    func testTheCatAsksOnceWhetherToReceiveRequests() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .notAsked)
        XCTAssertNil(try poll(asking, key: key).sharingAnswer)
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            let review = app.buttons["sharing-review"]
            if !review.waitForExistence(timeout: 20) { app.buttons["signalWand"].tap() }
            if review.waitForExistence(timeout: 3) { review.tap() }
            let board = app.descendants(matching: .any)["teamBoard"]
            XCTAssertTrue(board.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Nothing runs until you approve a request."].exists)
            // The drawer under the TV shows all of what comes here; it is not cut short.
            let drawer = app.descendants(matching: .any)["teamDrawer"]
            XCTAssertTrue(drawer.label.contains("Comes here") && drawer.label.contains("Requests, updates"), drawer.label)
            XCTAssertEqual(app.buttons["team-approve"].label, "Receive")
            XCTAssertEqual(app.buttons["team-reject"].label, "Don’t Receive")
            saveScreenshot(app, named: "Receive requests question")
            app.buttons["team-approve"].tap()
            XCTAssertTrue(board.waitForNonExistence(timeout: 5))
            XCTAssertFalse(app.buttons["sharing-review"].waitForExistence(timeout: 3), "Asked only once.")
        }
        // Sent until the Mac reports this answer, then no more.
        let sent = try XCTUnwrap(try poll(asking, key: key).sharingAnswer)
        XCTAssertEqual(sent.choice, .receive)
        XCTAssertEqual(try poll(asking, key: key).sharingAnswer, sent, "The same answer, with the same ID.")
        let saved = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive,
                            sharingReceipt: SharingReceipt(id: sent.id, saved: true))
        XCTAssertNil(try poll(saved, key: key).sharingAnswer, "The Mac saved it: nothing more is sent.")
        XCTAssertNil(try poll(saved, key: key).sharingAnswer)
        XCTAssertFalse(app.buttons["sharing-review"].exists)
    }

    /// Don't Receive is not asked again, and Settings changes it later.
    func testDontReceiveIsNotAskedAgainAndSettingsChangesIt() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .notAsked)
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            let review = app.buttons["sharing-review"]
            if !review.waitForExistence(timeout: 20) { app.buttons["signalWand"].tap() }
            if review.waitForExistence(timeout: 3) { review.tap() }
            XCTAssertTrue(app.buttons["team-reject"].waitForExistence(timeout: 5))
            app.buttons["team-reject"].tap()
        }
        let sent = try XCTUnwrap(try poll(asking, key: key).sharingAnswer)
        XCTAssertEqual(sent.choice, .decline)
        let declined = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                               sharingReceipt: SharingReceipt(id: sent.id, saved: true))
        _ = try poll(declined, key: key)
        XCTAssertNil(try poll(declined, key: key).sharingAnswer)
        try withDashboardUpdates(declined, key: key, rejectLoungeReplies: true) {
            XCTAssertFalse(app.buttons["sharing-review"].waitForExistence(timeout: 12), "Not asked again.")
            openManagementPage("Settings", in: app)
            let toggle = app.switches["sharing-toggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertEqual(toggle.value as? String, "0")
            XCTAssertEqual(toggle.label, "Receive requests and updates from your Mac")
            saveScreenshot(app, named: "Requests in Settings")
            toggle.switches.firstMatch.tap()
        }
        let again = try XCTUnwrap(try poll(declined, key: key).sharingAnswer)
        XCTAssertEqual(again.choice, .receive)
        XCTAssertNotEqual(again.id, sent.id, "A new answer.")
    }

    /// The question at the largest text size, light and dark: every sentence and both answers can be reached, and the
    /// answer still goes to the Mac.
    private func walkSharingQuestionAtLargestText(dark: Bool, name: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: dark, phoneSharing: .notAsked)
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            let review = app.buttons["sharing-review"]
            XCTAssertTrue(review.waitForExistence(timeout: 25))
            XCTAssertTrue(review.isHittable)
            XCTAssertEqual(review.label, "Review")
            XCTAssertEqual(app.staticTexts["teamNotice"].label, "Receive requests from your Mac?")
            XCTAssertFalse(app.staticTexts["Your Mac asks whether to send its requests here."].exists)
            saveScreenshot(app, named: name + " 1 the cat asks")
            review.tap()
            XCTAssertTrue(app.buttons["team-reject"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.descendants(matching: .any)["teamMessage"].isHittable, "The first sentence is in view.")
            saveScreenshot(app, named: name + " 2 the question")
            for line in ["You can say no to any request.",
                         "Nothing runs until you approve a request.",
                         "You can change this later in Settings on this iPhone or in Lounge on your Mac."] {
                XCTAssertTrue(app.staticTexts[line].exists, line)
            }
            for _ in 0..<6 where !app.buttons["team-reject"].isHittable { app.swipeUp() }
            for id in ["team-approve", "team-reject"] {
                let button = app.buttons[id]
                XCTAssertTrue(button.isHittable, id)
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.99, id)
            }
            saveScreenshot(app, named: name + " 3 both answers")
            app.buttons["team-reject"].tap()
        }
        XCTAssertEqual(try poll(asking, key: key).sharingAnswer?.choice, .decline)
    }

    func testTheSharingQuestionAtTheLargestTextLight() throws {
        try walkSharingQuestionAtLargestText(dark: false, name: "Sharing largest light")
    }

    func testTheSharingQuestionAtTheLargestTextDark() throws {
        try walkSharingQuestionAtLargestText(dark: true, name: "Sharing largest dark")
    }

    /// Exploring connection help and reading the current choices must not change any of them.
    func testSettingsAndConnectionHelpAtLargestText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                             projectQuestion: projectQuestion(reading: [atlas.id], asking: []),
                             memory: MemoryView(card: nil, kept: [], deleted: [memoryEntry(state: .deleted)]))
        try withDashboardUpdates(update, key: key, rejectLoungeReplies: true) {
            openManagementPage("Settings", in: app)
            let help = app.buttons["Connection Help"]
            XCTAssertTrue(help.waitForExistence(timeout: 5))
            XCTAssertTrue(help.isHittable)
            saveScreenshot(app, named: "Settings connection at largest text")
            help.tap()
            let bar = app.navigationBars["Connection Help"]
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["recoveredConnection"].isHittable)
            XCTAssertTrue(app.staticTexts["usbRecovery"].exists)
            XCTAssertTrue(app.staticTexts["wifiRecovery"].exists)
            let settings = app.descendants(matching: .any)["wifi-settings"]
            reveal(settings, in: app)
            XCTAssertTrue(settings.isHittable)
            saveScreenshot(app, named: "Connection Help at largest text")
            bar.buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
            let receive = app.switches["sharing-toggle"]
            reveal(receive, in: app)
            XCTAssertEqual(receive.value as? String, "0")
            XCTAssertTrue(receive.isHittable)
            XCTAssertTrue(app.staticTexts["Receiving a request doesn’t approve it."].exists)
            XCTAssertTrue(app.staticTexts["projects-summary"].label.contains("Atlas"))
            for id in ["projects-choose", "memory-suggest-again"] {
                let button = app.buttons[id]
                reveal(button, in: app)
                XCTAssertTrue(button.isHittable, id)
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.99, id)
            }
            saveScreenshot(app, named: "Settings deleted lines at largest text")
            closeManagementPage("Settings", in: app)
        }
        let after = try poll(update, key: key)
        XCTAssertNil(after.sharingAnswer)
        XCTAssertNil(after.projectAnswer)
        XCTAssertNil(after.memoryAnswer)
    }

    /// An earlier Mac sends no choice: the phone neither asks nor shows the setting, and sends no answer.
    func testAnEarlierMacIsNotAsked() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let earlier = MacPoll(metrics: loungeMetrics, receipt: nil)
        try withDashboardUpdates(earlier, key: key, rejectLoungeReplies: true) {
            XCTAssertFalse(app.buttons["sharing-review"].waitForExistence(timeout: 12))
            openManagementPage("Settings", in: app)
            XCTAssertTrue(app.buttons["Remove Registered Mac"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.switches["sharing-toggle"].exists)
        }
        XCTAssertNil(try poll(earlier, key: key).sharingAnswer)
    }

    /// Opens the question from the cat's bubble, or from the wand when the bubble is not up.
    private func openSharingQuestion(_ app: XCUIApplication) {
        let review = app.buttons["sharing-review"]
        if !review.waitForExistence(timeout: 20) { app.buttons["signalWand"].tap() }
        if review.waitForExistence(timeout: 3) { review.tap() }
        XCTAssertTrue(app.buttons["team-reject"].waitForExistence(timeout: 5))
    }

    /// The iPhone stops sending its answer only when the Mac reports that answer, by its ID. Receive is chosen; the Mac
    /// takes it and the user turns it off on the Mac before the iPhone hears so. The Mac's off then shows here too.
    func testTheAnswerStopsOnlyWhenTheMacReportsIt() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .notAsked)
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openSharingQuestion(app)
            app.buttons["team-approve"].tap()
        }
        let sent = try XCTUnwrap(try poll(asking, key: key).sharingAnswer)
        XCTAssertEqual(sent.choice, .receive)
        // A report of another answer, with the same value saved, does not stop this one.
        let other = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive,
                            sharingReceipt: SharingReceipt(id: UUID(), saved: true))
        XCTAssertEqual(try poll(other, key: key).sharingAnswer, sent, "The value alone does not stop it.")
        // Turned off on the Mac before it reported the answer: still the same answer goes, which the Mac only confirms.
        let off = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline)
        XCTAssertEqual(try poll(off, key: key).sharingAnswer, sent)
        let reported = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                               sharingReceipt: SharingReceipt(id: sent.id, saved: true))
        XCTAssertNil(try poll(reported, key: key).sharingAnswer, "Stops on the report, though the Mac's value differs.")
        XCTAssertNil(try poll(reported, key: key).sharingAnswer)
        try withDashboardUpdates(reported, key: key, rejectLoungeReplies: true) {
            openManagementPage("Settings", in: app)
            let toggle = app.switches["sharing-toggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertEqual(toggle.value as? String, "0", "The Mac's later choice shows.")
            XCTAssertFalse(app.staticTexts["sharing-waiting"].exists)
        }
    }

    /// The Mac could not save the answer: the iPhone stops sending it, shows what is saved, off, and says so. It sends a
    /// new answer only when the user chooses again.
    func testAnAnswerTheMacCouldNotSaveIsNotShownAsOn() throws {
        try checkUnsavedChoice(largest: false)
    }

    func testAnUnsavedChoiceAtTheLargestText() throws {
        try checkUnsavedChoice(largest: true)
    }

    private func checkUnsavedChoice(largest: Bool) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        if largest {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .notAsked)
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openSharingQuestion(app)
            if largest { reveal(app.buttons["team-approve"], in: app) }
            app.buttons["team-approve"].tap()
        }
        let sent = try XCTUnwrap(try poll(asking, key: key).sharingAnswer)
        let failed = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .notAsked,
                             sharingReceipt: SharingReceipt(id: sent.id, saved: false))
        XCTAssertNil(try poll(failed, key: key).sharingAnswer, "Not sent again after the Mac said it could not save it.")
        XCTAssertNil(try poll(failed, key: key).sharingAnswer)
        try withDashboardUpdates(failed, key: key, rejectLoungeReplies: true) {
            openManagementPage("Settings", in: app)
            let toggle = app.switches["sharing-toggle"]
            if largest { reveal(toggle, in: app) }
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertEqual(toggle.value as? String, "0", "Not shown as on.")
            let notice = app.staticTexts["sharing-unsaved"]
            if largest { reveal(notice, in: app) }
            XCTAssertTrue(notice.exists)
            XCTAssertTrue(notice.label.contains("to receive requests and updates"))
            XCTAssertTrue(notice.isHittable)
            XCTAssertFalse(app.buttons["sharing-retry-stop"].exists)
            saveScreenshot(app, named: largest ? "Requests not saved at largest text" : "Requests not saved")
            if largest { reveal(toggle, in: app) }
            XCTAssertTrue(toggle.switches.firstMatch.isHittable)
            toggle.switches.firstMatch.tap()
        }
        let again = try XCTUnwrap(try poll(failed, key: key).sharingAnswer)
        XCTAssertEqual(again.choice, .receive)
        XCTAssertNotEqual(again.id, sent.id, "Only a new choice sends a new answer.")
    }

    func testAnUnsavedStopCanBeSavedWithoutSwitchingReceiveOn() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let on = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, sharingRevision: UUID())
        let toggle = app.switches["sharing-toggle"]
        try withDashboardUpdates(on, key: key, rejectLoungeReplies: true) {
            openManagementPage("Settings", in: app)
            reveal(toggle, in: app)
            toggle.switches.firstMatch.tap()
        }
        let first = try XCTUnwrap(try poll(on, key: key).sharingAnswer)
        XCTAssertEqual(first.choice, .decline)
        XCTAssertEqual(first.revision, on.sharingRevision)
        let off = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                          sharingReceipt: .init(id: first.id, saved: false), sharingRevision: UUID(), sharingStopPending: true)
        let retry = app.buttons["sharing-retry-stop"]
        try withDashboardUpdates(off, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(retry.waitForExistence(timeout: 5))
            reveal(retry, in: app)
            XCTAssertEqual(toggle.value as? String, "0")
            XCTAssertTrue(app.staticTexts["sharing-unsaved"].label.contains("may resume"))
            XCTAssertTrue(retry.isHittable)
            XCTAssertEqual(retry.label, "Save the off setting for requests and updates")
            XCTAssertGreaterThanOrEqual(retry.frame.height, 43.99)
            saveScreenshot(app, named: "Requests stopped but not saved")
        }
        retry.tap()
        let again = try XCTUnwrap(try poll(off, key: key).sharingAnswer)
        XCTAssertNotEqual(first.id, again.id)
        XCTAssertEqual(again.choice, .decline)
        XCTAssertEqual(again.revision, off.sharingRevision)
        XCTAssertNil(try poll(off, key: key).sharingAnswer)
        let saved = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                            sharingReceipt: .init(id: again.id, saved: true), sharingRevision: UUID(), sharingStopPending: false)
        XCTAssertNil(try poll(saved, key: key).sharingAnswer)
        XCTAssertTrue(retry.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["sharing-unsaved"].exists)
        XCTAssertEqual(toggle.value as? String, "0")
        saveScreenshot(app, named: "Off saved on this Mac")
    }

    func testMacRetryClearsTheWarningButDoesNotChangeTheFailedReceipt() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let receipt = SharingReceipt(id: UUID(), saved: false)
        let temporary = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                                sharingReceipt: receipt, sharingRevision: UUID(), sharingStopPending: true)
        let retry = app.buttons["sharing-retry-stop"]
        let toggle = app.switches["sharing-toggle"]
        try withDashboardUpdates(temporary, key: key, rejectLoungeReplies: true) {
            openManagementPage("Settings", in: app)
            XCTAssertTrue(retry.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["sharing-unsaved"].label.contains("couldn’t save Off"))
            XCTAssertEqual(toggle.value as? String, "0")
            saveScreenshot(app, named: "Reopened with an unsaved Mac stop")
        }
        XCTAssertNil(try poll(temporary, key: key).sharingAnswer)
        let off = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                          sharingReceipt: receipt, sharingRevision: UUID(), sharingStopPending: false)
        XCTAssertNil(try poll(off, key: key).sharingAnswer)
        XCTAssertTrue(retry.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["sharing-unsaved"].exists)
        XCTAssertEqual(toggle.value as? String, "0")
        saveScreenshot(app, named: "Separate Mac save confirmed")
    }

    func testHeldSharingCanBeSavedOffAtLargestText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let held = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .unreadable, sharingRevision: UUID())
        let retry = app.buttons["sharing-retry-stop"]
        try withDashboardUpdates(held, key: key, rejectLoungeReplies: true) {
            openManagementPage("Settings", in: app)
            let toggle = app.switches["sharing-toggle"]
            reveal(toggle, in: app)
            XCTAssertEqual(toggle.value as? String, "0")
            XCTAssertFalse(app.buttons["sharing-review"].exists)
            let warning = app.staticTexts["sharing-unsaved"]
            guard warning.exists else { return XCTFail("Missing explanation of the paused setting") }
            reveal(warning, in: app)
            XCTAssertTrue(warning.label.contains("paused"))
            saveScreenshot(app, named: "Paused on reopening at largest text")
            reveal(retry, in: app)
            XCTAssertEqual(retry.label, "Save the off setting for requests and updates")
            XCTAssertGreaterThanOrEqual(retry.frame.height, 43.99)
            XCTAssertTrue(retry.isHittable)
            let order = app.descendants(matching: .any).allElementsBoundByIndex.map(\.identifier)
            XCTAssertEqual(order.filter { ["sharing-unsaved", "sharing-retry-stop"].contains($0) },
                           ["sharing-unsaved", "sharing-retry-stop"])
            saveScreenshot(app, named: "Choose Off at largest text")
        }
        XCTAssertNil(try poll(held, key: key).sharingAnswer)
        retry.tap()
        let answer = try XCTUnwrap(try poll(held, key: key).sharingAnswer)
        XCTAssertEqual(answer.choice, .decline)
        XCTAssertEqual(answer.revision, held.sharingRevision)
        let saved = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                            sharingReceipt: .init(id: answer.id, saved: true), sharingRevision: UUID(), sharingStopPending: false)
        XCTAssertNil(try poll(saved, key: key).sharingAnswer)
        XCTAssertTrue(retry.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["sharing-unsaved"].exists)
        XCTAssertEqual(app.switches["sharing-toggle"].value as? String, "0")
        saveScreenshot(app, named: "Off saved at largest text")
    }

    /// The question closes without an answer, with the same X as a decision. Nothing is sent and nothing is saved; the
    /// wand stays and opens the question again, and the cat does not raise its bubble again before the user answers.
    func testTheQuestionClosesWithoutAnAnswer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .notAsked)
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openSharingQuestion(app)
            let close = app.buttons["team-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            XCTAssertTrue(close.isHittable)
            XCTAssertEqual(close.label, "Back to the room")
            close.tap()
            XCTAssertTrue(app.descendants(matching: .any)["teamBoard"].waitForNonExistence(timeout: 5))
            let wand = app.buttons["signalWand"]
            XCTAssertTrue(wand.waitForExistence(timeout: 5), "The wand stays.")
            XCTAssertFalse(app.descendants(matching: .any)["catBubble"].waitForExistence(timeout: 10),
                           "The bubble does not come up again.")
            saveScreenshot(app, named: "Question closed")
            wand.tap()
            XCTAssertTrue(app.buttons["team-approve"].waitForExistence(timeout: 5), "The wand opens the question.")
            close.tap()
        }
        XCTAssertNil(try poll(asking, key: key).sharingAnswer, "Closing is no answer.")
    }

    func testDisconnectedSharingQuestionWaitsForANewTapAfterReconnect() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .notAsked, sharingRevision: UUID())
        let board = app.descendants(matching: .any)["teamBoard"]
        let reject = app.buttons["team-reject"]
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openSharingQuestion(app)
            XCTAssertTrue(reject.isHittable)
        }
        let reconnect = app.staticTexts["Reconnect to your Mac to choose whether to receive requests and updates."]
        let paused = reconnect.waitForExistence(timeout: 10)
        saveScreenshot(app, named: "Question after updates stop")
        if reject.exists && reject.isEnabled { reject.tap() }
        XCTAssertTrue(board.exists, "An answer the phone could not accept must not dismiss the question.")
        XCTAssertTrue(paused)
        XCTAssertFalse(app.buttons["team-approve"].exists)
        XCTAssertFalse(reject.exists)
        XCTAssertNil(try poll(asking, key: key).sharingAnswer)
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(reject.waitForExistence(timeout: 5))
            XCTAssertFalse(reconnect.exists)
            saveScreenshot(app, named: "Question after reconnect")
            reject.tap()
            XCTAssertTrue(board.waitForNonExistence(timeout: 3))
        }
        let answer = try XCTUnwrap(try poll(asking, key: key).sharingAnswer)
        XCTAssertEqual(answer.choice, .decline)
        XCTAssertEqual(answer.revision, asking.sharingRevision)
    }

    /// The board closes when nothing is left to ask: the user chose on the Mac meanwhile. A lost connection does not
    /// close it.
    func testTheQuestionClosesWhenTheMacNoLongerAsks() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .notAsked)
        let board = app.descendants(matching: .any)["teamBoard"]
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openSharingQuestion(app)
        }
        // No updates: the connection is lost, and the board stays.
        Thread.sleep(forTimeInterval: 8)
        XCTAssertTrue(board.exists, "A lost connection does not close the question.")
        let chosen = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive)
        try withDashboardUpdates(chosen, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(board.waitForNonExistence(timeout: 8), "Chosen on the Mac: nothing is left to ask.")
        }
        XCTAssertNil(try poll(chosen, key: key).sharingAnswer)
    }

// MARK: Projects to read and lines understood (C3b)

    private let atlas = ReadableProject(id: "p-a000000000000001", name: "Atlas")
    private let birch = ReadableProject(id: "p-b000000000000002", name: "Birch")

    private func projectQuestion(reading: [String] = [], asking: [String]? = nil) -> ProjectQuestion {
        ProjectQuestion(id: UUID(uuidString: "4F2D0C1A-0000-4000-8000-00000000C3B0")!, projects: [atlas, birch],
                        reading: reading, asking: asking ?? [atlas.id, birch.id])
    }

    func testActivityEvidenceFollowsTheOpenOffer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let base = cacheOffer()
        let both = CacheOffer(id: base.id, target: base.target, revision: base.revision, project: base.project,
                              kind: base.kind, allocated: base.allocated, lastChanged: base.lastChanged,
                              expires: base.expires, secondsLeft: base.secondsLeft, keptByActivity: ["Birch"])
        let revision = UUID()
        let selection = projectQuestion(reading: [atlas.id, birch.id], asking: [])
        func update(_ offer: CacheOffer?) -> MacPoll {
            MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, sharingRevision: revision,
                    projectQuestion: selection, cacheOffer: offer,
                    cacheShared: offer != nil)
        }
        let note = app.staticTexts["cache-kept-activity"]
        let approve = app.buttons["cache-approve"]
        try withDashboardUpdates(update(both), key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(note.waitForExistence(timeout: 5))
            for _ in 0..<4 where !note.isHittable { app.swipeUp() }
            XCTAssertEqual(note.label, "Not offered from Birch: you confirmed recent activity there.")
            XCTAssertTrue(note.isHittable)
            saveScreenshot(app, named: "Scope AB with Birch evidence")
        }
        XCTAssertNil(try poll(update(base), key: key).cacheAnswer)
        try withDashboardUpdates(update(base), key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(note.waitForNonExistence(timeout: 3))
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Birch")).firstMatch.exists)
            XCTAssertTrue(approve.isEnabled)
            XCTAssertTrue(app.staticTexts["cache-size"].label.contains("734 MB"))
            saveScreenshot(app, named: "Scope A only without Birch")
        }
        XCTAssertNil(try poll(update(both), key: key).cacheAnswer)
        XCTAssertTrue(note.waitForExistence(timeout: 3))
        XCTAssertNil(try poll(update(nil), key: key).cacheAnswer)
        XCTAssertTrue(wait { !approve.exists || !approve.isEnabled })
        XCTAssertFalse(note.exists)
        XCTAssertFalse(app.buttons["cache-keep"].exists)
        XCTAssertNil(try poll(update(cacheOffer()), key: key).cacheAnswer)
        XCTAssertTrue(wait { !approve.exists || !approve.isEnabled })
        saveScreenshot(app, named: "Scope old review after replacement")
    }

    private func cacheOffer(secondsLeft: Double = 600, id: UUID = UUID()) -> CacheOffer {
        CacheOffer(id: id, target: "digest-of-what-was-shown", revision: 4_503_599_627_370_000, project: "Atlas",
                   kind: "Cargo · incremental build data", allocated: 734_003_200,
                   lastChanged: Date(timeIntervalSinceNow: -86_400), expires: Date(timeIntervalSinceNow: secondsLeft),
                   secondsLeft: secondsLeft)
    }

    private func openBox(_ id: String, _ app: XCUIApplication, wait: TimeInterval = 20) {
        let review = app.buttons[id]
        if !review.waitForExistence(timeout: wait) {
            XCTAssertTrue(app.buttons["signalBox"].waitForExistence(timeout: 5))
            app.buttons["signalBox"].tap()
        }
        if review.waitForExistence(timeout: 3) { review.tap() }
    }

    /// The initial and periodic replies are both decisions the mock Mac could receive.
    private func withReadGapUpdates(_ mac: ReadGapMac, key: Data, allowing choice: ReadGapConsent.Choice? = nil,
                                    during gesture: () -> Void) throws {
        let received = OSAllocatedUnfairLock(initialState: [PhoneStatus]())
        try withDashboardUpdates(mac.update(), key: key, rejectLoungeReplies: true,
                                 observe: { status in received.withLock { $0.append(status) } },
                                 refresh: mac.update, during: gesture)
        let replies = received.withLock { $0 }
        XCTAssertFalse(replies.isEmpty)
        let answers = replies.compactMap(\.readGapAnswer)
        XCTAssertLessThanOrEqual(Set(answers.map(\.id)).count, 1, "A repeated poll can only repeat the same answer.")
        for status in replies {
            if let answer = status.readGapAnswer {
                XCTAssertEqual(answer.choice, choice)
                XCTAssertTrue(answer.explicit)
                XCTAssertNil(status.sharingAnswer)
            }
            XCTAssertNil(status.action)
            XCTAssertNil(status.storage?.request)
            XCTAssertNil(status.cacheAnswer)
            XCTAssertNil(status.cacheReturn?.choice)
            XCTAssertNil(status.cacheReturn?.second)
            if mac.selection?.reading.isEmpty == true {
                XCTAssertNil(status.cacheReturn, "An independent disk check cannot ask for a folder lookup.")
                XCTAssertNil(status.projectAnswer)
            }
        }
    }

    func testReadGapBellWithNoSelectedProjects() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        mac.selection = projectQuestion(reading: [], asking: [])
        try withReadGapUpdates(mac, key: key) {
            let review = app.buttons["gap-review"]
            let offered = review.waitForExistence(timeout: 6)
            saveScreenshot(app, named: "No projects selected, disk bell")
            guard offered else { return XCTFail("Missing independent disk suggestion") }
            XCTAssertTrue(app.buttons["signalBell"].isHittable)
            review.tap()
            XCTAssertTrue(app.buttons["gap-accept"].waitForExistence(timeout: 4))
            saveScreenshot(app, named: "No projects selected, review only")
            app.buttons["gap-close"].tap()
        }
        let closed = try poll(mac.update(), key: key)
        XCTAssertNil(closed.readGapAnswer)
        XCTAssertNil(closed.cacheReturn)
    }

    func testReadGapCanStopAfterLastProjectIsRemovedAtLargestText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        mac.darkAppearance = true
        mac.selection = projectQuestion(reading: [atlas.id], asking: [])
        try withReadGapUpdates(mac, key: key, allowing: .accept) {
            let review = app.buttons["gap-review"]
            XCTAssertTrue(review.waitForExistence(timeout: 6))
            reveal(review, in: app)
            review.tap()
            let accept = app.buttons["gap-accept"]
            XCTAssertTrue(accept.waitForExistence(timeout: 4))
            reveal(accept, in: app)
            accept.tap()
        }
        let accepted = try poll(mac.update(), key: key)
        let id = try XCTUnwrap(accepted.readGapAnswer?.id)
        try mac.save(accepted)
        let stop = app.buttons["gap-revoke"]
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(stop.waitForExistence(timeout: 5))
            app.buttons["gap-close"].tap()
            openManagementPage("Settings", in: app)
            reveal(stop, in: app)
            saveScreenshot(app, named: "Watching before last project removed")
        }
        mac.selection = projectQuestion(reading: [], asking: [])
        let removed = try mac.update()
        XCTAssertEqual(removed.cacheShared, false)
        XCTAssertNil(try poll(removed, key: key).readGapAnswer)
        try withReadGapUpdates(mac, key: key, allowing: .revoke) {
            let available = stop.waitForExistence(timeout: 5)
            if available { reveal(stop, in: app) }
            saveScreenshot(app, named: "Settings after last project removed")
            guard available else { return XCTFail("Missing Stop Watching after removing the last project") }
            XCTAssertTrue(stop.isHittable)
            XCTAssertGreaterThanOrEqual(stop.frame.height, 43.99)
            stop.tap()
        }
        let stopping = try poll(mac.update(), key: key)
        XCTAssertEqual(stopping.readGapAnswer?.choice, .revoke)
        XCTAssertEqual(stopping.readGapAnswer?.revoking, id)
        XCTAssertNil(stopping.cacheReturn)
        try mac.save(stopping)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
            let status = app.staticTexts["gap-list-status"]
            XCTAssertEqual(status.label, "Watching turned off")
            reveal(status, in: app)
            saveScreenshot(app, named: "Stop saved without project access")
        }
    }

    func testReadGapBellWaitsForEarlierRequestsAndClosingDoesNotAnswer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestReduceMotion", "-MacLoungeUITestVoiceOverOn",
                               "-MacLoungeUITestRecordAnnouncements"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        let bell = app.buttons["signalBell"]
        let review = app.buttons["gap-review"]
        let registration = mac.poll(nil, sharing: .notAsked)
        try withDashboardUpdates(registration, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.buttons["sharing-review"].waitForExistence(timeout: 5))
            XCTAssertFalse(bell.exists)
        }
        XCTAssertNil(try poll(registration, key: key).readGapAnswer)
        mac.team = teamCard("awaiting_decision")
        mac.cache = cacheOffer()
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(app.buttons["team-review"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["signalBox"].exists)
            XCTAssertFalse(bell.exists)
        }
        mac.team = nil
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(app.buttons["cache-review"].waitForExistence(timeout: 5))
            XCTAssertFalse(bell.exists)
        }
        mac.cache = nil
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(bell.waitForExistence(timeout: 5))
            XCTAssertEqual(bell.label, "Bell")
            XCTAssertGreaterThanOrEqual(bell.frame.height, 43.99)
            XCTAssertTrue(review.waitForExistence(timeout: 5), "No travel is required with Reduce Motion.")
            let bubble = app.descendants(matching: .any)["catBubble"]
            for control in [bell, app.buttons["historyDisplay"], app.buttons["loungeCat"]] {
                XCTAssertFalse(bubble.frame.intersects(control.frame), control.identifier)
            }
            sleep(10)
            XCTAssertTrue(review.exists, "VoiceOver keeps the question open.")
            XCTAssertEqual(announcedLines(app).filter { $0.contains("missed free space readings?") }.count, 1)
            saveScreenshot(app, named: "Watch suggestion bell")
            review.tap()
            XCTAssertTrue(app.staticTexts["gap-heading"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["gap-failures"].label.contains("25"))
            XCTAssertTrue(app.staticTexts["gap-deadline"].exists)
            XCTAssertTrue(app.staticTexts["gap-consequences"].label.contains("Close leaves this suggestion"))
            XCTAssertTrue(app.staticTexts["gap-consequences"].label.contains("Don’t Add declines it"))
            XCTAssertTrue(app.buttons["gap-accept"].isHittable)
            XCTAssertTrue(app.buttons["gap-reject"].isHittable)
            XCTAssertFalse(app.buttons["gap-revoke"].exists)
            saveScreenshot(app, named: "Watch suggestion before any decision")
            app.buttons["gap-close"].tap()
            XCTAssertTrue(app.staticTexts["gap-heading"].waitForNonExistence(timeout: 5))
            XCTAssertFalse(bell.waitForExistence(timeout: 2))
            openManagementPage("Settings", in: app)
            XCTAssertEqual(app.staticTexts["gap-list-status"].label, "Suggested · Not added")
            app.buttons["gap-list-review"].tap()
            XCTAssertTrue(app.buttons["gap-accept"].waitForExistence(timeout: 5))
            app.buttons["gap-close"].tap()
            closeManagementPage("Settings", in: app)
            XCTAssertEqual(announcedLines(app).filter { $0.contains("missed free space readings?") }.count, 1)
        }
        app.terminate()
        app.launch()
        try withReadGapUpdates(mac, key: key) {
            XCTAssertFalse(bell.waitForExistence(timeout: 3))
            openManagementPage("Settings", in: app)
            XCTAssertTrue(app.buttons["gap-list-review"].exists)
        }
    }

    func testReadGapSaveFailuresNeedANewTapAndRevokeNamesTheSavedAcceptance() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        mac.darkAppearance = true
        let accept = app.buttons["gap-accept"]
        let revoke = app.buttons["gap-revoke"]
        let unsaved = app.staticTexts["gap-unsaved"]
        try withReadGapUpdates(mac, key: key, allowing: .accept) {
            XCTAssertTrue(app.buttons["signalBell"].waitForExistence(timeout: 5))
            XCTAssertTrue(catValue(app, contains: "the bell", timeout: 5))
            XCTAssertTrue(app.buttons["gap-review"].waitForExistence(timeout: 8))
            XCTAssertTrue(app.buttons["gap-review"].waitForNonExistence(timeout: 14))
            app.buttons["signalBell"].tap()
            XCTAssertTrue(app.buttons["gap-review"].waitForExistence(timeout: 4))
            app.buttons["gap-review"].tap()
            XCTAssertTrue(accept.waitForExistence(timeout: 5))
            XCTAssertTrue(accept.isHittable)
            XCTAssertTrue(app.buttons["gap-reject"].isHittable)
            saveScreenshot(app, named: "Dark room proposal before acceptance")
            accept.tap()
            XCTAssertTrue(app.staticTexts["gap-sending"].waitForExistence(timeout: 5))
            XCTAssertFalse(accept.exists)
            XCTAssertFalse(revoke.exists)
            saveScreenshot(app, named: "Checking the choice before a Mac receipt")
        }
        let failed = try XCTUnwrap(try poll(mac.update(), key: key).readGapAnswer)
        XCTAssertEqual(failed.choice, .accept)
        XCTAssertNil(failed.revoking)
        mac.receipt = SharingReceipt(id: UUID(), saved: false)
        XCTAssertEqual(try poll(mac.update(), key: key).readGapAnswer, failed)
        mac.receipt = SharingReceipt(id: failed.id, saved: false)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(unsaved.waitForExistence(timeout: 5))
            XCTAssertTrue(unsaved.label.contains("Nothing was added"))
            XCTAssertTrue(accept.isEnabled)
            XCTAssertFalse(revoke.exists)
            saveScreenshot(app, named: "Suggestion was not saved")
        }
        try withReadGapUpdates(mac, key: key, allowing: .accept) { accept.tap() }
        let attempt = try XCTUnwrap(try poll(mac.update(), key: key).readGapAnswer)
        XCTAssertNotEqual(attempt.id, failed.id)
        XCTAssertEqual(attempt.proposal, failed.proposal)
        mac.receipt = SharingReceipt(id: attempt.id, saved: true)
        try withReadGapUpdates(mac, key: key, allowing: .accept) {
            XCTAssertFalse(revoke.exists, "A receipt without the stored acceptance is not an active check.")
            XCTAssertFalse(unsaved.exists)
        }
        let accepting = try poll(mac.update(), key: key)
        XCTAssertEqual(accepting.readGapAnswer, attempt)
        try mac.save(accepting)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(revoke.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["gap-recurrence"].exists, "The initial failures are not a recurrence.")
            saveScreenshot(app, named: "Watching after saved acceptance")
            app.buttons["gap-close"].tap()
            openManagementPage("Settings", in: app)
            XCTAssertEqual(app.staticTexts["gap-list-status"].label, "Watching for missed readings")
        }
        try withReadGapUpdates(mac, key: key, allowing: .revoke) { revoke.tap() }
        let stopping = try XCTUnwrap(try poll(mac.update(), key: key).readGapAnswer)
        XCTAssertEqual(stopping.choice, .revoke)
        XCTAssertEqual(stopping.revoking, attempt.id)
        mac.receipt = SharingReceipt(id: stopping.id, saved: false)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(unsaved.waitForExistence(timeout: 5))
            XCTAssertTrue(unsaved.label.contains("still on the list"))
            XCTAssertTrue(revoke.isEnabled)
            saveScreenshot(app, named: "Stop choice not saved on the Mac")
        }
        try withReadGapUpdates(mac, key: key, allowing: .revoke) { revoke.tap() }
        let retry = try poll(mac.update(), key: key)
        XCTAssertNotEqual(retry.readGapAnswer?.id, stopping.id)
        XCTAssertEqual(retry.readGapAnswer?.revoking, attempt.id)
        try mac.save(retry)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(revoke.waitForNonExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["gap-list-status"].label, "Watching turned off")
            XCTAssertFalse(app.buttons["gap-list-review"].exists)
            saveScreenshot(app, named: "Watch turned off from Settings")
            closeManagementPage("Settings", in: app)
            XCTAssertFalse(app.buttons["signalBell"].waitForExistence(timeout: 2))
        }
    }

    func testReadGapRejectionAtLargestTextStaysOff() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestReduceMotion",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        mac.darkAppearance = true
        try withReadGapUpdates(mac, key: key, allowing: .reject) {
            let review = app.buttons["gap-review"]
            XCTAssertTrue(review.waitForExistence(timeout: 5))
            reveal(review, in: app)
            review.tap()
            XCTAssertTrue(app.staticTexts["gap-heading"].waitForExistence(timeout: 5))
            saveScreenshot(app, named: "Watch suggestion largest text")
            reveal(app.staticTexts["gap-deadline"], in: app)
            for id in ["gap-accept", "gap-reject"] {
                let button = app.buttons[id]
                reveal(button, in: app)
                XCTAssertTrue(button.isHittable, id)
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.99)
            }
            saveScreenshot(app, named: "Watch choices largest text")
            app.buttons["gap-reject"].tap()
        }
        let status = try poll(mac.update(), key: key)
        XCTAssertEqual(status.readGapAnswer?.choice, .reject)
        XCTAssertNil(status.readGapAnswer?.revoking)
        try mac.save(status)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(app.buttons["gap-accept"].waitForNonExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["gap-heading"].label, "Not added")
            app.buttons["gap-close"].tap()
            XCTAssertFalse(app.buttons["signalBell"].waitForExistence(timeout: 2))
        }
        app.terminate()
        app.launch()
        try withReadGapUpdates(mac, key: key) {
            XCTAssertFalse(app.buttons["signalBell"].waitForExistence(timeout: 3))
            openManagementPage("Settings", in: app)
            XCTAssertEqual(app.staticTexts["gap-list-status"].label, "Not added")
            XCTAssertFalse(app.buttons["gap-list-review"].exists)
            XCTAssertFalse(app.buttons["gap-revoke"].exists)
        }
    }

    func testReadGapUnansweredSuggestionCannotBecomeActiveAcrossAnInterruption() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        try withReadGapUpdates(mac, key: key) {
            openManagementPage("Settings", in: app)
            XCTAssertTrue(app.buttons["gap-list-review"].exists)
        }
        try mac.saveFromAnotherReceiver()
        XCTAssertNil(try poll(mac.poll(nil), key: key).readGapAnswer)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertFalse(app.buttons["gap-revoke"].waitForExistence(timeout: 3))
            XCTAssertFalse(app.staticTexts["gap-recurrence"].exists)
            XCTAssertFalse(app.staticTexts["Watching for missed readings"].exists)
        }
    }

    func testReadGapRecurrenceAndRecoveryNeverRingAndPausedAcceptanceCanBeRevoked() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        try mac.restoreRecurrence()
        let savedID = try XCTUnwrap(mac.latest?.card.answer)
        let recurrence = app.staticTexts["gap-recurrence"]
        try withReadGapUpdates(mac, key: key) {
            XCTAssertFalse(app.buttons["signalBell"].waitForExistence(timeout: 2))
            openManagementPage("Settings", in: app)
            XCTAssertTrue(recurrence.waitForExistence(timeout: 5))
            XCTAssertTrue(recurrence.label.contains("It happened again"))
            let count = recurrence.label
            let tick = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", count), object: recurrence)
            XCTAssertEqual(XCTWaiter.wait(for: [tick], timeout: 5), .completed)
            saveScreenshot(app, named: "A new run of missed readings")
        }
        let older = try mac.update()
        XCTAssertNil(try poll(older, key: key).readGapAnswer)
        mac.failed = false
        XCTAssertNil(try poll(mac.update(), key: key).readGapAnswer)
        XCTAssertTrue(recurrence.waitForNonExistence(timeout: 5))
        XCTAssertNil(try poll(older, key: key).readGapAnswer)
        XCTAssertFalse(recurrence.exists, "A late run cannot undo the zero-byte recovery.")
        mac.pause()
        try withReadGapUpdates(mac, key: key, allowing: .revoke) {
            XCTAssertEqual(app.staticTexts["gap-list-status"].label, "Watching is paused")
            XCTAssertFalse(recurrence.exists)
            app.buttons["gap-revoke"].tap()
        }
        let status = try poll(mac.update(), key: key)
        XCTAssertEqual(status.readGapAnswer?.choice, .revoke)
        XCTAssertEqual(status.readGapAnswer?.revoking, savedID)
        try mac.save(status)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertEqual(app.staticTexts["gap-list-status"].label, "Watching turned off")
            closeManagementPage("Settings", in: app)
            XCTAssertFalse(app.buttons["signalBell"].waitForExistence(timeout: 2))
        }
    }

    func testReadGapReviewEndsWhenFreshSamplesStopOrTheOfferExpires() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestReduceMotion"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key, remaining: 30)
        // Open through Settings so this works even if the offer's original bell was missed.
        try withReadGapUpdates(mac, key: key) {
            openManagementPage("Settings", in: app)
            app.buttons["gap-list-review"].tap()
            XCTAssertTrue(app.buttons["gap-accept"].waitForExistence(timeout: 5))
        }
        let stale = try mac.update()
        XCTAssertNil(try poll(stale, key: key).readGapAnswer)
        app.buttons["gap-accept"].tap()
        XCTAssertTrue(app.staticTexts["gap-sending"].waitForExistence(timeout: 3))
        let sent = OSAllocatedUnfairLock(initialState: false)
        try withDashboardUpdates(stale, key: key, rejectLoungeReplies: true, observe: { status in
            if status.readGapAnswer != nil { sent.withLock { $0 = true } }
        }) {
            XCTAssertTrue(app.staticTexts["gap-unavailable"].waitForExistence(timeout: 9))
            XCTAssertFalse(app.buttons["gap-accept"].exists)
            XCTAssertFalse(app.buttons["gap-reject"].exists)
        }
        XCTAssertFalse(sent.withLock { $0 }, "Repeated copies of the prior poll cannot carry a new tap.")
        try withReadGapUpdates(mac, key: key) {
            XCTAssertFalse(app.buttons["gap-accept"].exists, "A fresh connection cannot reactivate the old review.")
            app.buttons["gap-close"].tap()
            let reopen = app.buttons["gap-list-review"]
            XCTAssertTrue(reopen.waitForExistence(timeout: 5))
            reopen.tap()
            XCTAssertTrue(app.buttons["gap-accept"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["gap-accept"].waitForNonExistence(timeout: 35))
            XCTAssertFalse(app.buttons["gap-reject"].exists)
            XCTAssertFalse(app.buttons["gap-revoke"].exists)
            saveScreenshot(app, named: "Expired watch suggestion")
        }
    }

    func testReadGapBackgroundMissingScopeSharingAndNewRegistrationDropOldAnswers() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestReduceMotion"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(app.buttons["gap-review"].waitForExistence(timeout: 5))
            app.buttons["gap-review"].tap()
            XCTAssertTrue(app.buttons["gap-accept"].waitForExistence(timeout: 5))
        }
        // No poll between the tap and leaving the foreground.
        XCTAssertNil(try poll(mac.update(), key: key).readGapAnswer)
        app.buttons["gap-accept"].tap()
        XCTAssertTrue(app.staticTexts["gap-sending"].waitForExistence(timeout: 3))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertNil(try pollAfterActivation(mac.update(), key: key).readGapAnswer)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertFalse(app.buttons["gap-accept"].exists)
            if app.buttons["gap-close"].exists { app.buttons["gap-close"].tap() }
            XCTAssertFalse(app.buttons["signalBell"].exists)
            openManagementPage("Settings", in: app)
            XCTAssertTrue(app.buttons["gap-list-review"].exists)
        }
        let review = app.buttons["gap-list-review"]
        for missing in [mac.poll(nil), mac.poll(mac.latest, shared: false), mac.poll(mac.latest, storage: nil),
                        mac.poll(mac.latest, storage: .init(notice: nil, reply: nil, withheld: true)),
                        mac.poll(mac.latest, sharing: .decline)] {
            XCTAssertNil(try poll(missing, key: key).readGapAnswer)
            XCTAssertTrue(review.waitForNonExistence(timeout: 2))
            XCTAssertNil(try poll(mac.update(), key: key).readGapAnswer)
            XCTAssertTrue(review.waitForExistence(timeout: 3))
        }
        try withReadGapUpdates(mac, key: key) {
            app.switches["sharing-toggle"].tap()
            XCTAssertTrue(review.waitForNonExistence(timeout: 3))
            closeManagementPage("Settings", in: app)
        }
        let stopped = try poll(mac.update(), key: key)
        XCTAssertEqual(stopped.sharingAnswer?.choice, .decline)
        XCTAssertNil(stopped.readGapAnswer)
        let newKey = try registerTestMac(in: app)
        XCTAssertNotEqual(newKey, key)
        let next = ReadGapMac(key: newKey)
        try withReadGapUpdates(next, key: newKey) {
            XCTAssertTrue(app.buttons["signalBell"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["gap-review"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["gap-revoke"].exists)
        }
        XCTAssertNil(try poll(next.update(), key: newKey).sharingAnswer)
    }

    private func launchReadGapApp(_ flags: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestReduceMotion", "-MacLoungeUITestVoiceOverOn",
                               "-MacLoungeUITestRecordAnnouncements"] + flags
        app.launch()
        return app
    }

    private func bellAnnouncements(_ app: XCUIApplication) -> Int {
        announcedLines(app).filter { $0.contains("missed free space readings?") }.count
    }

    /// Repeating an exact old packet must not send anything, including in the very first reply.
    private func repeatWithoutReadGapAnswer(_ packet: MacPoll, key: Data, during gesture: () -> Void) throws {
        let replies = OSAllocatedUnfairLock(initialState: [PhoneStatus]())
        try withDashboardUpdates(packet, key: key, rejectLoungeReplies: true,
                                 observe: { status in replies.withLock { $0.append(status) } }, during: gesture)
        let seen = replies.withLock { $0 }
        XCTAssertFalse(seen.isEmpty)
        for status in seen {
            XCTAssertNil(status.readGapAnswer)
            XCTAssertNil(status.action)
            XCTAssertNil(status.sharingAnswer)
            XCTAssertNil(status.storage?.request)
            XCTAssertNil(status.cacheAnswer)
        }
    }

    func testReadGapWaitingBehindTeamSurvivesInactivityAndOnlyAnnouncesOnce() throws {
        let app = launchReadGapApp()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        let bell = app.buttons["signalBell"]
        mac.team = teamCard("awaiting_decision")
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(app.buttons["team-review"].waitForExistence(timeout: 5))
            XCTAssertFalse(bell.exists)
            XCTAssertEqual(bellAnnouncements(app), 0)
        }
        let hidden = try XCTUnwrap(mac.latest?.card)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertNil(try pollAfterActivation(mac.update(), key: key).readGapAnswer)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(app.buttons["team-review"].waitForExistence(timeout: 5))
            XCTAssertFalse(bell.exists)
            XCTAssertEqual(bellAnnouncements(app), 0)
        }
        XCTAssertEqual(mac.latest?.card.id, hidden.id)
        XCTAssertEqual(mac.latest?.card.expires, hidden.expires)
        mac.team = nil
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(bell.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["gap-review"].waitForExistence(timeout: 5))
            sleep(3)
            XCTAssertEqual(bellAnnouncements(app), 1)
            saveScreenshot(app, named: "First bell after the earlier question")
        }
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertNil(try pollAfterActivation(mac.update(), key: key).readGapAnswer)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertFalse(bell.waitForExistence(timeout: 2))
            XCTAssertEqual(bellAnnouncements(app), 1)
        }
        app.terminate()
        app.launch()
        try withReadGapUpdates(mac, key: key) {
            XCTAssertFalse(bell.waitForExistence(timeout: 2))
            XCTAssertEqual(bellAnnouncements(app), 0)
            openManagementPage("Settings", in: app)
            XCTAssertTrue(app.buttons["gap-list-review"].exists)
        }
    }

    func testReadGapCoveredSettingsWaitsButDirectReviewDoesNotRingLater() throws {
        for open in [false, true] {
            let app = launchReadGapApp()
            defer { app.terminate() }
            let key = try registerTestMac(in: app)
            let mac = ReadGapMac(key: key)
            try repeatWithoutReadGapAnswer(mac.poll(nil), key: key) { openManagementPage("Settings", in: app) }
            try withReadGapUpdates(mac, key: key) {
                let review = app.buttons["gap-list-review"]
                XCTAssertTrue(review.waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["signalBell"].exists)
                if open {
                    review.tap()
                    XCTAssertTrue(app.staticTexts["gap-reading"].waitForExistence(timeout: 5))
                    XCTAssertTrue(app.staticTexts["gap-effect"].exists)
                    XCTAssertTrue(app.staticTexts["gap-deadline"].exists)
                    XCTAssertTrue(app.buttons["gap-reject"].isHittable)
                    app.buttons["gap-close"].tap()
                    XCTAssertTrue(app.buttons["gap-close"].waitForNonExistence(timeout: 5))
                }
                closeManagementPage("Settings", in: app)
                XCTAssertEqual(app.buttons["signalBell"].waitForExistence(timeout: 4), !open)
                if !open { XCTAssertTrue(app.buttons["gap-review"].waitForExistence(timeout: 5)) }
                XCTAssertEqual(bellAnnouncements(app), open ? 0 : 1)
            }
            app.terminate()
            app.launch()
            try withReadGapUpdates(mac, key: key) {
                XCTAssertFalse(app.buttons["signalBell"].waitForExistence(timeout: 2))
                XCTAssertEqual(bellAnnouncements(app), 0)
            }
        }
    }

    func testReadGapDirectSettingsRejectionNeverAnnounces() throws {
        let app = launchReadGapApp()
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        try repeatWithoutReadGapAnswer(mac.poll(nil), key: key) { openManagementPage("Settings", in: app) }
        try withReadGapUpdates(mac, key: key, allowing: .reject) {
            let review = app.buttons["gap-list-review"]
            XCTAssertTrue(review.waitForExistence(timeout: 5))
            review.tap()
            let reject = app.buttons["gap-reject"]
            XCTAssertTrue(reject.waitForExistence(timeout: 5))
            reject.tap()
        }
        let response = try poll(mac.update(), key: key)
        XCTAssertEqual(response.readGapAnswer?.choice, .reject)
        try mac.save(response)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertEqual(app.staticTexts["gap-heading"].label, "Not added")
            app.buttons["gap-close"].tap()
            XCTAssertTrue(app.buttons["gap-close"].waitForNonExistence(timeout: 5))
            closeManagementPage("Settings", in: app)
            XCTAssertFalse(app.buttons["signalBell"].waitForExistence(timeout: 3))
            XCTAssertEqual(bellAnnouncements(app), 0)
        }
    }

    func testReadGapLosingEvidenceOrSharingBeforeTheFirstBellStaysQuiet() throws {
        for share in [false, true] {
            let app = launchReadGapApp()
            defer { app.terminate() }
            let key = try registerTestMac(in: app)
            let mac = ReadGapMac(key: key)
            mac.team = teamCard("awaiting_decision")
            try withReadGapUpdates(mac, key: key) {
                XCTAssertTrue(app.buttons["team-review"].waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["signalBell"].exists)
            }
            mac.team = nil
            if share {
                mac.failed = false
            } else {
                XCTAssertNil(try poll(mac.poll(mac.latest, sharing: .decline), key: key).readGapAnswer)
            }
            try withReadGapUpdates(mac, key: key) {
                XCTAssertFalse(app.buttons["signalBell"].waitForExistence(timeout: 3))
                XCTAssertFalse(app.buttons["gap-review"].exists)
                XCTAssertEqual(bellAnnouncements(app), 0)
            }
            if share { XCTAssertEqual(mac.latest?.card.phase, .blocked) }
        }
    }

    func testReadGapSeenWriteFailureDoesNotRingOrTurnTheCat() throws {
        let app = launchReadGapApp(["-MacLoungeUITestReadGapSeenWriteFails"])
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertFalse(app.buttons["signalBell"].waitForExistence(timeout: 3))
            XCTAssertFalse(app.buttons["gap-review"].exists)
            XCTAssertFalse(catValue(app, contains: "the bell", timeout: 2))
            XCTAssertEqual(bellAnnouncements(app), 0)
            openManagementPage("Settings", in: app)
            XCTAssertTrue(app.buttons["gap-list-review"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["gap-revoke"].exists)
        }
    }

    func testReadGapRevokeAfterOneFailedSaveNeedsFreshReadingAndAnotherTap() throws {
        let app = launchReadGapApp(["-MacLoungeUITestReadGapHistoryFailsOnce"])
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        try mac.restoreRecurrence()
        let accepted = try XCTUnwrap(mac.latest?.card.answer)
        let stop = app.buttons["gap-revoke"]
        let issue = app.staticTexts["gap-history-issue"]
        try withReadGapUpdates(mac, key: key) {
            openManagementPage("Settings", in: app)
            XCTAssertTrue(app.staticTexts["gap-recurrence"].waitForExistence(timeout: 5))
            XCTAssertTrue(stop.isHittable)
        }
        XCTAssertNil(try poll(mac.update(), key: key).readGapAnswer)
        stop.tap()
        XCTAssertTrue(app.staticTexts["gap-sending"].waitForExistence(timeout: 3))
        let dropped = try mac.update()
        try repeatWithoutReadGapAnswer(dropped, key: key) {
            XCTAssertTrue(issue.waitForExistence(timeout: 5))
            XCTAssertTrue(issue.label.contains("Choices are paused"))
            XCTAssertFalse(stop.exists)
            XCTAssertFalse(app.staticTexts["gap-recurrence"].exists)
            let check = app.buttons["gap-history-check"]
            XCTAssertGreaterThanOrEqual(check.frame.height, 43.99)
            check.tap()
            XCTAssertTrue(issue.label.contains("Waiting for a newer reading"))
            XCTAssertFalse(stop.exists)
            saveScreenshot(app, named: "Watch list waiting for a new reading")
        }
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertNil(try pollAfterActivation(mac.update(), key: key).readGapAnswer)
        try withReadGapUpdates(mac, key: key) {
            if !app.navigationBars["Settings"].exists { openManagementPage("Settings", in: app) }
            XCTAssertTrue(stop.waitForExistence(timeout: 5))
            XCTAssertFalse(issue.exists)
            XCTAssertTrue(app.staticTexts["gap-recurrence"].exists)
            XCTAssertGreaterThanOrEqual(stop.frame.height, 43.99)
            XCTAssertEqual(bellAnnouncements(app), 0)
        }
        try withReadGapUpdates(mac, key: key, allowing: .revoke) { stop.tap() }
        let response = try poll(mac.update(), key: key)
        XCTAssertEqual(response.readGapAnswer?.choice, .revoke)
        XCTAssertEqual(response.readGapAnswer?.revoking, accepted)
        try mac.save(response)
        try withReadGapUpdates(mac, key: key) {
            XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["gap-list-status"].label, "Watching turned off")
        }
    }

    func testReadGapPersistentWriteFailureOffersOnlyAReadOnlyRecheck() throws {
        let app = launchReadGapApp(["-MacLoungeUITestReadGapHistoryUnavailable"])
        let key = try registerTestMac(in: app)
        let mac = ReadGapMac(key: key)
        try mac.restoreRecurrence()
        XCTAssertNil(try poll(mac.update(), key: key).readGapAnswer)
        try withReadGapUpdates(mac, key: key) {
            openManagementPage("Settings", in: app)
            let issue = app.staticTexts["gap-history-issue"]
            XCTAssertTrue(issue.waitForExistence(timeout: 5))
            app.buttons["gap-history-check"].tap()
            sleep(3)
            XCTAssertTrue(issue.label.contains("Choices are paused"))
            XCTAssertFalse(app.buttons["gap-list-review"].exists)
            XCTAssertFalse(app.buttons["gap-revoke"].exists)
            XCTAssertFalse(app.staticTexts["gap-recurrence"].exists)
            closeManagementPage("Settings", in: app)
            XCTAssertFalse(app.buttons["signalBell"].waitForExistence(timeout: 3))
            XCTAssertEqual(bellAnnouncements(app), 0)
        }
    }

    func testObservationQuestionsStayReadOnly() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launchEnvironment["MacLoungeUITestSkyTime"] = "1798340400" // Seoul noon, sky only
        app.launch()
        let key = try registerTestMac(in: app)
        let box = app.buttons["signalBox"]
        let details = app.descendants(matching: .any)["work-details"]
        let sharingRevision = UUID()
        var question = projectQuestion(reading: [atlas.id, birch.id], asking: [])
        let runner = WorkNotice(id: UUID(), project: atlas.id, detail: .runner)
        func update(_ note: WorkNotice? = nil, shared: Bool = true, pressure: StorageAlert? = nil,
                    offer: CacheOffer? = nil) -> MacPoll {
            let disk = MacStorage(notice: nil, reply: nil, withheld: !shared, reviewID: shared ? question.id : nil,
                                  pressure: pressure, pressureAge: 3600)
            let metrics = Metrics(cpuPercent: 3, memoryUsed: 10, memoryTotal: 100,
                                  diskFree: shared ? pressure?.free ?? 30_000_000_000 : nil,
                                  diskTotal: shared ? 100_000_000_000 : nil)
            return MacPoll(metrics: metrics, receipt: nil, storage: disk, phoneSharing: .receive, sharingRevision: sharingRevision,
                           projectQuestion: question, cacheOffer: offer, cacheShared: shared, workNotice: note)
        }
        func review(_ title: String, _ expected: String) {
            openBox("work-review", app)
            guard details.waitForExistence(timeout: 5) else { return XCTFail(title) }
            XCTAssertTrue(details.label.contains("Atlas") && details.label.contains(expected), details.label)
            XCTAssertFalse(app.buttons["cache-approve"].exists)
            saveScreenshot(app, named: title)
            closeManagementPage("Mac Storage", in: app)
        }
        var pressure = StoragePressure(), watch = StorageWatch()
        func disk(_ t: Double, _ free: UInt64) -> StoragePressure.DiskChange {
            pressure.observeDisk(.init(volume: "fixture", total: 100_000_000_000, free: free, now: t), watch: &watch)
        }
        XCTAssertTrue(disk(0, 30_000_000_000).investigate)
        try withDashboardUpdates(update(pressure: pressure.confirmedAlert), key: key) {
            XCTAssertTrue(app.buttons["loungeCat"].waitForExistence(timeout: 5))
            XCTAssertFalse(box.exists)
            saveScreenshot(app, named: "C6 quiet 70")
        }
        _ = disk(1, 10_000_000_000)
        let alert = try XCTUnwrap(pressure.confirmedAlert)
        try withDashboardUpdates(update(pressure: alert), key: key) {
            XCTAssertTrue(app.buttons["boxReview"].waitForExistence(timeout: 22))
            saveScreenshot(app, named: "C6 first 90")
            let bubble = app.descendants(matching: .any)["catBubble"]
            for key in ["historyDisplay", "diskFree", "loungeCat", "signalBox"] {
                let visible = app.descendants(matching: .any)[key].firstMatch
                XCTAssertTrue(visible.exists)
                XCTAssertFalse(bubble.frame.intersects(visible.frame), "\(key) and \(bubble.frame) / \(visible.frame)")
            }
            app.buttons["boxReview"].tap()
            let summary = app.descendants(matching: .any)["storageSummary"]
            XCTAssertTrue(summary.waitForExistence(timeout: 5))
            XCTAssertTrue(summary.label.contains("10.0%"), summary.label)
            saveScreenshot(app, named: "C6 pressure reason")
            closeManagementPage("Mac Storage", in: app)
        }
        try withDashboardUpdates(update(shared: false), key: key) {
            XCTAssertTrue(box.waitForNonExistence(timeout: 5))
            saveScreenshot(app, named: "C6 sharing stopped")
        }
        let parent = WorkNotice(id: UUID(), project: atlas.id, detail: .parent(children: 2, since: Int64(Date().timeIntervalSince1970) - 120))
        try withDashboardUpdates(update(parent), key: key) { review("C6 parent only", "2 finished") }
        let second = WorkNotice(id: UUID(), project: birch.id,
                                detail: .parent(children: 1, since: Int64(Date().timeIntervalSince1970) - 121))
        try withDashboardUpdates(update(second), key: key) {
            openBox("work-review", app)
            XCTAssertTrue(details.waitForExistence(timeout: 5))
            XCTAssertTrue(details.label.contains("Birch") && details.label.contains("one finished child"), details.label)
            XCTAssertFalse(details.label.contains("Atlas"))
            XCTAssertFalse(app.buttons["cache-approve"].exists)
            saveScreenshot(app, named: "C6 Birch after Atlas")
            closeManagementPage("Mac Storage", in: app)
        }
        question = projectQuestion(reading: [atlas.id], asking: [])
        try withDashboardUpdates(update(second), key: key) {
            XCTAssertTrue(box.waitForNonExistence(timeout: 5))
            XCTAssertFalse(app.buttons["work-review"].exists)
            saveScreenshot(app, named: "C6 Birch no longer selected")
        }
        try withDashboardUpdates(update(runner), key: key) { review("C6 runner", "3 hours") }
        XCTAssertTrue(box.waitForNonExistence(timeout: 20), "The last poll no longer proves idleness.")
        saveScreenshot(app, named: "C6 disconnected")
        try withDashboardUpdates(update(runner), key: key) {
            XCTAssertTrue(box.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["work-review"].exists)
            saveScreenshot(app, named: "C6 same item after reconnect")
            box.tap()
            XCTAssertTrue(details.waitForExistence(timeout: 5))
            XCTAssertTrue(details.label.contains("3 hours"))
            closeManagementPage("Mac Storage", in: app)
        }
        try withDashboardUpdates(update(runner, shared: false), key: key) {
            XCTAssertTrue(box.waitForNonExistence(timeout: 5))
            XCTAssertFalse(details.exists)
        }
        let offer = cacheOffer()
        let group = WorkNotice(id: UUID(), project: atlas.id,
                               detail: .buildFiles(count: 2, bytes: 2_000_000_000, offer: offer.id))
        try withDashboardUpdates(update(group, offer: offer), key: key) {
            openBox("cache-review", app)
            XCTAssertTrue(details.waitForExistence(timeout: 5))
            XCTAssertTrue(details.label.contains("15 minutes"), details.label)
            XCTAssertFalse(app.buttons["work-review"].exists)
            XCTAssertTrue(details.label.contains("2 GB"), details.label)
            XCTAssertTrue(app.staticTexts["cache-size"].label.contains("734 MB"))
            XCTAssertLessThan(details.frame.maxY, app.buttons["cache-keep"].frame.minY)
            saveScreenshot(app, named: "C6 evidence on one C4 offer")
        }
    }

    func testIndependentCacheReadingAndNextAssignment() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = cacheOffer()
        // The reply produced by the AC consult and both ML ledgers in test_cache_live_row.next.
        let evidence = #"""
{"advisor": {"agent": "advisor", "reason": "reviewMatched"}, "owner": {"agent": "viewer", "errorBytes": 7, "reason": "forecastCompared"}, "parts": [{"agent": "viewer", "forecastBytes": 100, "role": "researcher"}, {"agent": "advisor", "answered": "viewer", "prediction": "moved", "role": "reviewer", "vote": "disagree"}], "reading": {"agent": "watch", "changeBytes": 16, "creditedBytes": 0, "freeBytes": 107, "movedBytes": 8388625}}
"""#
        let team = try JSONDecoder().decode(CacheTeamNote.self, from: Data(evidence.utf8))
        func read(_ id: String, _ fragments: String...) {
            let text = app.staticTexts[id]
            for _ in 0..<5 {
                if text.waitForExistence(timeout: 1), text.isHittable { break }
                app.swipeUp()
            }
            guard text.exists && text.isHittable else { return XCTFail(id) }
            for fragment in fragments { XCTAssertTrue(text.label.contains(fragment), text.label) }
        }
        let first = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOffer: offer, cacheShared: true)
        try withDashboardUpdates(first, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.buttons["cache-approve"].waitForExistence(timeout: 5))
            app.buttons["cache-approve"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["cacheBoard"].waitForNonExistence(timeout: 5))
        }
        let result = CacheOutcome(offer: offer.id, state: .moved, planned: 1, moved: 1,
                                  folders: [.init(name: "target/debug/incremental", state: .moved)],
                                  team: .init(parts: team.parts, reading: team.reading, owner: nil, advisor: nil))
        let finished = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive,
                               cacheOutcome: result, cacheShared: true)
        try withDashboardUpdates(finished, key: key, rejectLoungeReplies: true) {
            openBox("cache-result", app)
            saveScreenshot(app, named: "Measured move at opening")
            XCTAssertTrue(app.staticTexts["cache-moved-bytes"].isHittable)
            XCTAssertTrue(app.staticTexts["cache-credited-bytes"].isHittable)
            XCTAssertTrue(app.staticTexts["cache-moved-bytes"].label.contains("8.4 MB"))
            XCTAssertTrue(app.staticTexts["cache-credited-bytes"].label.contains("0 bytes"))
            app.buttons["cache-team-toggle"].tap()
            read("cache-team-0", "viewer predicted 100 bytes of free space after the move")
            read("cache-team-1", "advisor answered viewer", "disagreed")
            read("cache-team-2", "Trash", "watch independently measured 107 bytes free", "Change: +16 bytes", "Counted as freed: 0 bytes")
            read("cache-team-3", "waits", "lead and advisor")
            XCTAssertFalse(app.staticTexts["cache-team-4"].exists)
            saveScreenshot(app, named: "Actual reading before assignment")
        }
        // The original move can arrive again after a newer check has already shown the folder back.
        let look = UUID()
        func check(_ generation: Int, _ state: CacheOutcome.Folder.State) -> MacPoll {
            MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOutcome: result, cacheShared: true,
                    cacheReturn: .init(offer: offer.id, look: look, generation: generation, inFlight: false,
                                       folders: [.init(name: "target/debug/incremental", state: state)]))
        }
        let note = app.staticTexts["cache-team-0"]
        let folder = app.descendants(matching: .any)["cache-folder-0"]
        try withDashboardUpdates(check(2, .putBack), key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(folder.waitForExistence(timeout: 5))
            XCTAssertTrue(folder.label.contains("Put back"))
            XCTAssertTrue(note.waitForNonExistence(timeout: 2))
            saveScreenshot(app, named: "Returned generation two")
        }
        for (label, update) in [("No current lookup", finished), ("Late generation one", check(1, .moved))] {
            try withDashboardUpdates(update, key: key, rejectLoungeReplies: true) {
                let previous = app.staticTexts["cache-previous-check"]
                XCTAssertTrue(previous.waitForExistence(timeout: 3), label)
                if previous.exists {
                    XCTAssertEqual(previous.label, "Last check: Put back. Current location unconfirmed.")
                }
                XCTAssertFalse(folder.exists)
                XCTAssertFalse(note.exists)
                XCTAssertFalse(app.buttons["cache-putback-0"].exists)
                saveScreenshot(app, named: label)
            }
        }
        try withDashboardUpdates(check(3, .moved), key: key, rejectLoungeReplies: true) {
            read("cache-team-2", "107 bytes free", "Counted as freed: 0 bytes")
            XCTAssertFalse(app.staticTexts["cache-previous-check"].exists)
            saveScreenshot(app, named: "Current generation three")
            app.buttons["cache-outcome-close"].firstMatch.tap()
        }
        var next = cacheOffer()
        next.experience = team
        let second = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOffer: next, cacheShared: true)
        try withDashboardUpdates(second, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            saveScreenshot(app, named: "Next choice at opening")
            for id in ["cache-approve", "cache-keep"] {
                let button = app.buttons[id]
                XCTAssertTrue(button.isHittable, id)
                XCTAssertTrue(app.frame.contains(button.frame), id)
            }
            app.buttons["cache-prior-toggle"].tap()
            read("cache-prior-0", "predicted 100 bytes of free space")
            read("cache-prior-2", "107 bytes free", "+16 bytes", "Counted as freed: 0 bytes")
            read("cache-prior-3", "viewer leads", "7 bytes off the measured free space")
            read("cache-prior-4", "advisor advises", "review matched")
            saveScreenshot(app, named: "Checked reasons for the next offer")
        }
        XCTAssertNil(try poll(second, key: key).cacheAnswer)
    }

    /// The cat offers the one cache in a folder the user chose; Move to Trash sends that choice for the offer as shown,
    /// through a relaunch, until the Mac's final outcome names it; the outcome tells each folder as the Mac recorded it.
    func testTheCatOffersOneCacheAndTellsWhatTheMacDid() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = cacheOffer()
        let offering = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOffer: offer)
        XCTAssertNil(try poll(offering, key: key).cacheAnswer, "Nothing is chosen before the user chooses.")
        try withDashboardUpdates(offering, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.descendants(matching: .any)["cacheBoard"].waitForExistence(timeout: 5))
            for shown in ["Atlas", "Cargo · incremental build data", "734 MB"] {
                let any = app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", shown, shown)).firstMatch
                XCTAssertTrue(any.exists, shown)
            }
            XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "frees no space until the Trash is emptied")).firstMatch.exists)
            saveScreenshot(app, named: "Build files offered")
        }
        // The Mac counts the time left again with every poll: the board opened on the first card keeps its buttons.
        let later = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive,
                            cacheOffer: cacheOffer(secondsLeft: 590, id: offer.id))
        try withDashboardUpdates(later, key: key, rejectLoungeReplies: true) {
            sleep(2)
            XCTAssertTrue(app.buttons["cache-approve"].exists)
            app.buttons["cache-approve"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["cacheBoard"].waitForNonExistence(timeout: 5))
        }
        let sent = try XCTUnwrap(try poll(later, key: key).cacheAnswer)
        XCTAssertEqual(sent, CacheAnswer(offer: offer.id, target: offer.target, revision: offer.revision, approve: true))

        // The Mac took the offer back and is working on it: the answer goes on until its final outcome, also after a
        // relaunch of the iPhone app.
        let working = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive,
                              cacheOutcome: CacheOutcome(offer: offer.id, state: .working))
        XCTAssertEqual(try poll(working, key: key).cacheAnswer, sent)
        app.terminate()
        app.launch()
        XCTAssertEqual(try poll(working, key: key).cacheAnswer, sent)

        // After the relaunch the Mac's partial outcome for the saved answer comes back. The relaunch broke the line
        // from the tap to this result, so it tells, without the folder names the Mac sent, how many folders are in
        // each state, what that means and that nothing more happens.
        let partial = CacheOutcome(offer: offer.id, state: .partial,
                                   reason: "Some folders moved, and not all of them could go back. Each one says where it is.",
                                   folders: [.init(name: "target/debug/incremental/a", state: .held,
                                                   why: "Something else is in its place now."),
                                             .init(name: "target/debug/incremental/b", state: .putBack)])
        let finished = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOutcome: partial,
                               cacheShared: true)
        XCTAssertNil(try poll(finished, key: key).cacheAnswer, "The final outcome ends the answer.")
        try withDashboardUpdates(finished, key: key, rejectLoungeReplies: true) {
            openBox("cache-result", app)
            XCTAssertTrue(app.descendants(matching: .any)["cacheOutcomeBoard"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["cache-outcome-0"].label,
                           "Moving stopped part way. Your Mac’s result counted 2 folders: 1 still in the Trash, 1 put back. "
                           + "Folders in the Trash stay there until they are put back or the Trash is emptied. "
                           + "Nothing more happens for this answer. "
                           + "Folder names aren’t shown again, because this iPhone can’t confirm their project now.")
            XCTAssertFalse(app.descendants(matching: .any)["cache-folder-0"].exists, "No folder names after a relaunch.")
            XCTAssertFalse(app.buttons["cache-putback-0"].exists)
            XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Free space")).firstMatch.exists,
                           "No freed space for a partial result.")
            XCTAssertTrue(app.staticTexts["cache-no-folders"].exists)
            XCTAssertFalse(app.descendants(matching: .any)["Check the remaining folders on your Mac."].exists)
            XCTAssertFalse(app.buttons["cache-second-review"].exists)
            XCTAssertFalse(app.staticTexts["cache-credited-bytes"].exists)
            saveScreenshot(app, named: "Build files partly moved after a relaunch")
            app.buttons["cache-outcome-close"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["cacheOutcomeBoard"].waitForNonExistence(timeout: 5))
            // Read once, it is not told again, though the Mac still sends it; a relaunch does not bring it back.
            XCTAssertFalse(app.buttons["cache-result"].waitForExistence(timeout: 3))
            XCTAssertTrue(app.buttons["signalBox"].waitForNonExistence(timeout: 5))
        }
        XCTAssertNil(try poll(finished, key: key).cacheAnswer)
        app.terminate()
        app.launch()
        try withDashboardUpdates(finished, key: key, rejectLoungeReplies: true) {
            XCTAssertFalse(app.buttons["signalBox"].waitForExistence(timeout: 5))
        }

        // Answered and told in one run, the outcome tells each folder as the Mac recorded it.
        let next = cacheOffer()
        let offeringNext = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOffer: next,
                                   cacheShared: true)
        try withDashboardUpdates(offeringNext, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.buttons["cache-approve"].waitForExistence(timeout: 5))
            app.buttons["cache-approve"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["cacheBoard"].waitForNonExistence(timeout: 5))
        }
        let partialNext = CacheOutcome(offer: next.id, state: .partial, reason: partial.reason, folders: partial.folders)
        let finishedNext = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive,
                                   cacheOutcome: partialNext, cacheShared: true)
        try withDashboardUpdates(finishedNext, key: key, rejectLoungeReplies: true) {
            openBox("cache-result", app)
            XCTAssertTrue(app.descendants(matching: .any)["cacheOutcomeBoard"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["cache-outcome-0"].label, partial.reason)
            let held = app.descendants(matching: .any)["cache-folder-0"]
            XCTAssertTrue(held.label.contains("Still in the Trash"))
            XCTAssertTrue(held.label.contains("Something else is in its place now."))
            XCTAssertTrue(app.descendants(matching: .any)["cache-folder-1"].label.contains("Put back"))
            XCTAssertFalse(app.staticTexts["cache-no-folders"].exists)
            XCTAssertFalse(app.descendants(matching: .any)["Check the remaining folders on your Mac."].exists)
            XCTAssertFalse(app.buttons["cache-putback-0"].exists)
            XCTAssertFalse(app.buttons["cache-putback-1"].exists)
            XCTAssertFalse(app.buttons["cache-second-review"].exists)
            saveScreenshot(app, named: "Build files partly back")
        }
        let final = try poll(finishedNext, key: key)
        XCTAssertNil(final.cacheAnswer)
        XCTAssertNil(final.cacheReturn)
    }

    /// Sharing stops while the Mac works on an answer: the answer is no longer sent, also when sharing comes back, and
    /// the result stays not known until the Mac's own record shows where the folders are. One moved folder is put back
    /// from that result on the Mac's latest look: a lost reply sends the same choice, a newer look ends it, and a
    /// choice is not sent again once sharing stopped.
    func testAFolderIsPutBackFromTheMacsRecordAndNothingOldIsSentAgain() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = cacheOffer()
        let offering = MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: true, phoneSharing: .receive, cacheOffer: offer,
                               cacheShared: true)
        try withDashboardUpdates(offering, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.buttons["cache-approve"].waitForExistence(timeout: 5))
            saveScreenshot(app, named: "Build files in the dark room")
            app.buttons["cache-approve"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["cacheBoard"].waitForNonExistence(timeout: 5))
        }
        let working = MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: true, phoneSharing: .receive,
                              cacheOutcome: CacheOutcome(offer: offer.id, state: .working), cacheShared: true)
        XCTAssertNotNil(try poll(working, key: key).cacheAnswer)
        let stopped = MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: true, phoneSharing: .receive, cacheShared: false)
        let cut = try poll(stopped, key: key)
        XCTAssertNil(cut.cacheAnswer, "Not sent while sharing is off.")
        let shared = MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: true, phoneSharing: .receive, cacheShared: true)
        let asked = try poll(shared, key: key)
        XCTAssertNil(asked.cacheAnswer, "Not sent again when sharing comes back.")
        XCTAssertEqual(asked.cacheReturn, CacheReturnRequest(offer: offer.id, target: offer.target, revision: offer.revision),
                       "Only the Mac's own record is asked for.")

        let mac = UUID()
        func look(_ generation: Int, _ states: [CacheOutcome.Folder.State]) -> MacPoll {
            MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: true, phoneSharing: .receive, cacheShared: true,
                    cacheReturn: CacheReturnView(offer: offer.id, look: mac, generation: generation, inFlight: false,
                                                 folders: states.enumerated().map {
                                                     .init(name: "target/debug/incremental/" + ["a", "b"][$0.offset], state: $0.element)
                                                 }))
        }
        func folder(_ index: Int, says text: String) -> XCUIElement {
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "cache-folder-\(index)", text)).firstMatch
        }
        let earlier = app.staticTexts["cache-outcome-0"]
        let latest = app.descendants(matching: .any)["cache-folder-check"]
        let notice = "No final result came back. This iPhone won’t resend that answer."
        try withDashboardUpdates(shared, key: key, rejectLoungeReplies: true) {
            openBox("cache-result", app)
            XCTAssertTrue(app.descendants(matching: .any)["cacheOutcomeBoard"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Earlier answer"].exists)
            XCTAssertTrue(app.staticTexts["cache-no-folders"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.descendants(matching: .any)["Check the remaining folders on your Mac."].exists)
            XCTAssertFalse(app.buttons["cache-second-review"].exists)
            XCTAssertEqual(earlier.label, notice)
            XCTAssertFalse(latest.exists)
            XCTAssertFalse(app.buttons["cache-putback-0"].exists)
            saveScreenshot(app, named: "Earlier cache answer without a folder check")
        }
        let first = look(0, [.moved, .moved])
        try withDashboardUpdates(first, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(folder(0, says: "In the Trash").waitForExistence(timeout: 5))
            XCTAssertEqual(latest.label, "Latest folder check by your Mac")
            XCTAssertFalse(app.staticTexts["cache-no-folders"].exists)
        }
        // Keep the receipt, but never label the previous response as a new check.
        try withDashboardUpdates(shared, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(latest.waitForNonExistence(timeout: 5))
            XCTAssertFalse(folder(0, says: "In the Trash").exists)
            XCTAssertFalse(app.buttons["cache-putback-1"].exists)
            XCTAssertEqual(earlier.label, notice)
        }
        XCTAssertNil(try poll(shared, key: key).cacheAnswer)
        try withDashboardUpdates(first, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(folder(0, says: "In the Trash").waitForExistence(timeout: 5))
            XCTAssertEqual(earlier.label, notice)
            XCTAssertEqual(latest.label, "Latest folder check by your Mac")
            XCTAssertTrue(app.staticTexts["Put Back sends a new request for just the folder you choose."].exists)
            let put = app.buttons["cache-putback-1"]
            XCTAssertTrue(put.waitForExistence(timeout: 5))
            XCTAssertEqual(put.label, "Put back target/debug/incremental/b")
            saveScreenshot(app, named: "Build files to put back")
            put.tap()
            XCTAssertTrue(app.buttons["cache-putback-confirm"].firstMatch.waitForExistence(timeout: 5))
            let message = "Your Mac checks that target/debug/incremental/b is still in the Trash and its original location is empty."
            XCTAssertTrue(app.staticTexts[message].waitForExistence(timeout: 5))
            saveScreenshot(app, named: "Put back asked")
            app.buttons["cache-putback-confirm"].firstMatch.tap()
            XCTAssertTrue(folder(1, says: "Asking your Mac to put it back").waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["cache-putback-0"].exists, "One at a time.")
        }
        let chosen = CacheReturnRequest.Choice(look: mac, generation: 0, indices: [1])
        XCTAssertEqual(try poll(first, key: key).cacheReturn?.choice, chosen)
        XCTAssertEqual(try poll(first, key: key).cacheReturn?.choice, chosen, "A lost reply sends the same choice.")
        let done = look(1, [.moved, .putBack])
        XCTAssertNil(try poll(done, key: key).cacheReturn?.choice, "A newer look ends it.")
        try withDashboardUpdates(done, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(folder(1, says: "Put back").waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["cache-putback-1"].exists)
            XCTAssertTrue(app.buttons["cache-putback-0"].waitForExistence(timeout: 5))
            XCTAssertEqual(earlier.label, notice)
            XCTAssertEqual(latest.label, "Latest folder check by your Mac")
            saveScreenshot(app, named: "Build files put back")
            app.buttons["cache-putback-0"].tap()
            XCTAssertTrue(app.buttons["cache-putback-confirm"].firstMatch.waitForExistence(timeout: 5))
            app.buttons["cache-putback-confirm"].firstMatch.tap()
            XCTAssertTrue(folder(0, says: "Asking your Mac to put it back").waitForExistence(timeout: 5))
        }
        XCTAssertEqual(try poll(done, key: key).cacheReturn?.choice,
                       CacheReturnRequest.Choice(look: mac, generation: 1, indices: [0]))
        XCTAssertNil(try poll(stopped, key: key).cacheReturn?.choice, "Not sent while sharing is off.")
        XCTAssertNil(try poll(done, key: key).cacheReturn?.choice, "Nor again once sharing comes back.")
    }

    func testOriginalMoveDoesNotDescribeTheCurrentLocationsAfterPutBack() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = try moveBothFolders(app, key: key)
        let receipt = CacheOutcome(offer: offer.id, state: .moved, planned: 2, moved: 2, folders: movedRows)
        let mac = UUID()
        func reading(_ generation: Int, _ states: [CacheOutcome.Folder.State]?) -> MacPoll {
            let view = states.map { states in
                CacheReturnView(offer: offer.id, look: mac, generation: generation, inFlight: false,
                                folders: zip(movedRows, states).map { .init(name: $0.name, state: $1) })
            }
            return MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOutcome: receipt,
                           cacheShared: true, cacheReturn: view)
        }
        let states: [[CacheOutcome.Folder.State]?] = [[.moved, .putBack], [.putBack, .putBack], nil, [.unknown, .putBack]]
        let descriptions = ["One back", "Both back", "No current check", "One unknown"]
        for (index, state) in states.enumerated() {
            let update = reading(index, state)
            let answer = try poll(update, key: key)
            XCTAssertNil(answer.cacheAnswer)
            XCTAssertNil(answer.cacheReturn?.choice)
            try withDashboardUpdates(update, key: key, rejectLoungeReplies: true) {
                if index == 0 { openBox("cache-result", app) }
                let count = app.staticTexts["cache-count"]
                XCTAssertTrue(count.waitForExistence(timeout: 5))
                XCTAssertEqual(count.label, "2 of 2")
                XCTAssertFalse(app.staticTexts["cache-credited-bytes"].exists)
                XCTAssertFalse(app.staticTexts["The space comes back when the Trash is emptied."].exists)
                XCTAssertEqual(app.staticTexts["cache-outcome-0"].label, "Moving files to the Trash alone doesn’t free space.")
                for row in 0...1 {
                    let folder = app.descendants(matching: .any)["cache-folder-\(row)"]
                    if let state {
                        XCTAssertTrue(folder.waitForExistence(timeout: 3))
                        XCTAssertTrue(folder.label.contains(state[row].title), folder.label)
                    } else {
                        XCTAssertFalse(folder.exists)
                        XCTAssertTrue(app.staticTexts["cache-previous-check"].exists)
                    }
                    XCTAssertEqual(app.buttons["cache-putback-\(row)"].exists, state?[row] == .moved)
                }
                saveScreenshot(app, named: "Original move - " + descriptions[index])
            }
        }
    }

    /// The Mac's look changes while Put Back is being confirmed: the older question saves and sends nothing, the board
    /// says to choose again, and a new choice is made on the look shown now.
    func testAPutBackConfirmedAfterTheMacsLookChangedSendsNothing() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = try moveBothFolders(app, key: key)
        let mac = UUID()
        func look(_ generation: Int) -> MacPoll {
            MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive,
                    cacheOutcome: CacheOutcome(offer: offer.id, state: .moved, planned: 2, moved: 2, folders: movedRows),
                    cacheShared: true,
                    cacheReturn: CacheReturnView(offer: offer.id, look: mac, generation: generation, inFlight: false,
                                                 folders: movedRows))
        }
        try withDashboardUpdates(look(0), key: key, rejectLoungeReplies: true) {
            openBox("cache-result", app)
            XCTAssertTrue(app.buttons["cache-putback-1"].waitForExistence(timeout: 5))
            app.buttons["cache-putback-1"].tap()
            XCTAssertTrue(app.buttons["cache-putback-confirm"].firstMatch.waitForExistence(timeout: 5))
        }
        // While the question is open, the Mac's next look counts another put back.
        try withDashboardUpdates(look(1), key: key, rejectLoungeReplies: true) {
            sleep(2)
            app.buttons["cache-putback-confirm"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["cache-putback-changed"].waitForExistence(timeout: 5),
                          "The board says what changed and to choose again.")
            XCTAssertTrue(app.buttons["cache-putback-1"].exists, "Put Back can be chosen again on what is shown now.")
            saveScreenshot(app, named: "Put back asked on an older look")
        }
        XCTAssertNil(try poll(look(1), key: key).cacheReturn?.choice, "Nothing is sent for the older question.")
        XCTAssertNil(try poll(look(1), key: key).cacheReturn?.choice)
        try withDashboardUpdates(look(1), key: key, rejectLoungeReplies: true) {
            app.buttons["cache-putback-1"].tap()
            XCTAssertTrue(app.buttons["cache-putback-confirm"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["cache-putback-changed"].exists, "A new question ends the notice.")
            app.buttons["cache-putback-confirm"].firstMatch.tap()
            XCTAssertTrue(app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "cache-folder-1",
                                      "Asking your Mac to put it back")).firstMatch.waitForExistence(timeout: 5))
        }
        XCTAssertEqual(try poll(look(1), key: key).cacheReturn?.choice,
                       CacheReturnRequest.Choice(look: mac, generation: 1, indices: [1]))
    }

    /// What the iPhone sent about one moved folder, as the mock Mac's background polls saw it.
    private final class SecondReplies: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [CacheSecondReply] = []
        private var sentMoveOrPutBack = false
        func add(_ status: PhoneStatus) {
            lock.lock(); defer { lock.unlock() }
            if status.cacheAnswer != nil || status.cacheReturn?.choice != nil { sentMoveOrPutBack = true }
            if let second = status.cacheReturn?.second { replies.append(second) }
        }
        func answers(_ decision: UUID) -> [CacheSecondReply.Choice] {
            lock.lock(); defer { lock.unlock() }
            return replies.filter { $0.key.decision == decision && $0.choice != .status }.map(\.choice)
        }
        var anyAnswer: Bool {
            lock.lock(); defer { lock.unlock() }
            return replies.contains { $0.choice != .status }
        }
        /// A read-only lookup of the folder locations is expected. No choice or second status is needed.
        var sentChoiceOrStatus: Bool {
            lock.lock(); defer { lock.unlock() }
            return sentMoveOrPutBack || !replies.isEmpty
        }
    }

    private let movedRows: [CacheOutcome.Folder] = [.init(name: "target/debug/incremental/a", state: .moved),
                                                    .init(name: "target/debug/incremental/b", state: .moved)]

    /// Offered, approved and moved: what the Mac says after the move of both folders.
    private func moveBothFolders(_ app: XCUIApplication, key: Data, kept: [String]? = nil) throws -> CacheOffer {
        let base = cacheOffer()
        let offer = CacheOffer(id: base.id, target: base.target, revision: base.revision, project: base.project,
                               kind: base.kind, allocated: base.allocated, lastChanged: base.lastChanged,
                               expires: base.expires, secondsLeft: base.secondsLeft, keptByActivity: kept)
        let offering = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOffer: offer,
                               cacheShared: true)
        try withDashboardUpdates(offering, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.descendants(matching: .any)["cacheBoard"].waitForExistence(timeout: 5))
            saveScreenshot(app, named: "Folder review at opening")
            let approve = app.buttons["cache-approve"]
            for _ in 0..<8 where !(approve.exists && approve.isHittable) { app.swipeUp() }
            XCTAssertTrue(approve.isHittable)
            saveScreenshot(app, named: "Folder review choices")
            if let kept {
                let note = app.staticTexts["cache-kept-activity"]
                XCTAssertTrue(note.waitForExistence(timeout: 5))
                XCTAssertEqual(note.label, "Not offered from " + kept.joined(separator: ", ")
                               + ": you confirmed recent activity there.")
                saveScreenshot(app, named: "Build files kept for recent activity")
            }
            approve.tap()
            XCTAssertTrue(app.descendants(matching: .any)["cacheBoard"].waitForNonExistence(timeout: 5))
        }
        return offer
    }

    /// The Mac's question about the second folder, with its own decision, on its latest look.
    private func askingAbout(_ offer: CacheOffer, decision: UUID, look: UUID, generation: Int = 0,
                             secondsLeft: TimeInterval = 600, dark: Bool? = nil,
                             result: CacheSecondResult.State? = nil, delta: Int64? = nil) throws -> MacPoll {
        let moved = CacheOutcome(offer: offer.id, state: .moved, planned: 2, moved: 2, folders: movedRows)
        let view = CacheReturnView(offer: offer.id, look: look, generation: generation, inFlight: false,
                                   folders: movedRows)
        let request = CacheReturnRequest(offer: offer.id, target: offer.target, revision: offer.revision)
        let now = Date()
        let gate = try XCTUnwrap(CacheSecondGate(decision: decision, request: request, view: view, index: 1,
                                                 now: now, expires: now.addingTimeInterval(secondsLeft)))
        let question = gate.question(current: view, now: now)
        let done = try result.map { state in
            try XCTUnwrap(CacheSecondResult(matching: try XCTUnwrap(question).key, decision: decision, offer: offer.id,
                                            index: 1, state: state, verifiedDeltaBytes: delta))
        }
        guard let done else {
            return MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: dark,
                           phoneSharing: .receive, cacheOutcome: moved,
                           cacheShared: true,
                           cacheReturn: CacheReturnView(offer: offer.id, look: look, generation: generation,
                                                        inFlight: false, folders: movedRows, question: question))
        }
        // A result comes with the Mac's next look; a deleted folder is no longer where the Trash had it.
        var rows = movedRows
        if result == .completed { rows[1] = .init(name: rows[1].name, state: .unknown) }
        return MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOutcome: moved,
                       cacheShared: true,
                       cacheReturn: CacheReturnView(offer: offer.id, look: look, generation: generation + 1,
                                                    inFlight: false, folders: rows, secondResult: done))
    }

    /// After a move the Mac may ask about one moved folder on its own. The review names that one folder and says
    /// nothing else is deleted. Close and Not Now send nothing, Leave in Trash declines, Delete Permanently approves
    /// once, and a lost reply or a new connection only asks for the result. The result shows only what the Mac measured
    /// on that volume. The offer also says which chosen folder was kept for the user's confirmed recent activity.
    func testOneMovedFolderIsDecidedSeparatelyAndOnlyOnce() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = try moveBothFolders(app, key: key, kept: ["Birch"])
        let seen = SecondReplies()
        let look = UUID()
        let first = UUID()
        try withDashboardUpdates(try askingAbout(offer, decision: first, look: look), key: key,
                                 rejectLoungeReplies: true, observe: seen.add) {
            openBox("cache-result", app)
            XCTAssertTrue(app.descendants(matching: .any)["cacheOutcomeBoard"].waitForExistence(timeout: 5))
            let review = app.buttons["cache-second-review"]
            XCTAssertTrue(review.waitForExistence(timeout: 8))
            XCTAssertEqual(review.label, "Review permanent deletion of Folder 2 of 2 · target/debug/incremental/b")
            XCTAssertTrue(app.staticTexts["cache-second-time"].isHittable)
            saveScreenshot(app, named: "One more choice")
            review.tap()
            let folder = app.staticTexts["cache-second-folder"]
            XCTAssertTrue(folder.waitForExistence(timeout: 5))
            XCTAssertEqual(folder.label, "Folder 2 of 2 · target/debug/incremental/b")
            let clock = app.staticTexts["cache-second-review-time"]
            XCTAssertTrue(clock.isHittable)
            XCTAssertGreaterThanOrEqual(clock.frame.minY, folder.frame.maxY)
            XCTAssertLessThanOrEqual(clock.frame.maxY, app.staticTexts["cache-second-warning"].frame.minY)
            let options = app.staticTexts["cache-second-options"]
            XCTAssertTrue(options.label.contains("No answer is sent if you close, tap Not Now or let time run out."))
            XCTAssertTrue(options.label.contains("Close lets you reopen while time remains."))
            XCTAssertTrue(options.label.contains("Not Now hides this request"))
            XCTAssertTrue(app.staticTexts["cache-second-warning"].label.contains("No other folder will be deleted."))
            XCTAssertEqual(app.buttons["cache-second-confirm"].label,
                           "Permanently delete Folder 2 of 2 · target/debug/incremental/b and its contents")
            var bottom = app.staticTexts["cache-second-warning"].frame.maxY
            for id in ["cache-second-decline", "cache-second-postpone", "cache-second-confirm"] {
                let button = app.buttons[id]
                XCTAssertTrue(button.isHittable, id)
                XCTAssertGreaterThanOrEqual(button.frame.minY, bottom, id)
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.99, id)
                bottom = button.frame.maxY
            }
            saveScreenshot(app, named: "Permanent deletion review")
            // Closing is no answer.
            app.buttons["cache-second-close"].tap()
            XCTAssertTrue(folder.waitForNonExistence(timeout: 5))
            sleep(2)
            XCTAssertFalse(seen.anyAnswer, "Close sends nothing.")
            XCTAssertFalse(seen.sentChoiceOrStatus)
            // Not Now is no answer either, and puts the question away.
            XCTAssertTrue(review.waitForExistence(timeout: 5))
            review.tap()
            XCTAssertTrue(app.buttons["cache-second-postpone"].waitForExistence(timeout: 5))
            app.buttons["cache-second-postpone"].tap()
            XCTAssertTrue(folder.waitForNonExistence(timeout: 5))
            sleep(2)
            XCTAssertFalse(seen.anyAnswer, "Not Now sends nothing.")
            XCTAssertFalse(review.waitForExistence(timeout: 2), "Not Now keeps the same question out of this session.")
        }
        XCTAssertFalse(seen.sentChoiceOrStatus)
        // A new question: Leave in Trash declines it, once.
        let second = UUID()
        try withDashboardUpdates(try askingAbout(offer, decision: second, look: look), key: key,
                                 rejectLoungeReplies: true, observe: seen.add) {
            let review = app.buttons["cache-second-review"]
            XCTAssertTrue(review.waitForExistence(timeout: 8))
            review.tap()
            XCTAssertTrue(app.buttons["cache-second-decline"].waitForExistence(timeout: 5))
            app.buttons["cache-second-decline"].tap()
            sleep(3)
        }
        XCTAssertEqual(seen.answers(second), [.decline])
        XCTAssertEqual(seen.answers(first), [])
        // The Mac's result for it ends that question; nothing was deleted.
        try withDashboardUpdates(try askingAbout(offer, decision: second, look: look, result: .cancelled), key: key,
                                 rejectLoungeReplies: true, observe: seen.add) {
            let result = app.staticTexts["cache-second-result-1"]
            XCTAssertTrue(result.waitForExistence(timeout: 8))
            XCTAssertEqual(result.label, "Permanent deletion declined.")
        }
        XCTAssertEqual(seen.answers(second), [.decline], "Declined once, not again.")
        // Another question: Delete Permanently approves it, once. Later polls ask only for the result.
        let third = UUID()
        let asking = try askingAbout(offer, decision: third, look: look, generation: 1)
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true, observe: seen.add) {
            let review = app.buttons["cache-second-review"]
            XCTAssertTrue(review.waitForExistence(timeout: 8))
            review.tap()
            XCTAssertTrue(app.buttons["cache-second-confirm"].waitForExistence(timeout: 5))
            app.buttons["cache-second-confirm"].tap()
            sleep(3)
        }
        XCTAssertEqual(seen.answers(third), [.approvePermanently], "Approved once, a lost reply is never approved again.")
        XCTAssertEqual(seen.answers(second), [.decline])
        // A new connection after a pause: still only a lookup.
        sleep(6)
        let again = try poll(asking, key: key)
        XCTAssertNotEqual(again.cacheReturn?.second?.choice, .approvePermanently)
        XCTAssertNotEqual(again.cacheReturn?.second?.choice, .decline)
        // The Mac's result for that folder: only the change it measured on that volume.
        let done = try askingAbout(offer, decision: third, look: look, generation: 1, result: .completed,
                                   delta: 12_000_000)
        try withDashboardUpdates(done, key: key, rejectLoungeReplies: true, observe: seen.add) {
            let result = app.staticTexts["cache-second-result-1"]
            XCTAssertTrue(result.waitForExistence(timeout: 8))
            XCTAssertEqual(result.label,
                           "Permanently deleted. Measured change in free space on that volume: +12000000 bytes.")
            XCTAssertFalse(app.staticTexts["cache-second-result-0"].exists, "The other folder has no such result.")
            saveScreenshot(app, named: "Permanent deletion result")
        }
        XCTAssertEqual(seen.answers(third), [.approvePermanently])
    }

    /// The mock keeps offering the same decision as time runs out. Repeated polls cannot renew it.
    func testAnOpenDeletionReviewExpiresWithoutAnAnswer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = try moveBothFolders(app, key: key)
        let seen = SecondReplies()
        let look = UUID(), decision = UUID()
        let original = try askingAbout(offer, decision: decision, look: look, dark: true)
        let review = app.buttons["cache-second-review"]
        let clock = app.staticTexts["cache-second-review-time"]
        let folder = app.staticTexts["cache-second-folder"]
        let subject = "Folder 2 of 2 · target/debug/incremental/b"
        var frame = CGRect.null
        try withDashboardUpdates(original, key: key, rejectLoungeReplies: true, observe: seen.add) {
            openBox("cache-result", app)
            XCTAssertTrue(review.waitForExistence(timeout: 8))
            review.tap()
            XCTAssertTrue(clock.waitForExistence(timeout: 5))
            XCTAssertTrue(clock.label.contains("min"))
            frame = folder.frame
            XCTAssertEqual(folder.label, subject)
            saveScreenshot(app, named: "Review with minutes left in the dark room")
            let tick = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label != %@", clock.label),
                                                 object: clock)
            XCTAssertEqual(XCTWaiter.wait(for: [tick], timeout: 6), .completed)
            XCTAssertEqual(folder.frame, frame, "A tick must not move the subject.")
            XCTAssertTrue(app.buttons["cache-second-confirm"].isEnabled)
        }
        let short = try askingAbout(offer, decision: decision, look: look, secondsLeft: 8, dark: true)
        try withDashboardUpdates(short, key: key, rejectLoungeReplies: true, observe: seen.add) {
            let seconds = NSPredicate(format: "label ENDSWITH %@ AND NOT (label CONTAINS %@)", "sec left", "min")
            XCTAssertTrue(app.staticTexts.matching(identifier: "cache-second-review-time")
                .matching(seconds).firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(folder.exists, "Shortening the same question leaves its review open.")
            XCTAssertEqual(folder.label, subject)
            XCTAssertEqual(folder.frame, frame)
            saveScreenshot(app, named: "Same folder with seconds left in the dark room")
            XCTAssertTrue(app.staticTexts["cache-second-closed"].waitForExistence(timeout: 15))
            XCTAssertFalse(folder.exists)
            XCTAssertFalse(clock.exists)
            for id in ["cache-second-decline", "cache-second-postpone", "cache-second-confirm"] {
                XCTAssertFalse(app.buttons[id].exists, id)
            }
            saveScreenshot(app, named: "Expired deletion review")
            app.buttons["cache-second-close"].tap()
        }
        try withDashboardUpdates(original, key: key, rejectLoungeReplies: true, observe: seen.add) {
            XCTAssertFalse(review.waitForExistence(timeout: 2))
            XCTAssertFalse(app.staticTexts["cache-second-time"].exists)
        }
        XCTAssertFalse(seen.sentChoiceOrStatus)
        let final = try poll(original, key: key)
        XCTAssertNil(final.cacheReturn?.second)
        XCTAssertNil(final.cacheReturn?.choice)
        XCTAssertNil(final.cacheAnswer)
    }

    /// A new question can name the same folder. An open sheet still belongs to the original question.
    func testChangingTheQuestionEndsAnOpenDeletionReview() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = try moveBothFolders(app, key: key)
        let seen = SecondReplies()
        let look = UUID()
        try withDashboardUpdates(try askingAbout(offer, decision: UUID(), look: look), key: key,
                                 rejectLoungeReplies: true, observe: seen.add) {
            openBox("cache-result", app)
            let review = app.buttons["cache-second-review"]
            XCTAssertTrue(review.waitForExistence(timeout: 8))
            review.tap()
            XCTAssertTrue(app.buttons["cache-second-confirm"].waitForExistence(timeout: 5))
        }
        let replacement = try askingAbout(offer, decision: UUID(), look: look)
        try withDashboardUpdates(replacement, key: key, rejectLoungeReplies: true, observe: seen.add) {
            XCTAssertTrue(app.staticTexts["cache-second-closed"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["cache-second-review-time"].exists)
            XCTAssertFalse(app.staticTexts["cache-second-folder"].exists)
            for id in ["cache-second-decline", "cache-second-postpone", "cache-second-confirm"] {
                XCTAssertFalse(app.buttons[id].exists, id)
            }
            saveScreenshot(app, named: "Closed deletion review after a new question")
            app.buttons["cache-second-close"].tap()
            XCTAssertTrue(app.buttons["cache-second-review"].waitForExistence(timeout: 5))
        }
        XCTAssertFalse(seen.anyAnswer)
        XCTAssertFalse(seen.sentChoiceOrStatus)
        XCTAssertNil(try poll(replacement, key: key).cacheReturn?.second)
    }

    /// At the largest text size the review of one moved folder scrolls to its name, warning and all three choices.
    func testThePermanentDeletionReviewFitsTheLargestText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = try moveBothFolders(app, key: key)
        let seen = SecondReplies()
        try withDashboardUpdates(try askingAbout(offer, decision: UUID(), look: UUID()), key: key,
                                 rejectLoungeReplies: true, observe: seen.add) {
            openBox("cache-result", app)
            XCTAssertTrue(app.descendants(matching: .any)["cacheOutcomeBoard"].waitForExistence(timeout: 5))
            let review = app.buttons["cache-second-review"]
            for _ in 0..<8 where !(review.exists && review.isHittable) { app.swipeUp() }
            XCTAssertTrue(review.isHittable)
            review.tap()
            XCTAssertTrue(app.staticTexts["cache-second-folder"].waitForExistence(timeout: 5))
            saveScreenshot(app, named: "Permanent deletion review, largest text")
            let clock = app.staticTexts["cache-second-review-time"]
            reveal(clock, in: app)
            XCTAssertTrue(clock.isHittable)
            let warning = app.staticTexts["cache-second-warning"]
            XCTAssertTrue(warning.label.contains("You won’t be able to put it back."))
            for id in ["cache-second-decline", "cache-second-postpone", "cache-second-confirm"] {
                let button = app.buttons[id]
                for _ in 0..<8 where !(button.exists && button.isHittable) { app.swipeUp() }
                XCTAssertTrue(button.isHittable, id)
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.99, id)
            }
            saveScreenshot(app, named: "Permanent deletion choices, largest text")
            app.buttons["cache-second-close"].tap()
            XCTAssertTrue(app.staticTexts["cache-second-folder"].waitForNonExistence(timeout: 5))
            sleep(2)
        }
        XCTAssertFalse(seen.anyAnswer, "Only looking and closing sends nothing.")
        XCTAssertFalse(seen.sentChoiceOrStatus)
    }

    /// The first choice could not be saved on this iPhone: it is not sent, the board says so and keeps its buttons, and
    /// a relaunch has nothing to send. Only a new tap on the offer still open saves it, and then it is sent, also after
    /// a relaunch.
    func testAChoiceThatCouldNotBeSavedIsNotSentUntilChosenAgain() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-MacLoungeUITestCacheStorageFailsOnce",
                               "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = cacheOffer()
        let offering = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOffer: offer)
        try withDashboardUpdates(offering, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.buttons["cache-approve"].waitForExistence(timeout: 5))
            app.buttons["cache-approve"].tap()
            let notice = app.staticTexts["cache-unsaved"]
            XCTAssertTrue(notice.waitForExistence(timeout: 5), "The board says the choice was not saved.")
            XCTAssertTrue(notice.label.contains("wasn’t sent"))
            XCTAssertTrue(app.descendants(matching: .any)["cacheBoard"].exists, "The board stays open.")
            XCTAssertTrue(app.buttons["cache-approve"].exists && app.buttons["cache-keep"].exists,
                          "The user can choose again.")
            saveScreenshot(app, named: "Build files choice not saved")
            sleep(2)
        }
        XCTAssertNil(try poll(offering, key: key).cacheAnswer, "An unsaved choice is not sent.")
        XCTAssertNil(try poll(offering, key: key).cacheAnswer, "Nor on a later reply.")
        // A relaunch has nothing to send either. The next write fails once again in this run.
        app.terminate()
        app.launch()
        XCTAssertNil(try poll(offering, key: key).cacheAnswer, "A relaunch sends nothing that was not saved.")
        try withDashboardUpdates(offering, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.buttons["cache-approve"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["cache-unsaved"].exists, "Nothing is told about a tap before the relaunch.")
            app.buttons["cache-approve"].tap()
            XCTAssertTrue(app.staticTexts["cache-unsaved"].waitForExistence(timeout: 5))
            // The disk works again: the user's new tap is saved and sent.
            app.buttons["cache-approve"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["cacheBoard"].waitForNonExistence(timeout: 5))
        }
        let sent = CacheAnswer(offer: offer.id, target: offer.target, revision: offer.revision, approve: true)
        XCTAssertEqual(try poll(offering, key: key).cacheAnswer, sent)
        app.terminate()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let working = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive,
                              cacheOutcome: CacheOutcome(offer: offer.id, state: .working))
        XCTAssertEqual(try poll(working, key: key).cacheAnswer, sent, "The saved answer goes on after a relaunch.")
    }

    /// Keep sends a keep for the offer as shown; an offer the Mac took back, or whose time ran out, has no buttons and
    /// sends nothing.
    func testKeepAndAnOfferThatIsGoneOrLateSendNoMove() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let first = cacheOffer()
        let offering = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOffer: first)
        let withdrawn = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive)
        try withDashboardUpdates(offering, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.buttons["cache-approve"].waitForExistence(timeout: 5))
        }
        // Taken back on the Mac while the board is open: the board stays and says so, with nothing to choose.
        try withDashboardUpdates(withdrawn, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.staticTexts["cache-closed"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["cache-approve"].exists)
            XCTAssertFalse(app.buttons["cache-keep"].exists)
            saveScreenshot(app, named: "Build files taken back")
            app.buttons["cache-close"].tap()
        }
        XCTAssertNil(try poll(withdrawn, key: key).cacheAnswer)

        let late = cacheOffer(secondsLeft: 10)
        let lateOffer = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOffer: late)
        try withDashboardUpdates(lateOffer, key: key, rejectLoungeReplies: true) {
            // Straight from the box, before the time runs out.
            openBox("cache-review", app, wait: 0)
            XCTAssertTrue(app.buttons["cache-approve"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["cache-closed"].waitForExistence(timeout: 14), "The buttons go when the time runs out.")
            XCTAssertFalse(app.buttons["cache-approve"].exists)
            app.buttons["cache-close"].tap()
        }
        XCTAssertNil(try poll(lateOffer, key: key).cacheAnswer)

        let second = cacheOffer()
        let again = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, cacheOffer: second)
        try withDashboardUpdates(again, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.buttons["cache-keep"].waitForExistence(timeout: 5))
            app.buttons["cache-keep"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["cacheBoard"].waitForNonExistence(timeout: 5))
        }
        XCTAssertEqual(try poll(again, key: key).cacheAnswer,
                       CacheAnswer(offer: second.id, target: second.target, revision: second.revision, approve: false))
        let kept = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive,
                           cacheOutcome: CacheOutcome(offer: second.id, state: .kept))
        XCTAssertNil(try poll(kept, key: key).cacheAnswer)
        // An outcome for an offer this iPhone never answered is not shown.
        let other = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive,
                            cacheOutcome: CacheOutcome(offer: UUID(), state: .moved, planned: 1, moved: 1))
        try withDashboardUpdates(other, key: key, rejectLoungeReplies: true) {
            openBox("cache-result", app)
            XCTAssertTrue(app.descendants(matching: .any)["cacheOutcomeBoard"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["cache-outcome-0"].label, "Kept. Nothing moved.")
        }
    }

    private func openWand(_ id: String, _ app: XCUIApplication) {
        let review = app.buttons[id]
        if !review.waitForExistence(timeout: 20) { app.buttons["signalWand"].tap() }
        if review.waitForExistence(timeout: 3) { review.tap() }
    }

    /// The cat asks once which projects MacLounge may read, says what is read and what never is, and sends only what
    /// the user chose, for the Mac's question, until the Mac reports it.
    func testTheCatAsksWhichProjectsToReadAndSendsOnlyTheChoice() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                             projectQuestion: projectQuestion())
        XCTAssertNil(try poll(asking, key: key).projectAnswer, "Nothing is chosen before the user chooses.")
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openWand("projects-review", app)
            let board = app.descendants(matching: .any)["projectsBoard"]
            XCTAssertTrue(board.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["It never reads code, changes, commit messages, conversations, passwords or files."].exists)
            let toggles = app.switches.matching(identifier: "project-toggle")
            XCTAssertEqual(toggles.count, 2)
            XCTAssertEqual(toggles.element(boundBy: 0).value as? String, "0", "Nothing is on until the user turns it on.")
            XCTAssertFalse(app.buttons["projects-read"].isEnabled)
            saveScreenshot(app, named: "Projects to read")
            toggles.element(boundBy: 0).switches.firstMatch.tap()
            saveScreenshot(app, named: "Scope selected")
            app.buttons["projects-read"].tap()
            XCTAssertTrue(board.waitForNonExistence(timeout: 5))
            XCTAssertFalse(app.buttons["projects-review"].waitForExistence(timeout: 3), "Asked once.")
        }
        let sent = try XCTUnwrap(try poll(asking, key: key).projectAnswer)
        XCTAssertEqual(sent.reading, [atlas.id])
        XCTAssertEqual(sent.question, projectQuestion().id)
        XCTAssertEqual(try poll(asking, key: key).projectAnswer, sent, "The same answer until the Mac reports it.")
        let saved = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                            projectQuestion: projectQuestion(reading: [atlas.id], asking: []),
                            projectReceipt: SharingReceipt(id: sent.id, saved: true))
        XCTAssertNil(try poll(saved, key: key).projectAnswer)
        try withDashboardUpdates(saved, key: key, rejectLoungeReplies: true) {
            XCTAssertFalse(app.buttons["projects-review"].waitForExistence(timeout: 8))
            openManagementPage("Settings", in: app)
            let summary = app.staticTexts["projects-summary"]
            XCTAssertTrue(summary.waitForExistence(timeout: 5))
            XCTAssertEqual(summary.label, "MacLounge reads when commits were made, and by whom, in: Atlas")
            saveScreenshot(app, named: "Projects in Settings")
            // Turned off from Settings: an empty choice is a real answer.
            app.buttons["projects-choose"].tap()
            XCTAssertTrue(app.buttons["projects-none"].waitForExistence(timeout: 5))
            app.buttons["projects-none"].tap()
        }
        let off = try XCTUnwrap(try poll(saved, key: key).projectAnswer)
        XCTAssertEqual(off.reading, [])
        XCTAssertNotEqual(off.id, sent.id)
        // Reading was stopped on the Mac before this answer arrived: the Mac asks a new question, and the answer to
        // the old one is dropped instead of sent again.
        let stopped = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                              projectQuestion: ProjectQuestion(id: UUID(uuidString: "4F2D0C1A-0000-4000-8000-00000000C3B1")!,
                                                               projects: [atlas, birch], reading: [], asking: []))
        XCTAssertNil(try poll(stopped, key: key).projectAnswer)
    }

    func testAnOpenCacheOfferCannotSurviveAPausedProjectChoice() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offer = cacheOffer()
        let token = UUID()
        func update(_ reading: Bool, _ question: UUID, _ card: CacheOffer?) -> MacPoll {
            MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, sharingRevision: token,
                    projectQuestion: .init(id: question, projects: [atlas], reading: reading ? [atlas.id] : [],
                                           asking: [], unsaved: !reading, paused: !reading),
                    cacheOffer: card, cacheShared: true)
        }
        try withDashboardUpdates(update(true, UUID(), offer), key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.buttons["cache-approve"].waitForExistence(timeout: 5))
            saveScreenshot(app, named: "Cache offer before reading paused")
        }
        // Even a leftover card in this poll cannot override the Mac's paused state.
        let paused = update(false, UUID(), offer)
        try withDashboardUpdates(paused, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.staticTexts["cache-closed"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["cache-approve"].exists)
            saveScreenshot(app, named: "Project paused with earlier offer open")
        }
        XCTAssertNil(try poll(paused, key: key).cacheAnswer)
        let fresh = cacheOffer()
        let next = update(true, UUID(), fresh)
        try withDashboardUpdates(next, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.staticTexts["cache-closed"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["cache-approve"].exists)
            app.buttons["cache-close"].tap()
        }
        XCTAssertNil(try poll(next, key: key).cacheAnswer)
        try withDashboardUpdates(next, key: key, rejectLoungeReplies: true) {
            openBox("cache-review", app)
            XCTAssertTrue(app.buttons["cache-keep"].waitForExistence(timeout: 5))
            saveScreenshot(app, named: "Fresh offer after choosing projects again")
            app.buttons["cache-keep"].tap()
        }
        XCTAssertEqual(try poll(next, key: key).cacheAnswer,
                       CacheAnswer(offer: fresh.id, target: fresh.target, revision: fresh.revision, approve: false))
    }

    /// The Mac could not save a choice. Settings says what is read now and that it is not saved, and the user chooses
    /// again for the Mac's new question.
    func testAnUnsavedProjectChoiceIsShownAndCanBeChosenAgain() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let retry = UUID(uuidString: "4F2D0C1A-0000-4000-8000-00000000C3B2")!
        let unsaved = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                              projectQuestion: ProjectQuestion(id: retry, projects: [atlas, birch], reading: [],
                                                               asking: [], unsaved: true))
        try withDashboardUpdates(unsaved, key: key, rejectLoungeReplies: true) {
            openManagementPage("Settings", in: app)
            let summary = app.staticTexts["projects-summary"]
            XCTAssertTrue(summary.waitForExistence(timeout: 5))
            XCTAssertEqual(summary.label, "MacLounge reads no projects.")
            let warning = app.staticTexts["projects-unsaved"]
            XCTAssertTrue(warning.waitForExistence(timeout: 5), "The Mac's unsaved state is shown without a receipt.")
            XCTAssertTrue(warning.label.contains("your previous choice may return"))
            saveScreenshot(app, named: "Project choice not saved")
            app.buttons["projects-choose"].tap()
            let toggles = app.switches.matching(identifier: "project-toggle")
            XCTAssertTrue(toggles.element(boundBy: 1).waitForExistence(timeout: 5))
            XCTAssertEqual(toggles.element(boundBy: 1).value as? String, "0")
            toggles.element(boundBy: 1).switches.firstMatch.tap()
            app.buttons["projects-read"].tap()
        }
        let sent = try XCTUnwrap(try poll(unsaved, key: key).projectAnswer)
        XCTAssertEqual(sent.question, retry, "The new choice answers the Mac's new question.")
        XCTAssertEqual(sent.reading, [birch.id])
    }

    /// Closing the question sends nothing; the wand opens it again and the bubble does not come back on its own.
    func testClosingTheProjectQuestionChoosesNothing() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                             projectQuestion: projectQuestion())
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openWand("projects-review", app)
            let close = app.buttons["projects-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            XCTAssertEqual(close.label, "Back to the room")
            close.tap()
            XCTAssertTrue(app.descendants(matching: .any)["projectsBoard"].waitForNonExistence(timeout: 5))
            XCTAssertFalse(app.descendants(matching: .any)["catBubble"].waitForExistence(timeout: 8))
            app.buttons["signalWand"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["projectsBoard"].waitForExistence(timeout: 5),
                          "The wand opens the question.")
            app.buttons["projects-close"].tap()
        }
        XCTAssertNil(try poll(asking, key: key).projectAnswer, "Closing is no answer.")
    }

    private func memoryEntry(state: MemoryLine.State = .proposed, revision: Int = 1, suggestAgain: Bool = false)
        -> MemoryEntry
    {
        let line = MemoryLine(id: UUID(uuidString: "4F2D0C1A-0000-4000-8000-00000000C3B1")!,
                              key: .activity(project: "p-a000000000000001"), project: "p-a000000000000001",
                              text: "There was activity in Atlas in the last 14 days (people 0, agents 3, unknown 0).",
                              evidence: state == .deleted ? [] : (1...3).map {
                                  Evidence(id: "g\($0)", source: .git, at: Date(timeIntervalSince1970: 1_893_456_000))
                              },
                              state: state, corrected: nil, decidedAt: nil, suggestAgain: suggestAgain,
                              revision: revision)
        return MemoryEntry(line)
    }

    func testSettingsKeepsTheConfirmedLineUntilTheMacSavesItsDeletion() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let line = memoryEntry(state: .confirmed, revision: 2)
        let kept = MemoryView(card: nil, kept: [line], deleted: [])
        let current = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline, memory: kept)
        let remove = app.buttons["memory-kept-delete"]
        let notice = app.staticTexts["memory-unsaved"]
        try withDashboardUpdates(current, key: key, rejectLoungeReplies: true) {
            openManagementPage("Settings", in: app)
            XCTAssertTrue(remove.waitForExistence(timeout: 5))
            remove.tap()
        }
        let first = try XCTUnwrap(try poll(current, key: key).memoryAnswer)
        XCTAssertEqual(first.action, .delete)
        let failed = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                             memory: kept, memoryReceipt: .init(id: first.id, saved: false))
        XCTAssertNil(try poll(failed, key: key).memoryAnswer)
        try withDashboardUpdates(failed, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(notice.waitForExistence(timeout: 5))
            XCTAssertTrue(notice.label.contains("couldn’t save"))
            XCTAssertTrue(app.staticTexts[line.text].exists)
            XCTAssertTrue(remove.isEnabled)
            saveScreenshot(app, named: "Line retained until deletion is saved")
            remove.tap()
        }
        let second = try XCTUnwrap(try poll(failed, key: key).memoryAnswer)
        XCTAssertNotEqual(second.id, first.id)
        XCTAssertEqual(second.line, line.id)
        XCTAssertEqual(second.action, .delete)
        let saved = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                            memory: MemoryView(card: nil, kept: [], deleted: [memoryEntry(state: .deleted, revision: 3)]),
                            memoryReceipt: .init(id: second.id, saved: true))
        XCTAssertNil(try poll(saved, key: key).memoryAnswer)
        XCTAssertTrue(app.buttons["memory-suggest-again"].waitForExistence(timeout: 5))
        XCTAssertFalse(notice.exists)
        XCTAssertFalse(app.staticTexts[line.text].exists)
        saveScreenshot(app, named: "Deletion saved in Settings")
    }

    func testPausedProjectsRequireANewChoiceAndShowTheSavedRefusal() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let question = ProjectQuestion(id: UUID(), projects: [atlas, birch], reading: [], asking: [],
                                       unsaved: true, paused: true)
        let paused = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline, projectQuestion: question)
        let summary = app.staticTexts["projects-summary"]
        let notice = app.staticTexts["projects-paused"]
        try withDashboardUpdates(paused, key: key, rejectLoungeReplies: true) {
            openManagementPage("Settings", in: app)
            XCTAssertTrue(summary.waitForExistence(timeout: 5))
            XCTAssertEqual(summary.label, "MacLounge reads no projects.")
            reveal(notice, in: app)
            XCTAssertTrue(notice.label.contains("Read None"))
            XCTAssertFalse(app.staticTexts["projects-unsaved"].exists)
            saveScreenshot(app, named: "Reading paused after restart")
            app.buttons["projects-choose"].tap()
            let none = app.buttons["projects-none"]
            XCTAssertTrue(none.waitForExistence(timeout: 5))
            XCTAssertEqual(app.switches.matching(identifier: "project-toggle").element(boundBy: 0).value as? String, "0")
            none.tap()
        }
        let sent = try XCTUnwrap(try poll(paused, key: key).projectAnswer)
        XCTAssertEqual(sent.question, question.id)
        XCTAssertEqual(sent.reading, [])
        let saved = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                            projectQuestion: .init(id: UUID(), projects: [atlas, birch], reading: [], asking: [], unsaved: false),
                            projectReceipt: .init(id: sent.id, saved: true))
        XCTAssertNil(try poll(saved, key: key).projectAnswer)
        try withDashboardUpdates(saved, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.navigationBars["Settings"].exists)
            XCTAssertEqual(summary.label, "MacLounge reads no projects.")
            XCTAssertFalse(app.staticTexts["projects-unsaved"].exists)
            saveScreenshot(app, named: "Read None saved in the same Settings")
        }
    }

    func testADraftWaitsForTheSameMacAndOneTapAtLargestText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let card = memoryEntry()
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                             memory: MemoryView(card: card, kept: [], deleted: []))
        let field = app.descendants(matching: .any)["memory-fix-text"]
        let save = app.buttons["memory-fix-save"]
        let close = app.buttons["memory-close"]
        var draft: String?
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openWand("memory-review", app)
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            XCTAssertEqual(close.label, "Back to the room")
            XCTAssertEqual(app.staticTexts["memory-line"].label, card.text)
            saveScreenshot(app, named: "Large text line before editing")
            let fix = app.buttons["memory-fix"]
            reveal(fix, in: app)
            fix.tap()
            if !app.keyboards.firstMatch.waitForExistence(timeout: 2) {
                for _ in 0..<4 where !field.isHittable { app.swipeUp() }
                field.tap()
            }
            field.typeText("Draft")
            draft = field.value as? String
            XCTAssertTrue(draft?.contains("Draft") == true)
            saveScreenshot(app, named: "Large text draft and keyboard")
        }
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 12), .completed)
        XCTAssertEqual(field.value as? String, draft)
        XCTAssertTrue(close.isHittable && close.isEnabled)
        saveScreenshot(app, named: "Draft paused on the same Mac")
        XCTAssertNil(try poll(asking, key: key).memoryAnswer)
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: save)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
            XCTAssertEqual(field.value as? String, draft)
            XCTAssertTrue(save.isHittable)
            XCTAssertLessThanOrEqual(save.frame.maxY, keyboardTop(in: app))
            saveScreenshot(app, named: "Draft reconnected before save")
            save.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        }
        let sent = try XCTUnwrap(try poll(asking, key: key).memoryAnswer)
        XCTAssertEqual(sent.line, card.id)
        XCTAssertEqual(sent.text, draft)
        XCTAssertEqual(sent.action, .correct)
        XCTAssertEqual(try poll(asking, key: key).memoryAnswer?.id, sent.id)
        let saved = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                            memory: MemoryView(card: nil, kept: [], deleted: []),
                            memoryReceipt: SharingReceipt(id: sent.id, saved: true))
        XCTAssertNil(try poll(saved, key: key).memoryAnswer)
    }

    /// One line at a time, with how much it rests on; Fix sends the user's own words for the line as shown.
    func testALineIsFixedInTheUsersOwnWords() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let card = memoryEntry()
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                             memory: MemoryView(card: card, kept: [], deleted: []))
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openWand("memory-review", app)
            XCTAssertTrue(app.descendants(matching: .any)["memoryBoard"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["memory-line"].label, card.text)
            XCTAssertEqual(app.staticTexts["memory-evidence"].label, "From 3 records in git.")
            let expected = ["memory-line", "memory-evidence", "memory-confirm", "memory-fix", "memory-delete"]
            let order = app.descendants(matching: .any).allElementsBoundByIndex.map(\.identifier)
            XCTAssertEqual(order.filter(expected.contains), expected)
            saveScreenshot(app, named: "A line to check")
            app.buttons["memory-fix"].tap()
            let field = app.textViews["memory-fix-text"].exists ? app.textViews["memory-fix-text"]
                : app.textFields["memory-fix-text"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            // Where a tap leaves the cursor differs between runs, so put it after the last character and delete back
            // until the field holds nothing of the old line.
            for _ in 0..<3 {
                let current = (field.value as? String) ?? ""
                if current.isEmpty || current == field.placeholderValue { break }
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.95)).tap()
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
            }
            XCTAssertFalse(((field.value as? String) ?? "").contains(card.text))
            field.typeText("Only automated checks run in Atlas.")
            saveScreenshot(app, named: "Correction with keyboard")
            app.buttons["memory-fix-save"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["memoryBoard"].waitForNonExistence(timeout: 5))
        }
        let sent = try XCTUnwrap(try poll(asking, key: key).memoryAnswer)
        XCTAssertEqual(sent.action, .correct)
        XCTAssertEqual(sent.line, card.id)
        XCTAssertEqual(sent.revision, card.revision)
        XCTAssertEqual(sent.text, "Only automated checks run in Atlas.")
        let saved = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                            memory: MemoryView(card: nil, kept: [], deleted: []),
                            memoryReceipt: SharingReceipt(id: sent.id, saved: true))
        XCTAssertNil(try poll(saved, key: key).memoryAnswer)
    }

    /// Delete keeps the line from coming back; Settings lists it and Suggest Again asks for it once more.
    func testADeletedLineComesBackOnlyWhenTheUserAsks() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let card = memoryEntry()
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                             memory: MemoryView(card: card, kept: [], deleted: []))
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openWand("memory-review", app)
            XCTAssertTrue(app.buttons["memory-delete"].waitForExistence(timeout: 5))
            app.buttons["memory-delete"].tap()
        }
        let deleted = try XCTUnwrap(try poll(asking, key: key).memoryAnswer)
        XCTAssertEqual(deleted.action, .delete)
        let gone = memoryEntry(state: .deleted, revision: 2)
        let after = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                            memory: MemoryView(card: nil, kept: [], deleted: [gone]),
                            memoryReceipt: SharingReceipt(id: deleted.id, saved: true))
        XCTAssertNil(try poll(after, key: key).memoryAnswer)
        try withDashboardUpdates(after, key: key, rejectLoungeReplies: true) {
            XCTAssertFalse(app.buttons["memory-review"].waitForExistence(timeout: 8), "Nothing more to ask.")
            openManagementPage("Settings", in: app)
            let again = app.buttons["memory-suggest-again"]
            XCTAssertTrue(again.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts[card.text].exists, "A deleted line's words are not shown.")
            saveScreenshot(app, named: "Deleted lines in Settings")
            again.tap()
        }
        let asked = try XCTUnwrap(try poll(after, key: key).memoryAnswer)
        XCTAssertEqual(asked.action, .suggestAgain)
        XCTAssertEqual(asked.revision, 2)
    }

    /// The matching failed receipt ends each attempt. Only a fresh tap sends another answer.
    func testSettingsMemoryFailureNeedsANewChoiceAndNeverShowsDeletedWords() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let kept = memoryEntry(state: .confirmed)
        let deleted = memoryEntry(state: .deleted, revision: 2)
        let again = memoryEntry(state: .deleted, revision: 3, suggestAgain: true)
        let unsaved = app.staticTexts["memory-unsaved"]
        let sending = app.staticTexts["memory-sending"]
        let words = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", kept.text, kept.text)).firstMatch
        func report(_ line: MemoryEntry, _ receipt: SharingReceipt? = nil) -> MacPoll {
            let memory = MemoryView(card: nil, kept: line.state == .deleted ? [] : [line],
                                    deleted: line.state == .deleted ? [line] : [])
            return MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                           memory: memory, memoryReceipt: receipt)
        }
        func retry(_ line: MemoryEntry, button id: String, action: MemoryAnswer.Action) throws -> MemoryAnswer {
            let button = app.buttons[id]
            try withDashboardUpdates(report(line), key: key, rejectLoungeReplies: true) {
                reveal(button, in: app)
                XCTAssertTrue(button.isHittable)
                button.tap()
                XCTAssertTrue(sending.waitForExistence(timeout: 5))
                XCTAssertFalse(button.isEnabled)
            }
            let attempt = try XCTUnwrap(try poll(report(line), key: key).memoryAnswer)
            XCTAssertEqual(attempt.action, action)
            XCTAssertEqual(attempt.line, line.id)
            XCTAssertEqual(attempt.revision, line.revision)
            XCTAssertNil(attempt.text)
            let unrelated = report(line, SharingReceipt(id: UUID(), saved: false))
            XCTAssertEqual(try poll(unrelated, key: key).memoryAnswer, attempt)
            XCTAssertFalse(unsaved.exists)
            let failed = report(line, SharingReceipt(id: attempt.id, saved: false))
            XCTAssertNil(try poll(failed, key: key).memoryAnswer)
            let resent = OSAllocatedUnfairLock(initialState: false)
            try withDashboardUpdates(failed, key: key, rejectLoungeReplies: true, observe: { status in
                if status.memoryAnswer != nil { resent.withLock { $0 = true } }
            }) {
                XCTAssertTrue(unsaved.waitForExistence(timeout: 5))
                XCTAssertTrue(unsaved.isHittable)
                XCTAssertTrue(unsaved.label.contains("couldn’t save"))
                XCTAssertTrue(unsaved.label.contains("Choose again"))
                XCTAssertFalse(unsaved.label.contains(kept.text))
                XCTAssertFalse(sending.exists)
                XCTAssertTrue(button.isEnabled)
                if line.state == .deleted { XCTAssertFalse(words.exists) }
                saveScreenshot(app, named: "Settings not saved " + action.rawValue)
            }
            XCTAssertFalse(resent.withLock { $0 })
            XCTAssertNil(try poll(failed, key: key).memoryAnswer)
            try withDashboardUpdates(failed, key: key, rejectLoungeReplies: true) {
                reveal(button, in: app)
                button.tap()
                XCTAssertTrue(sending.waitForExistence(timeout: 5))
                XCTAssertFalse(unsaved.exists)
            }
            let next = try XCTUnwrap(try poll(failed, key: key).memoryAnswer)
            XCTAssertNotEqual(next.id, attempt.id)
            XCTAssertEqual(next.action, action)
            XCTAssertEqual(next.line, line.id)
            XCTAssertEqual(next.revision, line.revision)
            XCTAssertNil(next.text)
            return next
        }
        try withDashboardUpdates(report(kept), key: key, rejectLoungeReplies: true) {
            openManagementPage("Settings", in: app)
        }
        let removal = try retry(kept, button: "memory-kept-delete", action: .delete)
        // A receipt can also acknowledge an old revision. Only the Mac's list shows what changed.
        let acknowledged = report(kept, SharingReceipt(id: removal.id, saved: true))
        XCTAssertNil(try poll(acknowledged, key: key).memoryAnswer)
        try withDashboardUpdates(acknowledged, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(sending.waitForNonExistence(timeout: 5))
            XCTAssertFalse(unsaved.exists)
            XCTAssertTrue(app.buttons["memory-kept-delete"].exists)
            XCTAssertFalse(app.buttons["memory-suggest-again"].exists)
        }
        let removed = report(deleted, SharingReceipt(id: removal.id, saved: true))
        XCTAssertNil(try poll(removed, key: key).memoryAnswer)
        try withDashboardUpdates(removed, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.buttons["memory-suggest-again"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["memory-kept-delete"].exists)
            XCTAssertFalse(words.exists)
            XCTAssertFalse(unsaved.exists)
            XCTAssertFalse(sending.exists)
        }
        let request = try retry(deleted, button: "memory-suggest-again", action: .suggestAgain)
        let saved = report(again, SharingReceipt(id: request.id, saved: true))
        XCTAssertNil(try poll(saved, key: key).memoryAnswer)
        try withDashboardUpdates(saved, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.staticTexts["Will be suggested again when there is new evidence."].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["memory-suggest-again"].exists)
            XCTAssertFalse(words.exists)
            XCTAssertFalse(unsaved.exists)
            XCTAssertFalse(sending.exists)
            saveScreenshot(app, named: "Settings request to suggest again saved")
        }
    }

    /// The project question at the largest text: every sentence and both answers can be reached.
    func testTheProjectQuestionAtTheLargestText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let asking = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .decline,
                             projectQuestion: projectQuestion())
        try withDashboardUpdates(asking, key: key, rejectLoungeReplies: true) {
            openWand("projects-review", app)
            XCTAssertTrue(app.descendants(matching: .any)["projectsBoard"].waitForExistence(timeout: 5))
            saveScreenshot(app, named: "Projects to read, largest text")
            let none = app.buttons["projects-none"]
            for _ in 0..<8 where !none.isHittable { app.swipeUp() }
            XCTAssertTrue(none.isHittable)
            saveScreenshot(app, named: "Projects to read, largest text, end")
            none.tap()
        }
        XCTAssertEqual(try poll(asking, key: key).projectAnswer?.reading, [])
    }

    private func announcedLines(_ app: XCUIApplication) -> [String] {
        let said = app.descendants(matching: .any)["catAnnounced"].value as? String ?? ""
        return said.isEmpty ? [] : said.components(separatedBy: " | ")
    }

    /// VoiceOver comes on while the bubble counts down to closing: the bubble stays open.
    func testTurningVoiceOverOnKeepsTheBubbleOpen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestVoiceOverAfter", "3"]
        app.launch()
        let key = try registerTestMac(in: app)
        let bubble = app.descendants(matching: .any)["catBubble"]
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision")),
                                 key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(catValue(app, contains: "on the TV, telling", timeout: 20))
            XCTAssertTrue(bubble.waitForExistence(timeout: 2))
            Thread.sleep(forTimeInterval: 12)
            XCTAssertTrue(bubble.exists, "Still open well past the 9 seconds it closes after without VoiceOver.")
        }
    }

    /// Review opened and closed again: the same words are not said twice. Words that change for the same request are.
    func testReopeningReviewDoesNotRepeatTheCatsWords() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestVoiceOverOn", "-MacLoungeUITestRecordAnnouncements"]
        app.launch()
        let key = try registerTestMac(in: app)
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision")),
                                 key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(catValue(app, contains: "on the TV, telling", timeout: 20))
            XCTAssertTrue(app.buttons["team-review"].waitForExistence(timeout: 3))
            XCTAssertEqual(announcedLines(app).count, 1, announcedLines(app).joined(separator: " | "))
            app.buttons["team-review"].tap()
            XCTAssertTrue(app.buttons["team-close"].waitForExistence(timeout: 5))
            app.buttons["team-close"].tap()
            XCTAssertTrue(app.buttons["signalWand"].waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 3)
            XCTAssertEqual(announcedLines(app).count, 1, "Said once: " + announcedLines(app).joined(separator: " | "))
        }
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("pending_undo")),
                                 key: key, rejectLoungeReplies: true) {
            let changed = NSPredicate { _, _ in self.announcedLines(app).count == 2 }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: changed, object: nil)], timeout: 8),
                           .completed, announcedLines(app).joined(separator: " | "))
            XCTAssertTrue(announcedLines(app).last?.contains("You approved it. You can still undo it.") == true,
                          announcedLines(app).joined(separator: " | "))
        }
    }

    /// A page over the room: the cat's words wait for the room to show again, and so does the time the bubble stays.
    func testAPageOverTheRoomHoldsTheCatsWordsAndTheirTime() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestRecordAnnouncements"]
        app.launch()
        let key = try registerTestMac(in: app)
        let page = app.navigationBars["Mac Storage"]
        // The Mac shares disk space with no notice, so Disk Free opens Mac Storage.
        let disk = MacStorage(notice: nil, reply: nil, noticeAge: nil, reviewID: UUID())
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, storage: disk), key: key) {
            XCTAssertTrue(app.buttons["diskFree"].waitForExistence(timeout: 8))
            app.buttons["diskFree"].tap()
            XCTAssertTrue(page.waitForExistence(timeout: 5))
        }
        let bubble = app.descendants(matching: .any)["catBubble"]
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, storage: disk,
                                         loungeCard: teamCard("awaiting_decision")),
                                 key: key, rejectLoungeReplies: true) {
            // Longer than the cat takes to climb and the bubble stays.
            Thread.sleep(forTimeInterval: 14)
            closeManagementPage("Mac Storage", in: app)
            XCTAssertTrue(bubble.waitForExistence(timeout: 8), "The cat speaks once the room shows again.")
            let shownAt = Date()
            Thread.sleep(forTimeInterval: 4)
            XCTAssertTrue(bubble.exists, "The bubble's time starts when the room shows again.")
            XCTAssertEqual(announcedLines(app), [], "VoiceOver is off: nothing is said, so nothing counts as said.")
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: bubble)
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 12), .completed, "It still closes on its own.")
            XCTAssertGreaterThan(Date().timeIntervalSince(shownAt), 7, "Counted from the room showing again.")
        }
    }

    /// With VoiceOver on, a page over the room holds the cat's words until the room shows again, and says them once.
    func testAPageOverTheRoomHoldsTheCatsWordsForVoiceOver() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestVoiceOverOn", "-MacLoungeUITestRecordAnnouncements"]
        app.launch()
        let key = try registerTestMac(in: app)
        let page = app.navigationBars["Mac Storage"]
        let disk = MacStorage(notice: nil, reply: nil, noticeAge: nil, reviewID: UUID())
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, storage: disk), key: key) {
            XCTAssertTrue(app.buttons["diskFree"].waitForExistence(timeout: 8))
            app.buttons["diskFree"].tap()
            XCTAssertTrue(page.waitForExistence(timeout: 5))
        }
        let bubble = app.descendants(matching: .any)["catBubble"]
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, storage: disk,
                                         loungeCard: teamCard("awaiting_decision")),
                                 key: key, rejectLoungeReplies: true) {
            Thread.sleep(forTimeInterval: 14)
            XCTAssertEqual(announcedLines(app), [], "Nothing said under the page.")
            closeManagementPage("Mac Storage", in: app)
            XCTAssertTrue(bubble.waitForExistence(timeout: 8), "The cat speaks once the room shows again.")
            let said = NSPredicate { _, _ in self.announcedLines(app).count == 1 }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: said, object: nil)], timeout: 5),
                           .completed, announcedLines(app).joined(separator: " | "))
            let lines = announcedLines(app)
            XCTAssertFalse(lines.contains { $0.hasPrefix("[covered]") }, "Nothing said under the page: " + lines.joined(separator: " | "))
        }
    }

    /// A deadline that passed before the card arrived: nothing to decide, so no wand, no words and nothing sent.
    func testPassedDecisionDeadlineOffersNoChoice() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let late = teamCard("awaiting_decision",
                            fields: ["expires_at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))])
        let update = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: late)
        try withDashboardUpdates(update, key: key) {
            XCTAssertTrue(app.buttons["loungeCat"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["signalWand"].waitForExistence(timeout: 3))
            XCTAssertFalse(app.descendants(matching: .any)["catBubble"].exists)
            XCTAssertFalse(app.buttons["team-review"].exists)
            XCTAssertFalse(catValue(app, contains: "on the TV", timeout: 3), "The cat does not climb for it.")
            saveScreenshot(app, named: "Decision deadline passed")
        }
        XCTAssertNil(try poll(update, key: key).loungeReply)
    }

    /// The choices belong to the request the user opened. Another request, or a new version of it, needs its own Review.
    func testOpenDecisionDoesNotChooseForAChangedRequest() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        func update(_ card: LoungeCard) -> MacPoll { MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card) }
        let opened = teamCard("awaiting_decision")
        let other = teamCard("awaiting_decision", id: "team:other")
        let newer = teamCard("awaiting_decision", version: "3", digest: "review-3-new",
                             fields: ["Change": "2026-12-22 → 2026-12-30"])
        for (name, changed) in [("another request", other), ("a new version", newer)] {
            try withDashboardUpdates(update(opened), key: key) {
                openTeamReview(app)
                XCTAssertTrue(app.buttons["team-approve"].waitForExistence(timeout: 5), name)
            }
            let changedUpdate = update(changed)
            try withDashboardUpdates(changedUpdate, key: key) {
                let notice = app.descendants(matching: .any)["team-changed"]
                XCTAssertTrue(notice.waitForExistence(timeout: 5), name)
                XCTAssertFalse(app.buttons["team-approve"].exists, name)
                XCTAssertFalse(app.buttons["team-reject"].exists, name)
                saveScreenshot(app, named: "Request changed: " + name)
            }
            XCTAssertNil(try poll(changedUpdate, key: key).loungeReply, name)
            let close = app.buttons["team-close"]
            if close.exists { close.tap() }
        }
    }

    /// Approved, then back in the room during the undo time: the wand stays and the cat says the approval can still be
    /// undone, and Review reaches Undo. Once the change is saved the wand goes up and the cat comes down.
    func testApprovalKeepsUndoInTheRoomUntilTheChangeIsSaved() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision"))
        try withDashboardUpdates(offered, key: key) {
            openTeamReview(app)
            XCTAssertTrue(app.buttons["team-approve"].waitForExistence(timeout: 5))
            app.buttons["team-approve"].tap()
        }
        _ = try poll(offered, key: key)
        let bubble = app.descendants(matching: .any)["catBubble"]
        let wand = app.buttons["signalWand"]
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("pending_undo")),
                                 key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.buttons["team-revoke"].waitForExistence(timeout: 5))
            app.buttons["team-close"].tap()
            XCTAssertTrue(wand.waitForExistence(timeout: 5), "The wand stays while Undo is possible.")
            if !bubble.waitForExistence(timeout: 3) { wand.tap() }
            XCTAssertTrue(bubble.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["You approved it. You can still undo it."].exists)
            XCTAssertFalse(app.staticTexts["A request needs your decision."].exists, "The decision is already made.")
            saveScreenshot(app, named: "Undo time in the room")
            app.buttons["team-review"].tap()
            XCTAssertTrue(app.buttons["team-revoke"].waitForExistence(timeout: 5), "Review reaches Undo.")
            app.buttons["team-close"].tap()
        }
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("verified")),
                                 key: key, rejectLoungeReplies: true) {
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: wand)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "No wand once the change is saved.")
            XCTAssertFalse(bubble.exists)
            XCTAssertFalse(app.staticTexts["A request needs your decision."].exists)
            XCTAssertTrue(catValue(app, contains: "resting", timeout: 20), "The cat comes down.")
            saveScreenshot(app, named: "Room after the change was saved")
        }
    }

    /// Rejected: the board says nothing changed, and the room behind it has no wand and no words from the cat.
    func testRejectionLeavesTheRoomQuiet() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision"))
        try withDashboardUpdates(offered, key: key) {
            openTeamReview(app)
            XCTAssertTrue(app.buttons["team-reject"].waitForExistence(timeout: 5))
            app.buttons["team-reject"].tap()
        }
        _ = try poll(offered, key: key)
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("denied")),
                                 key: key, rejectLoungeReplies: true) {
            let back = app.buttons["team-back"]
            XCTAssertTrue(back.waitForExistence(timeout: 5), "The board shows the result.")
            let wandGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                     object: app.buttons["signalWand"])
            XCTAssertEqual(XCTWaiter.wait(for: [wandGone], timeout: 5), .completed, "The wand goes up behind the board.")
            back.tap()
            XCTAssertFalse(app.descendants(matching: .any)["catBubble"].waitForExistence(timeout: 2))
            XCTAssertFalse(app.staticTexts["A request needs your decision."].exists)
            XCTAssertTrue(catValue(app, contains: "resting", timeout: 20), "The cat comes down.")
            saveScreenshot(app, named: "Room after rejecting")
        }
    }

    /// The deadline passes with no new card from the Mac: the open board drops its choices, and in the room the wand
    /// goes up, at that time.
    func testDeadlinePassingWithNoNewCardEndsTheChoice() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        func soon(_ id: String, in seconds: TimeInterval) -> MacPoll {
            let at = ISO8601DateFormatter().string(from: Date().addingTimeInterval(seconds))
            return MacPoll(metrics: loungeMetrics, receipt: nil,
                           loungeCard: teamCard("awaiting_decision", id: id, fields: ["expires_at": at]))
        }
        // Open: the choices go away and the board says the time has passed.
        try withDashboardUpdates(soon("team:open", in: 14), key: key, rejectLoungeReplies: true) {
            openTeamReview(app)
            XCTAssertTrue(app.buttons["team-approve"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.descendants(matching: .any)["team-expired"].waitForExistence(timeout: 20))
            XCTAssertFalse(app.buttons["team-approve"].exists)
            XCTAssertFalse(app.buttons["team-reject"].exists)
            saveScreenshot(app, named: "Deadline passed while open")
            app.buttons["team-back"].tap()
            XCTAssertFalse(app.buttons["signalWand"].waitForExistence(timeout: 2))
        }
        // In the room: the wand goes up.
        try withDashboardUpdates(soon("team:room", in: 12), key: key, rejectLoungeReplies: true) {
            let wand = app.buttons["signalWand"]
            XCTAssertTrue(wand.waitForExistence(timeout: 5))
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: wand)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 20), .completed, "The wand goes up at the deadline.")
            XCTAssertFalse(app.descendants(matching: .any)["catBubble"].exists)
            XCTAssertTrue(catValue(app, contains: "resting", timeout: 20))
            saveScreenshot(app, named: "Room after the deadline")
        }
    }

    /// Opens the waiting decision from the cat's bubble, after reopening the bubble with the wand if it has closed.
    private func openTeamReview(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let review = app.buttons["team-review"]
        if !review.waitForExistence(timeout: 3) {
            let wand = app.buttons["signalWand"]
            XCTAssertTrue(wand.waitForExistence(timeout: 5), file: file, line: line)
            wand.tap()
            // Before the cat arrives the wand opens the decision itself; after, it opens the bubble again.
            if app.descendants(matching: .any)["teamBoard"].waitForExistence(timeout: 3) { return }
        }
        XCTAssertTrue(review.waitForExistence(timeout: 5), file: file, line: line)
        review.tap()
    }

    private func catValue(_ app: XCUIApplication, contains text: String, timeout: TimeInterval) -> Bool {
        let cat = app.buttons["loungeCat"]
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: cat)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    /// A waiting decision: the feather comes down onto the TV, the cat climbs up and tells about it, and comes down
    /// when the request ends. Every part opens the request before the cat arrives too.
    private func walkFishingWand(dark: Bool, name: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-MacLoungeUITestVoiceOverOn", "-MacLoungeUITestRecordAnnouncements"]
        app.launch()
        let key = try registerTestMac(in: app)
        let card = teamCard("awaiting_decision")
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card, darkAppearance: dark)
        let bubble = app.descendants(matching: .any)["catBubble"]
        let cat = app.buttons["loungeCat"]
        let announced = app.descendants(matching: .any)["catAnnounced"]
        /// The bubble and the announcement come only with the cat on its spot.
        func nothingSaidBeforeTheCat(_ moment: String) {
            guard !(cat.value as? String ?? "").contains("telling") else { return }
            XCTAssertFalse(bubble.exists, "No bubble before the cat arrives: " + moment)
            XCTAssertFalse(app.buttons["team-review"].exists, moment)
            XCTAssertEqual(announced.value as? String ?? "", "", "Nothing announced before the cat arrives: " + moment)
        }
        try withDashboardUpdates(offered, key: key, rejectLoungeReplies: true) {
            let wand = app.buttons["signalWand"]
            XCTAssertTrue(wand.waitForExistence(timeout: 5))
            saveScreenshot(app, named: name + " 1 feather coming down")
            nothingSaidBeforeTheCat("the feather comes down")
            XCTAssertTrue(wand.label.contains("Fishing wand"), wand.label)
            XCTAssertTrue((wand.value as? String ?? "").contains("A request is waiting for your decision"))
            XCTAssertGreaterThanOrEqual(wand.frame.width, 43.99)
            XCTAssertGreaterThanOrEqual(wand.frame.height, 43.99)
            XCTAssertFalse(app.staticTexts["loungeAnnouncement"].exists)
            Thread.sleep(forTimeInterval: 2.6)
            saveScreenshot(app, named: name + " 2 jumping up")
            nothingSaidBeforeTheCat("jumping up")
            XCTAssertTrue(catValue(app, contains: "on the TV, telling", timeout: 20), "The cat sits on the TV.")
            XCTAssertTrue(bubble.waitForExistence(timeout: 2), "The cat speaks once it is there.")
            saveScreenshot(app, named: name + " 3 speaking on the TV")
            let review = app.buttons["team-review"]
            XCTAssertTrue(review.isHittable)
            XCTAssertGreaterThanOrEqual(review.frame.height, 43.99)
            let said = announced.value as? String ?? ""
            XCTAssertTrue(said.hasPrefix("The cat is on the TV. A request needs your decision."), said)
            XCTAssertFalse(said.contains("|"), "Said once: " + said)
            XCTAssertFalse(bubble.frame.intersects(cat.frame), "The bubble leaves the cat in view.")
            XCTAssertGreaterThanOrEqual(bubble.frame.minY, 100, "The bubble stays below the header.")
            // The feathers hang clear of the bubble, the cat and the header's menu.
            XCTAssertFalse(wand.frame.intersects(bubble.frame), "The feathers stay outside the bubble.")
            // The cat's frame keeps room on its right to turn; its body is in the left part, and the feathers hang
            // right of it.
            XCTAssertGreaterThan(wand.frame.minX, cat.frame.midX + 30, "The feathers leave the cat in view: \(wand.frame) \(cat.frame)")
            let menu = app.buttons["Settings"]
            if menu.exists { XCTAssertGreaterThan(wand.frame.minY, menu.frame.maxY, "The feathers stay below the menu.") }
            for range in ["10 min", "30 min", "1 hr"] {
                XCTAssertFalse(bubble.frame.intersects(app.buttons[range].frame), "The TV's \(range) stays in reach.")
            }

            // A tap elsewhere closes the bubble; the wand stays, and a tap on it opens the bubble again.
            // The curtain on the left: nothing there to press.
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 20, dy: 230)).tap()
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: bubble)
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 3), .completed)
            XCTAssertTrue(wand.exists)
            saveScreenshot(app, named: name + " 4 closed, the wand stays")
            wand.tap()
            XCTAssertTrue(bubble.waitForExistence(timeout: 3))
            XCTAssertFalse(app.buttons["team-approve"].exists, "Reopening the bubble does not open the decision.")

            review.tap()
            XCTAssertTrue(app.buttons["team-approve"].waitForExistence(timeout: 5))
            XCTAssertTrue(catValue(app, contains: "on the TV", timeout: 2), "The cat stays up while the user decides.")
            let board = app.descendants(matching: .any)["teamBoard"]
            XCTAssertFalse(board.frame.intersects(cat.frame), "The board does not cover the cat.")
            saveScreenshot(app, named: name + " 5 deciding")
            app.buttons["team-close"].tap()
        }
        // The request ends: the wand goes up and the cat comes down to its cushion.
        let ended = MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: dark)
        try withDashboardUpdates(ended, key: key, rejectLoungeReplies: true) {
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                 object: app.buttons["signalWand"])
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
            XCTAssertFalse(app.descendants(matching: .any)["catBubble"].exists)
            XCTAssertTrue(catValue(app, contains: "resting", timeout: 20), "The cat comes down to its cushion.")
            saveScreenshot(app, named: name + " 6 after coming down")
        }
    }

    func testFishingWandCallsTheCatOntoTheTVLight() throws {
        try walkFishingWand(dark: false, name: "Wand light")
    }

    func testFishingWandCallsTheCatOntoTheTVDark() throws {
        try walkFishingWand(dark: true, name: "Wand dark")
    }

    /// Before the cat gets there, the feather, the cat and the box each open their page at once, without the bubble.
    func testSignalsOpenTheirPageBeforeTheCatArrives() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let bubble = app.descendants(matching: .any)["catBubble"]
        let cat = app.buttons["loungeCat"]
        for (id, touch) in [("team:wand", "signalWand"), ("team:cat", "loungeCat")] {
            let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision", id: id))
            try withDashboardUpdates(offered, key: key, rejectLoungeReplies: true) {
                XCTAssertTrue(app.buttons["signalWand"].waitForExistence(timeout: 5), id)
                XCTAssertFalse((cat.value as? String ?? "").contains("telling"), "The cat is still on its way: " + id)
                app.buttons[touch].tap()
                XCTAssertTrue(app.buttons["team-approve"].waitForExistence(timeout: 3), "Opens at once: " + touch)
                XCTAssertFalse(bubble.exists)
                app.buttons["team-close"].tap()
            }
            try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil), key: key) {
                XCTAssertTrue(catValue(app, contains: "resting", timeout: 25))
            }
        }
        let open = StorageNotice(id: UUID(), threshold: 15_000_000_000, resolved: false)
        let warning = MacPoll(metrics: loungeMetrics, receipt: nil,
                              storage: MacStorage(notice: open, reply: nil, noticeAge: 3600, reviewID: UUID()))
        try withDashboardUpdates(warning, key: key) {
            let box = app.buttons["signalBox"]
            XCTAssertTrue(box.waitForExistence(timeout: 5))
            XCTAssertFalse((cat.value as? String ?? "").contains("telling"), "The cat is still on its way to the box.")
            box.tap()
            XCTAssertTrue(app.navigationBars["Mac Storage"].waitForExistence(timeout: 3), "The box opens Mac Storage at once.")
            closeManagementPage("Mac Storage", in: app)
        }
    }

    /// One climb per request: the same request again, after it went away or after the app reopens, finds the cat
    /// already on the TV.
    func testTheSameRequestCallsTheCatOnce() throws {
        let app = XCUIApplication()
        let store = UUID().uuidString
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-MacLoungeUITestSignalStore", store]
        app.launch()
        let key = try registerTestMac(in: app)
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision"))
        try withDashboardUpdates(offered, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.buttons["signalWand"].waitForExistence(timeout: 5))
            XCTAssertFalse(catValue(app, contains: "on the TV", timeout: 1.5), "A new request: the cat climbs first.")
            XCTAssertTrue(catValue(app, contains: "on the TV", timeout: 20))
        }
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil), key: key) {
            XCTAssertTrue(catValue(app, contains: "resting", timeout: 20))
        }
        try withDashboardUpdates(offered, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.buttons["signalWand"].waitForExistence(timeout: 5))
            XCTAssertTrue(catValue(app, contains: "on the TV", timeout: 2), "Told before: the cat is already up.")
        }
        app.terminate()
        app.launch()
        _ = try pollAfterActivation(offered, key: key)
        try withDashboardUpdates(offered, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.buttons["signalWand"].waitForExistence(timeout: 8))
            XCTAssertTrue(catValue(app, contains: "on the TV", timeout: 2), "After reopening, the cat starts in place.")
            saveScreenshot(app, named: "Wand after reopening")
        }
    }

    /// Reduce Motion: the arrived pose and still things, at once.
    func testReduceMotionShowsTheCatAlreadyOnTheTV() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-MacLoungeUITestReduceMotion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision"))
        try withDashboardUpdates(offered, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.buttons["signalWand"].waitForExistence(timeout: 5))
            XCTAssertTrue(catValue(app, contains: "on the TV, telling", timeout: 2))
            XCTAssertTrue(app.descendants(matching: .any)["catBubble"].exists)
            saveScreenshot(app, named: "Wand with Reduce Motion")
        }
    }

    /// At the largest text the cat's words sit above the room at that size and do not close by themselves.
    func testTheCatsWordsStayAtTheLargestText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let offered = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: teamCard("awaiting_decision"))
        try withDashboardUpdates(offered, key: key, rejectLoungeReplies: true) {
            let review = app.buttons["team-review"]
            XCTAssertTrue(review.waitForExistence(timeout: 25))
            XCTAssertTrue(review.isHittable)
            saveScreenshot(app, named: "Wand largest text")
            Thread.sleep(forTimeInterval: 11)
            XCTAssertTrue(review.exists, "Not closed after the reading time at the largest text.")
            review.tap()
            XCTAssertTrue(app.buttons["team-approve"].waitForExistence(timeout: 5))
        }
    }

    /// Something to clean up: the box. With a decision too, the decision is told first and the box keeps its mark;
    /// when the disk recovers, the box is plain again.
    private func walkBox(dark: Bool, name: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        // A suggestion that is already old brings no visit to the Mac; it is told at home.
        let open = StorageNotice(id: UUID(), threshold: 15_000_000_000, resolved: false)
        func storage(_ notice: StorageNotice?) -> MacStorage {
            MacStorage(notice: notice, reply: nil, noticeAge: notice == nil ? nil : 3600, reviewID: UUID())
        }
        let warning = MacPoll(metrics: loungeMetrics, receipt: nil, storage: storage(open), darkAppearance: dark)
        try withDashboardUpdates(warning, key: key) {
            let box = app.buttons["signalBox"]
            XCTAssertTrue(box.waitForExistence(timeout: 5))
            XCTAssertTrue((box.value as? String ?? "").contains("needs cleaning up"))
            if !(app.buttons["loungeCat"].value as? String ?? "").contains("telling") {
                XCTAssertFalse(app.descendants(matching: .any)["catBubble"].exists, "No bubble before the cat is in the box.")
            }
            XCTAssertTrue(catValue(app, contains: "in the paper box, telling", timeout: 20))
            let bubble = app.descendants(matching: .any)["catBubble"]
            let cat = app.buttons["loungeCat"]
            XCTAssertTrue(bubble.exists)
            XCTAssertFalse(app.buttons["storageSignal"].exists, "The box carries the suggestion; the header has no second button for it.")
            XCTAssertFalse(bubble.frame.intersects(cat.frame), "The bubble leaves the cat in view: \(bubble.frame) \(cat.frame)")
            // Above the box, its tail toward the cat in it: clear of the box and its tag, and of the bowls' numbers.
            XCTAssertLessThanOrEqual(bubble.frame.maxY, box.frame.minY, "The bubble sits above the box.")
            XCTAssertGreaterThan(box.frame.minY - bubble.frame.maxY, -1)
            XCTAssertLessThan(box.frame.minY - bubble.frame.maxY, 48, "Near the box, not across the room: \(bubble.frame) \(box.frame)")
            XCTAssertTrue(bubble.frame.minX < box.frame.midX && box.frame.midX < bubble.frame.maxX,
                          "Over the box, where its tail points at the cat.")
            for bowl in ["cpuBowl", "memoryBowl"] where app.buttons[bowl].exists {
                XCTAssertFalse(bubble.frame.intersects(app.buttons[bowl].frame), "\(bowl) stays in view.")
            }
            XCTAssertFalse(bubble.frame.intersects(app.buttons["1 hr"].frame))
            XCTAssertFalse(bubble.frame.intersects(app.buttons["historyDisplay"].frame))
            saveScreenshot(app, named: name + " announcing at the box")
            app.buttons["boxReview"].tap()
            XCTAssertTrue(app.navigationBars["Mac Storage"].waitForExistence(timeout: 5))
            closeManagementPage("Mac Storage", in: app)
            // Disk Free returns to the drawer once the bubble closes.
            XCTAssertTrue(bubble.waitForNonExistence(timeout: 12))
            XCTAssertTrue(app.buttons["diskFree"].isHittable, "Disk Free is in reach once the bubble closes.")
            box.tap()
            if !app.navigationBars["Mac Storage"].waitForExistence(timeout: 3) { box.tap() }
            XCTAssertTrue(app.navigationBars["Mac Storage"].waitForExistence(timeout: 5), "The box opens Mac Storage.")
            closeManagementPage("Mac Storage", in: app)
        }
        let both = MacPoll(metrics: loungeMetrics, receipt: nil, storage: storage(open),
                           loungeCard: teamCard("awaiting_decision"), darkAppearance: dark)
        try withDashboardUpdates(both, key: key, rejectLoungeReplies: true) {
            XCTAssertTrue(app.buttons["signalWand"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["team-review"].waitForExistence(timeout: 25), "The decision is told first.")
            XCTAssertFalse(app.buttons["boxReview"].exists)
            XCTAssertTrue(app.buttons["signalBox"].exists, "The box keeps its mark.")
            XCTAssertTrue(catValue(app, contains: "on the TV, telling", timeout: 25))
            let bubble = app.descendants(matching: .any)["catBubble"]
            XCTAssertFalse(app.buttons["storageSignal"].exists, "The marked box still carries the suggestion.")
            XCTAssertFalse(bubble.frame.intersects(app.buttons["loungeCat"].frame))
            XCTAssertFalse(bubble.frame.intersects(app.buttons["1 hr"].frame))
            saveScreenshot(app, named: name + " decision before the box")
        }
        // The Mac reports the same suggestion resolved once the disk has room again.
        let resolved = StorageNotice(id: open.id, threshold: open.threshold, resolved: true)
        let recovered = MacPoll(metrics: loungeMetrics, receipt: nil, storage: storage(resolved), darkAppearance: dark)
        try withDashboardUpdates(recovered, key: key) {
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                 object: app.buttons["signalBox"])
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
            XCTAssertFalse(app.descendants(matching: .any)["catBubble"].exists, "Nothing stays once the cause is gone.")
            XCTAssertTrue(catValue(app, contains: "resting", timeout: 25))
        }
    }

    func testBoxSignalForDiskSpaceLight() throws {
        try walkBox(dark: false, name: "Box light")
    }

    func testBoxSignalForDiskSpaceDark() throws {
        try walkBox(dark: true, name: "Box dark")
    }

    func testTeamDecisionInTheRoomLight() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        try walkTeamDecision(app, key: key, dark: false, name: "Light default")
    }

    func testTeamDecisionInTheRoomDark() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        try walkTeamDecision(app, key: key, dark: true, name: "Dark default")
    }

    func testTeamDecisionInTheRoomAtLargestText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        try walkTeamDecision(app, key: key, dark: false, name: "Light largest", largest: true,
                             states: ["approve", "pending_undo", "unknown", "verified", "disconnected"])
        try walkTeamDecision(app, key: key, dark: true, name: "Dark largest", largest: true,
                             states: ["held", "denied"])
    }

    func testLoungeReviewOnPairedPhone() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        for (index, choice) in ["approve", "cancel", "reject"].enumerated() {
            let receipt = choice == "cancel"
            let card = LoungeCard(id: "synthetic-\(index)", kind: receipt ? "receipt" : "approval_request",
                                  title: receipt ? "Approved" : "시안 검토", digest: receipt ? "" : "test-digest-\(index)",
                                  fields: receipt ? [:] : ["to": "min@example.invalid", "body": "시안을 정리합니다."])
            let update = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card)
            XCTAssertNil(try poll(update, key: key).loungeReply)
            try withDashboardUpdates(update, key: key) {
                if index == 0 {
                    openManagementMenu(in: app)
                    tapMenuItem("Mac Agent", in: app)
                }
                let button = app.buttons["lounge-" + choice]
                guard button.waitForExistence(timeout: 5) else { return XCTFail("Missing " + choice) }
                XCTAssertTrue(button.isEnabled)
                if index == 0 { saveScreenshot(app, named: "Lounge approval") }
                button.tap()
                XCTAssertFalse(button.isEnabled)
            }
            let answer = try poll(update, key: key)
            XCTAssertEqual(answer.loungeReply, LoungeReply(card: card, choice: choice))
            XCTAssertNil(answer.action)
            XCTAssertNil(answer.agent)
            // The Mac may switch channels before receiving the last standalone reply.
            var team = LoungeCard(id: "team:next", kind: "team.v1", title: "Review", digest: "team",
                                  fields: ["State": "held"])
            team.generation = "session"
            let switchPoll = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: team)
            XCTAssertEqual(try poll(switchPoll, key: key).loungeReply, answer.loungeReply)
            XCTAssertNil(try poll(switchPoll, key: key).loungeReply)
        }
        // After the cancel wait the host asks the phone to confirm a run. The phone answers only for an approval it gave
        // in this session, and never for one it rejected or never saw.
        let approved = MacPoll(metrics: loungeMetrics, receipt: nil,
                               loungeConfirm: LoungeConfirm(requestID: "synthetic-0", receiptID: "r0", nonce: "n0"))
        XCTAssertEqual(try poll(approved, key: key).loungeConfirmed, "n0")
        let rejected = MacPoll(metrics: loungeMetrics, receipt: nil,
                               loungeConfirm: LoungeConfirm(requestID: "synthetic-2", receiptID: "r2", nonce: "n2"))
        XCTAssertNil(try poll(rejected, key: key).loungeConfirmed)
        let unseen = MacPoll(metrics: loungeMetrics, receipt: nil,
                             loungeConfirm: LoungeConfirm(requestID: "elsewhere", receiptID: "r9", nonce: "n9"))
        XCTAssertNil(try poll(unseen, key: key).loungeConfirmed)
        // A flow change shows on the phone without a decision, next to the Mac Agent setup hint.
        let proposal = LoungeCard(id: "synthetic-proposal", kind: "proposal", title: "흐름 변경", digest: "proposal-digest")
        let shown = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: proposal)
        try withDashboardUpdates(shown, key: key) {
            XCTAssertTrue(app.staticTexts["Compare workflow changes on your Mac before deciding."].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Open Mac Agent in MacLounge on your Mac and turn on Allow iPhone requests."].exists)
            XCTAssertFalse(app.buttons["lounge-approve"].exists)
            XCTAssertFalse(app.buttons["lounge-reject"].exists)
        }
        XCTAssertNil(try poll(shown, key: key).loungeReply)
        XCTAssertNil(try poll(MacPoll(metrics: loungeMetrics, receipt: nil), key: key).loungeReply)
    }

    func testGatheredQuestionsReachThePhoneOnceEvenWhenLong() throws {
        // What the Mac hands the phone for kept cards gathered into one: 32 questions do not fit the phone link, so the
        // phone gets the card's title and a line pointing to the Mac, with nothing to approve. The same card polled
        // again is the same card: no answer goes back.
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let items: [[String: Any]] = (1...32).map { n in
            ["title": "회의 자료 확인 부탁드립니다 \(n)", "question": "확인할까요?",
             "evidence": [["label": "read_mail · 회의 자료 확인 부탁드립니다"]]]
        }
        let gathered = LoungeCard(id: "digest-synthetic", kind: "card", title: "미결 32건을 모아 알려드려요",
                                  fields: LoungeCard.itemFields(items))
        let card = try XCTUnwrap(gathered.forPhone())
        XCTAssertNotEqual(card, gathered, "32 questions are too long for the phone link")
        let update = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card)
        try withDashboardUpdates(update, key: key) {
            openManagementMenu(in: app)
            tapMenuItem("Mac Agent", in: app)
            let line = app.staticTexts["Summary · Review each question, source and draft on your Mac."]
            guard line.waitForExistence(timeout: 5) else { return XCTFail("Missing gathered card") }
            XCTAssertFalse(app.buttons["lounge-approve"].exists)
            XCTAssertFalse(app.buttons["lounge-reject"].exists)
            saveScreenshot(app, named: "Gathered card")
        }
        XCTAssertNil(try poll(update, key: key).loungeReply)
        XCTAssertNil(try poll(update, key: key).loungeReply)
    }

    func testAKeptCardShowsOnlyOnceItIsDueAndStaysOneCardAfterReconnecting() throws {
        // The card a kept question becomes, as the Mac reads the host's frame (lounge/tests/fixtures/gathered_cards.json,
        // case 1). Before it is due the Mac has nothing to show; once due it shows once; after the phone reconnects the
        // Mac sends the same card again and the phone still shows one card and sends no answer.
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let card = LoungeCard(id: "01a284f0-bfa5-721d-bfd9-2b74d700713f", kind: "card", title: "회의 자료 확인 부탁드립니다",
                              fields: ["one_line": "회의 자료를 확인할까요?", "question": "확인할까요?",
                                       "Evidence": "read_mail · 회의 자료 확인 부탁드립니다"])
        let header = app.staticTexts.matching(NSPredicate(format: "label == %@", "Lounge · 회의 자료 확인 부탁드립니다"))
        let question = app.staticTexts["Question · 확인할까요?"]
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil), key: key) {
            openManagementMenu(in: app)
            tapMenuItem("Mac Agent", in: app)
            XCTAssertTrue(app.staticTexts["Open Mac Agent in MacLounge on your Mac and turn on Allow iPhone requests."]
                .waitForExistence(timeout: 5))
            XCTAssertFalse(question.exists, "not due yet: nothing shows")
        }
        let due = MacPoll(metrics: loungeMetrics, receipt: nil, loungeCard: card)
        try withDashboardUpdates(due, key: key) {
            XCTAssertTrue(question.waitForExistence(timeout: 5))
            XCTAssertEqual(header.count, 1)
            XCTAssertFalse(app.buttons["lounge-approve"].exists)
            saveScreenshot(app, named: "Kept card due")
        }
        XCTAssertNil(try poll(due, key: key).loungeReply)
        app.terminate()
        app.launch()
        XCTAssertNil(try pollAfterActivation(due, key: key).loungeReply)
        try withDashboardUpdates(due, key: key) {
            openManagementMenu(in: app)
            tapMenuItem("Mac Agent", in: app)
            XCTAssertTrue(question.waitForExistence(timeout: 5))
            XCTAssertEqual(header.count, 1, "the same card again is still one card")
        }
        XCTAssertNil(try poll(due, key: key).loungeReply)
    }

    func testLivingRoomUsesMacAppearanceAndRealReadings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: false), key: key) {
            let cpu = app.buttons["cpuBowl"]
            guard cpu.waitForExistence(timeout: 6) else { return XCTFail("Missing CPU bowl") }
            XCTAssertEqual(cpu.value as? String, "37%")
            let water = app.buttons["memoryBowl"]
            XCTAssertEqual(water.value as? String, "79%")
            XCTAssertTrue(app.buttons["loungeCat"].exists)
            saveScreenshot(app, named: "Living room - light")
            // A bowl keeps its history on the TV.
            let graph = app.descendants(matching: .any)["metricsHistory"]
            let display = app.buttons["historyDisplay"]
            water.tap()
            XCTAssertTrue(waitFor(graph, label: "Memory Usage History", timeout: 3), graph.label)
            XCTAssertEqual(display.value as? String, "Keep Memory")
            app.buttons["30 min"].tap()
            XCTAssertTrue(app.buttons["30 min"].isSelected)
            saveScreenshot(app, named: "Living room - water and history")
            cpu.tap()
            XCTAssertTrue(waitFor(graph, label: "CPU Usage History", timeout: 3), graph.label)
            XCTAssertEqual(display.value as? String, "Keep CPU")
        }
        let busy = Metrics(cpuPercent: 100, memoryUsed: 0, memoryTotal: 100, diskFree: nil)
        try withDashboardUpdates(MacPoll(metrics: busy, receipt: nil, darkAppearance: true), key: key) {
            XCTAssertEqual(app.buttons["cpuBowl"].value as? String, "100%")
            XCTAssertEqual(app.buttons["memoryBowl"].value as? String, "0%")
            app.buttons["loungeToy"].tap()
            saveScreenshot(app, named: "Living room - dark and yarn")
            // The living room is the only home: the menu offers no other screen to switch to.
            openManagementMenu(in: app)
            XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Classic Dashboard"].exists)
            XCTAssertFalse(app.buttons["Living Room"].exists)
            closeMenu(in: app)
            XCTAssertFalse(app.descendants(matching: .any)["metric-CPU"].exists, "No split dashboard card")
            XCTAssertTrue(app.buttons["cpuBowl"].waitForExistence(timeout: 5))
        }
    }

    func testLivingRoomTouchDiskAndVisit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestReduceMotion", "-MacLoungeUITestHeldVisitClock",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let host = VisitHost(overlayLength: nil, holdsClock: true)
        let update = MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: true)
        try withVisitHost(host, update: update, key: key) {
            let cat = app.buttons["loungeCat"]
            guard app.buttons["cpuBowl"].waitForExistence(timeout: 8) else { return XCTFail("Missing room") }
            cat.tap()
            XCTAssertTrue(waitFor(cat, value: "Terracotta, purring", timeout: 2), cat.value as? String ?? "")
            saveScreenshot(app, named: "Living room - petting")
            app.buttons["diskFree"].tap()
            XCTAssertTrue(app.navigationBars["Mac Storage"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["reviewFiles"].waitForExistence(timeout: 5))
            saveScreenshot(app, named: "Living room - disk review")
            // Closing the page returns to the same room.
            closeManagementPage("Mac Storage", in: app)
            XCTAssertTrue(app.buttons["memoryBowl"].waitForExistence(timeout: 5))
            openManagementMenu(in: app)
            tapMenuItem("Invite to Your Mac", in: app)
            XCTAssertTrue(waitFor(app.staticTexts["visitStatus"], label: "Visiting your Mac", timeout: 15))
            XCTAssertEqual(cat.label, "Empty cushion")
            saveScreenshot(app, named: "Living room - visiting the Mac")
            app.buttons["callHome"].tap()
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 10))
            XCTAssertTrue(host.waitUntilNoVisit(timeout: 5))
            XCTAssertEqual(host.offeredVisits.count, 1)
        }
    }

    func testTheCatRestsWhereTheMacPutTheCushionAndTheYarnBallMovesWithTheRoom() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-MacLoungeUITestShowsCatPosition",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let metrics = Metrics(cpuPercent: 37, memoryUsed: 54_240_000_000, memoryTotal: 68_720_000_000,
                              diskFree: 112_310_000_000, memoryPressure: .warning, diskTotal: 994_660_000_000)
        let cat = app.buttons["loungeCat"]
        let position = app.staticTexts["loungeCatPosition"]
        let toy = app.buttons["loungeToy"]
        XCTAssertTrue(cat.waitForExistence(timeout: 5))
        XCTAssertEqual(toy.label, "Yarn ball")
        let spots = ["18", "50", "82"]

        // The same theme with only the cushion and the box swapped: the cat rests on the cushion's new spot.
        var toyFrames: [CGRect] = []
        for (revision, items) in [[LoungeItem.cushion, .box, .toy], [.box, .cushion, .toy], [.toy, .box, .cushion]]
            .enumerated() {
            let layout = try XCTUnwrap(LoungeLayout(theme: .terracotta, items: items))
            let update = MacPoll(metrics: metrics, receipt: nil, lounge: LoungeRoom(revision: revision + 1, layout: layout))
            try withDashboardUpdates(update, key: key) {
                let cushion = spots[layout.spot(of: .cushion).rawValue]
                XCTAssertTrue(waitFor(position, label: "rest \(cushion)", timeout: 6),
                              "Revision \(revision + 1): the cat should rest at \(cushion), not \(position.label).")
                XCTAssertEqual(cat.value as? String, "Terracotta, resting")
                toyFrames.append(toy.frame)
                saveScreenshot(app, named: "Home - layout \(revision + 1)")
            }
        }
        // The yarn ball is its own control and follows the room: it stays put while only the cushion and box swap,
        // and moves when the Mac moves it.
        XCTAssertEqual(toyFrames[0], toyFrames[1])
        XCTAssertLessThan(toyFrames[2].midX, toyFrames[1].midX - 100)
        XCTAssertGreaterThanOrEqual(toyFrames[2].width, 44 - 0.001)
    }

    func testTappingTheYarnBallMakesTheCatOnTheCushionLookAtIt() throws {
        let app = XCUIApplication()
        // The cat stays on its cushion, so the tap meets a resting cat.
        app.launchArguments = ["-MacLoungeUITestShowsCatPosition", "-MacLoungeUITestCatStaysOnCushion",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let cat = app.buttons["loungeCat"]
        let position = app.staticTexts["loungeCatPosition"]
        XCTAssertTrue(cat.waitForExistence(timeout: 5))
        let layout = try XCTUnwrap(LoungeLayout(theme: .sage, items: [.toy, .box, .cushion]))
        let update = MacPoll(metrics: loungeMetrics, receipt: nil, lounge: LoungeRoom(revision: 1, layout: layout))
        try withDashboardUpdates(update, key: key) {
            // The cat rests on the cushion, which the Mac put on the right; the yarn ball is on the left.
            XCTAssertTrue(waitFor(position, label: "rest 82", timeout: 6), position.label)
            app.buttons["loungeToy"].tap()
            // Far from the ball, it turns its head toward it on the cushion rather than crossing the room.
            XCTAssertTrue(waitFor(position, label: "cushion-look-l 82", timeout: 2), position.label)
            XCTAssertEqual(cat.value as? String, "Sage, watching the yarn ball")
            saveScreenshot(app, named: "Home - looking at the yarn ball")
            XCTAssertTrue(waitFor(position, label: "rest 82", timeout: 5), "Then it rests again, not \(position.label).")
            XCTAssertEqual(cat.value as? String, "Sage, resting")
        }
    }

    func testTwoTapsBringTheCatToTheBallThenBackToTheCushion() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestShowsCatPosition", "-MacLoungeUITestCatStaysOnCushion"]
        app.launch()
        let key = try registerTestMac(in: app)
        let layout = try XCTUnwrap(LoungeLayout(theme: .terracotta, items: [.toy, .box, .cushion]))
        let room = LoungeRoom(revision: 1, layout: layout)
        let position = app.staticTexts["loungeCatPosition"]
        let host = VisitHost(overlayLength: nil)
        try withVisitHost(host, update: MacPoll(metrics: loungeMetrics, receipt: nil, lounge: room), key: key) {
            XCTAssertTrue(waitFor(position, label: "rest 82", timeout: 6))
            // Separate tap() calls wait for the app to settle and can hide a lost second tap.
            app.buttons["loungeToy"].doubleTap()
            // A theme-only save during the chase must not restart the routine.
            var recolored = layout
            recolored.theme = .sage
            let newRoom = LoungeRoom(revision: 2, layout: recolored)
            host.state.withLock { $0.lounge = newRoom }
            // It swats from the ball's right side, the side it came from.
            XCTAssertTrue(waitFor(position, label: "play-l 27", timeout: 10), position.label)
            XCTAssertEqual(app.buttons["loungeCat"].value as? String, "Sage, playing with the yarn ball")
            saveScreenshot(app, named: "Home - playing with yarn")
            XCTAssertTrue(waitFor(position, label: "rest 82", timeout: 20), position.label)
            XCTAssertEqual(app.buttons["loungeCat"].value as? String, "Sage, resting")
        }
    }

    func testReduceMotionKeepsPlayWhenOnlyTheCushionAndBoxSwap() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestReduceMotion", "-MacLoungeUITestShowsCatPosition",
                               "-MacLoungeUITestCatStaysOnCushion"]
        app.launch()
        let key = try registerTestMac(in: app)
        let layout = try XCTUnwrap(LoungeLayout(theme: .terracotta, items: [.toy, .box, .cushion]))
        let room = LoungeRoom(revision: 1, layout: layout)
        let host = VisitHost(overlayLength: nil)
        let position = app.staticTexts["loungeCatPosition"]
        let cat = app.buttons["loungeCat"]
        try withVisitHost(host, update: MacPoll(metrics: loungeMetrics, receipt: nil, lounge: room), key: key) {
            XCTAssertTrue(waitFor(position, label: "rest 82", timeout: 6))
            let ball = app.buttons["loungeToy"]
            ball.tap()
            ball.tap()
            var swapped = layout
            swapped.move(.box, to: layout.spot(of: .cushion))
            // The new theme confirms the phone has applied the edit during play.
            swapped.theme = .sage
            let newRoom = LoungeRoom(revision: 2, layout: swapped)
            host.state.withLock { $0.lounge = newRoom }
            XCTAssertTrue(waitFor(cat, value: "Sage, playing with the yarn ball", timeout: 6), cat.value as? String ?? "")
            XCTAssertTrue(waitFor(position, label: "rest 50", timeout: 20), position.label)
            XCTAssertEqual(cat.value as? String, "Sage, resting")
        }
    }

    func testReduceMotionKeepsTheRoutineAsStillPosesOnTheSameClock() throws {
        let app = XCUIApplication()
        // The day takes the cat to its bowls and then the box; it stays in the box once there.
        app.launchArguments = ["-MacLoungeUITestReduceMotion", "-MacLoungeUITestShowsCatPosition",
                               "-MacLoungeUITestHoldBoxRest",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let cat = app.buttons["loungeCat"]
        let position = app.staticTexts["loungeCatPosition"]
        XCTAssertTrue(cat.waitForExistence(timeout: 5))
        let layout = try XCTUnwrap(LoungeLayout(theme: .sage, items: [.toy, .box, .cushion]))
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, lounge: LoungeRoom(revision: 1, layout: layout)),
                                 key: key) {
            XCTAssertTrue(waitFor(position, label: "rest 82", timeout: 6), position.label)
            XCTAssertEqual(cat.value as? String, "Sage, resting")
            // A tap on the ball: the head turned toward it as a still pose. The routine's clock runs on.
            app.buttons["loungeToy"].tap()
            XCTAssertTrue(waitFor(position, label: "cushion-look-l 82", timeout: 2), position.label)
            XCTAssertEqual(cat.value as? String, "Sage, watching the yarn ball")
            // The routine goes on by itself: bowls, then the box, shown as still poses with no travel frames.
            var seen: [String] = []
            let deadline = Date().addingTimeInterval(45)
            while Date() < deadline, position.label != "box-rest 50" {
                let label = position.label
                if seen.last != label { seen.append(label) }
                Thread.sleep(forTimeInterval: 0.2)
            }
            XCTAssertEqual(position.label, "box-rest 50", "Seen: \(seen)")
            XCTAssertEqual(cat.value as? String, "Sage, in the paper box")
            XCTAssertTrue(seen.contains { $0.hasPrefix("eat ") } && seen.contains { $0.hasPrefix("sip ") }, "Seen: \(seen)")
            let moving = ["walk", "stride", "pivot", "spring", "leap", "land", "stand", "lower"]
            for label in seen {
                XCTAssertFalse(moving.contains { label.hasPrefix($0 + " ") }, "A still pose, not \(label). Seen: \(seen)")
            }
            saveScreenshot(app, named: "Reduce Motion - in the box")
        }
        // Invited from the box, the still cat fades where it is shown instead of appearing at the cushion.
        let host = VisitHost(overlayLength: nil, holdsClock: true)
        let status = app.staticTexts["visitStatus"]
        var before = ""
        var leaving: [String] = []
        try withVisitHost(host, update: MacPoll(metrics: loungeMetrics, receipt: nil,
                                                lounge: LoungeRoom(revision: 1, layout: layout)), key: key) {
            openManagementMenu(in: app)
            before = position.label
            tapMenuItem("Invite to Your Mac", in: app)
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline, status.label != "Visiting your Mac" {
                // The drawing disappears between departure and the Mac's acknowledgement.
                // Reading existence and then the label separately races that disappearance.
                var nodes = [try app.snapshot()]
                while let node = nodes.popLast() {
                    if node.identifier == "loungeCatPosition" {
                        if leaving.last != node.label { leaving.append(node.label) }
                        break
                    }
                    nodes.append(contentsOf: node.children)
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            XCTAssertEqual(status.label, "Visiting your Mac")
            let departure = app.staticTexts["loungeDeparturePose"]
            XCTAssertTrue(departure.waitForExistence(timeout: 5))
            XCTAssertEqual(departure.label, before, "The captured departure pose must match the last pose in the box.")
            host.endOverlay()
            let home = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", "Visiting your Mac"), object: status)
            XCTAssertEqual(XCTWaiter.wait(for: [home], timeout: 15), .completed, "The cat comes home after the visit.")
        }
        XCTAssertEqual(before, "box-rest 50", "The routine had moved on before the invitation.")
        XCTAssertTrue(leaving.allSatisfy { $0 == before }, "Shown before: \(before). Seen while leaving: \(leaving)")
        XCTAssertNil(host.state.withLock { $0.failure })
        // The Mac moves the cushion to the left: the cat that came home is shown resting on its new spot.
        let moved = try XCTUnwrap(LoungeLayout(theme: .sage, items: [.cushion, .toy, .box]))
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, lounge: LoungeRoom(revision: 2, layout: moved)),
                                 key: key) {
            XCTAssertTrue(waitFor(position, label: "rest 18", timeout: 12), position.label)
        }
    }

    private var loungeMetrics: Metrics {
        Metrics(cpuPercent: 37, memoryUsed: 54_240_000_000, memoryTotal: 68_720_000_000,
                diskFree: 112_310_000_000, memoryPressure: .warning, diskTotal: 994_660_000_000)
    }

    func testRoomFromTheMacShowsOnHomeAndSurvivesRelaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let metrics = Metrics(cpuPercent: 37, memoryUsed: 54_240_000_000, memoryTotal: 68_720_000_000,
                              diskFree: 112_310_000_000, memoryPressure: .warning, diskTotal: 994_660_000_000)
        let cat = app.buttons["loungeCat"]
        guard cat.waitForExistence(timeout: 5) else {
            return XCTFail("The resting cat should appear on the paired home.")
        }
        XCTAssertEqual(cat.label, "Cat")
        XCTAssertTrue((app.descendants(matching: .any)["livingRoom"].value as? String ?? "").hasSuffix(", Terracotta"))
        // A Mac without a saved room sends none, and a newly registered phone has applied none.
        let before = try pollAfterActivation(MacPoll(metrics: metrics, receipt: nil), key: key)
        XCTAssertEqual(before.loungeAcknowledgement?.applied, 0)

        let room = LoungeRoom(revision: 2, layout: try XCTUnwrap(LoungeLayout(theme: .sage, items: [.toy, .cushion, .box])))
        let update = MacPoll(metrics: metrics, receipt: nil, lounge: room)
        try withDashboardUpdates(update, key: key) {
            XCTAssertTrue(waitFor(cat, value: "Sage, resting", timeout: 5))
            // The props stand where the Mac put them, left to right, in the living room.
            XCTAssertEqual(app.descendants(matching: .any)["loungeFloor"].value as? String, "Yarn Ball, Cushion, Paper Box")
            XCTAssertTrue((app.descendants(matching: .any)["livingRoom"].value as? String ?? "").hasSuffix(", Sage"))
            saveScreenshot(app, named: "Home - room from the Mac")
            openManagementPage("Decorate Lounge", in: app)
            let source = app.staticTexts["loungeRoomSource"]
            XCTAssertTrue(source.waitForExistence(timeout: 5))
            XCTAssertEqual(source.label, "This room was saved on your Mac.")
            XCTAssertTrue(app.descendants(matching: .any)["loungeCurrentRoom"].exists)
            XCTAssertFalse(app.buttons["loungeTheme-terracotta"].exists, "The iPhone no longer picks the theme.")
            saveScreenshot(app, named: "Decorate Lounge")
            closeManagementPage("Decorate Lounge", in: app)
        }
        // The phone confirms only the room it saved, and a delayed earlier room does not replace it.
        XCTAssertEqual(try poll(update, key: key).loungeAcknowledgement,
                       LoungeAcknowledgement(applied: 2, layout: room.layout))
        let late = MacPoll(metrics: metrics, receipt: nil, lounge: LoungeRoom(revision: 1, layout: .standard()))
        XCTAssertEqual(try poll(late, key: key).loungeAcknowledgement?.applied, 2)
        XCTAssertEqual(cat.value as? String, "Sage, resting")

        app.terminate()
        app.launch()
        // After a relaunch the saved room shows before the Mac sends anything, and a Mac that lost its room gets it back.
        // The first look already has the saved room: it is read with the registration, not at activation.
        XCTAssertTrue(cat.waitForExistence(timeout: 5))
        XCTAssertTrue((cat.value as? String)?.hasPrefix("Sage") == true, "first look: \(cat.value as? String ?? "")")
        XCTAssertEqual(app.descendants(matching: .any)["loungeFloor"].value as? String, "Yarn Ball, Cushion, Paper Box")
        XCTAssertTrue(waitFor(cat, value: "Sage, resting", timeout: 5))
        let relaunched = try pollAfterActivation(MacPoll(metrics: metrics, receipt: nil), key: key)
        XCTAssertEqual(relaunched.loungeAcknowledgement, LoungeAcknowledgement(applied: 2, candidate: room.layout, layout: room.layout))
    }

    private func saveScreenshot(_ app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testFittingDashboardKeepsControlsInPlaceAfterGutterDrags() throws {
        let app = XCUIApplication()
        // As in the large-text layout test, keep the link fresh while XCUITest opens the submenu.
        // The recovery test exercises the live clock.
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-MacLoungeUITestFrozenClock",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        try XCTSkipUnless(app.frame.width >= 390 && app.frame.height >= 820,
                          "This test needs the full-size dashboard layout.")
        let key = try registerTestMac(in: app)
        let update = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 54_240_000_000,
                             memoryTotal: 68_720_000_000, diskFree: 112_310_000_000,
                             memoryPressure: .warning, diskTotal: 994_660_000_000),
            receipt: nil
        )
        let bowl = app.buttons["cpuBowl"]
        let card = app.descendants(matching: .any)["linkStatus"]
        let cat = app.buttons["loungeCat"]
        let controls = [bowl, card, app.buttons["managementMenu"], cat]
        let upperGutter = app.coordinate(withNormalizedOffset: CGVector(dx: 0.975, dy: 0.38))
        let lowerGutter = app.coordinate(withNormalizedOffset: CGVector(dx: 0.975, dy: 0.66))

        func checkGutterDrags() {
            let frames = controls.map { $0.frame }
            XCTAssertTrue(controls.allSatisfy { $0.isHittable })
            for (start, end) in [(lowerGutter, upperGutter), (upperGutter, lowerGutter)] {
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 1)
                XCTAssertEqual(controls.map { $0.frame }, frames)
            }
        }

        try withDashboardUpdates(update, key: key, during: checkGutterDrags)
        let restingLoungeFrame = cat.frame
        // Keep the polls running during both sets of drags, but avoid refreshing an open submenu.
        // Read the one-shot request once the tap finishes and acknowledge it in the next update.
        tapMacAction("Open Folder", in: app)
        let action = try XCTUnwrap(poll(update, key: key).action)
        XCTAssertEqual(action.action, .openFolder)
        let completed = MacPoll(metrics: update.metrics, receipt: ActionReceipt(id: action.id, outcome: .completed))
        try withDashboardUpdates(completed, key: key) {
            let feedback = app.staticTexts["actionFeedback"]
            XCTAssertTrue(feedback.waitForExistence(timeout: 3))
            XCTAssertEqual(feedback.label, "Folder opened on Mac.")
            XCTAssertEqual(cat.frame, restingLoungeFrame, "The action result should fit without moving the lounge.")
            checkGutterDrags()
            XCTAssertEqual(feedback.label, "Folder opened on Mac.")
        }
    }

    #if DEBUG
    private func launchCafeRoom(_ app: XCUIApplication, first: CacheOffer, largest: Bool) throws {
        app.launchArguments = ["-MacLoungeUITestCafeRoom", "-MacLoungeUITestCatStaysOnCushion",
                               "-MacLoungeUITestReduceMotion", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["MACLOUNGE_CAFE_TEST"] = try CafeTests.plan(["cache-a-full"], offline: false, layout: false)
        app.launchEnvironment["MACLOUNGE_CAFE_CASE"] = "case-21"
        app.launchEnvironment["MACLOUNGE_CAFE_OFFER"] = first.id.uuidString
        if largest {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
    }

    func testCafeSharesTheRoomHeaderAtLargestTypeAndAfterRotation() throws {
        let app = XCUIApplication()
        let first = cacheOffer()
        try launchCafeRoom(app, first: first, largest: true)
        let key = try registerTestMac(in: app)
        let frame = MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, sharingRevision: UUID(),
                            projectQuestion: projectQuestion(reading: [atlas.id], asking: []),
                            cacheOffer: first, cacheShared: true)
        let entrance = app.buttons["cafe-open"]
        let connection = app.buttons["linkStatus"]
        let menu = app.buttons["managementMenu"]
        func capture(_ name: String) {
            // App screenshots can crop the window to the old portrait bounds after rotation.
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        func check(_ caption: String) {
            XCTAssertEqual(entrance.label, "Team Café")
            XCTAssertEqual(connection.label, "Connected via USB")
            for element in [connection, entrance, menu] {
                print(caption, element.identifier, element.frame)
                XCTAssertTrue(element.isHittable)
                XCTAssertGreaterThanOrEqual(element.frame.width, 44)
                XCTAssertGreaterThanOrEqual(element.frame.height, 44)
                XCTAssertTrue(app.frame.contains(element.frame))
            }
            XCTAssertFalse(connection.frame.intersects(entrance.frame))
            XCTAssertFalse(entrance.frame.intersects(menu.frame))
            capture(caption)
        }
        try withDashboardUpdates(frame, key: key, rejectLoungeReplies: true) {
            guard entrance.waitForExistence(timeout: 5) else { return XCTFail("Missing café") }
            check("Largest room with cafe")
            // A failed XCUI query can abort the gesture without running its Swift defer.
            addTeardownBlock {
                if XCUIDevice.shared.orientation != .portrait { XCUIDevice.shared.orientation = .portrait }
            }
            XCUIDevice.shared.orientation = .landscapeLeft
            defer { XCUIDevice.shared.orientation = .portrait }
            // Asking for a hit point during the transform can raise an XCTest exception.
            // Require two matching, on-screen landscape layouts before the first hit test.
            var prior: [CGRect] = []
            guard wait(until: {
                let window = app.frame
                guard window.width > window.height else { prior = []; return false }
                let frames = [connection.frame, entrance.frame, menu.frame]
                defer { prior = frames }
                return prior == frames && frames[1].midX > window.midX
                    && frames.allSatisfy { !$0.isEmpty && window.contains($0) }
                    && entrance.isHittable
            }) else { return XCTFail("The café entrance did not settle in landscape") }
            check("Largest room with cafe landscape")
            entrance.tap()
            let back = app.buttons["cafe-back"]
            XCTAssertTrue(back.waitForExistence(timeout: 4))
            XCTAssertTrue(app.scrollViews["cafe-history"].exists)
            capture("Landscape activity list")
            back.tap()
            XCTAssertTrue(entrance.waitForExistence(timeout: 4))
        }
        XCTAssertNil(try poll(frame, key: key).cacheAnswer)
    }

    func testCafeChecksBeforeOpeningAndClosingADoesNotSilenceB() throws {
        let app = XCUIApplication()
        let first = cacheOffer()
        try launchCafeRoom(app, first: first, largest: false)
        let key = try registerTestMac(in: app)
        let revision = UUID()
        let selection = projectQuestion(reading: [atlas.id, birch.id], asking: [])
        func update(_ offer: CacheOffer) -> MacPoll {
            MacPoll(metrics: loungeMetrics, receipt: nil, phoneSharing: .receive, sharingRevision: revision,
                    projectQuestion: selection, cacheOffer: offer, cacheShared: true)
        }
        let answers = OSAllocatedUnfairLock(initialState: [CacheAnswer]())
        let observe: @Sendable (PhoneStatus) -> Void = { status in
            if let answer = status.cacheAnswer { answers.withLock { $0.append(answer) } }
        }
        let entrance = app.buttons["cafe-open"]
        let check = app.buttons["cafe-review"]
        let failure = app.staticTexts["cafe-recheck"]
        let close = app.buttons["cache-close"]
        try withDashboardUpdates(update(first), key: key, rejectLoungeReplies: true, observe: observe) {
            guard entrance.waitForExistence(timeout: 5) else { return XCTFail("Missing test café") }
            let connection = app.buttons["linkStatus"]
            XCTAssertEqual(connection.label, "Connected via USB")
            XCTAssertFalse(connection.frame.intersects(entrance.frame))
            XCTAssertTrue(connection.isHittable && entrance.isHittable)
            saveScreenshot(app, named: "Room connection and cafe")
            entrance.tap()
            let reply = app.buttons["cafe-event-7"]
            guard reply.waitForExistence(timeout: 4) else { return XCTFail("Missing reply") }
            reply.tap()
            reveal(check, in: app)
            XCTAssertTrue(check.isHittable)
            check.tap()
            XCTAssertTrue(failure.waitForExistence(timeout: 3))
            XCTAssertFalse(close.exists)
            XCTAssertTrue(check.isEnabled)
            saveScreenshot(app, named: "Only this check missed its reply")
        }
        let later = CacheOffer(id: first.id, target: first.target, revision: first.revision,
                               project: first.project, kind: first.kind, allocated: first.allocated,
                               lastChanged: first.lastChanged, expires: first.expires, secondsLeft: 540)
        try withDashboardUpdates(update(later), key: key, rejectLoungeReplies: true, observe: observe) {
            XCTAssertTrue(failure.exists)
            guard check.exists else { return XCTFail("The countdown hid a valid check") }
            reveal(check, in: app)
            check.tap()
            guard close.waitForExistence(timeout: 5) else { return XCTFail("Missing room review") }
            XCTAssertTrue(app.buttons["cache-keep"].isEnabled)
            XCTAssertTrue(app.buttons["cache-approve"].isEnabled)
            saveScreenshot(app, named: "Room review after explicit second check")
        }
        let second = cacheOffer()
        try withDashboardUpdates(update(second), key: key, rejectLoungeReplies: true, observe: observe) {
            guard close.exists else { return XCTFail("The first review should still be open") }
            XCTAssertTrue(app.staticTexts["cache-closed"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["cache-keep"].exists)
            close.tap()
            let back = app.buttons["cafe-back"]
            guard back.waitForExistence(timeout: 5) else { return XCTFail("Missing return to evidence") }
            XCTAssertFalse(check.exists)
            XCTAssertFalse(failure.exists)
            saveScreenshot(app, named: "Selection preserved after room review")
            back.tap()
            back.tap()
            XCTAssertTrue(app.buttons["cache-review"].waitForExistence(timeout: 5))
            saveScreenshot(app, named: "New offer still calls after closing the first")
        }
        XCTAssertTrue(answers.withLock { $0.isEmpty })
        XCTAssertNil(try poll(update(second), key: key).cacheAnswer)
    }
    #endif

    func testCafeWithoutAReaderExplainsWhyTheRoomHasNoEntrance() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-MacLoungeUITestFrozenClock",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let key = try registerTestMac(in: app)
        let poll = MacPoll(metrics: Metrics(cpuPercent: 0, memoryUsed: 5, memoryTotal: 10, diskFree: nil), receipt: nil)
        try withDashboardUpdates(poll, key: key) {
            XCTAssertTrue(waitFor(app.buttons["linkStatus"], label: "Connected via USB", timeout: 5))
            XCTAssertTrue(app.buttons["linkStatus"].isHittable)
            XCTAssertFalse(app.buttons["cafe-open"].exists)
            openManagementPage("Settings", in: app)
            let status = app.staticTexts["cafe-availability"]
            guard status.waitForExistence(timeout: 4) else { return XCTFail("Missing team activity status") }
            reveal(status, in: app, checkHitPoint: false)
            XCTAssertEqual(status.label, "Team records are unavailable. Activity can’t be verified.")
            saveScreenshot(app, named: "Settings without a team reader")
            closeManagementPage("Settings", in: app)
            XCTAssertFalse(app.buttons["cafe-open"].exists)
        }
    }

    func testRoomShowsAnUnmeasuredCPUAndARealZeroThenOpensWeeklyReview() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestReduceMotion", "-MacLoungeUITestCatStaysOnCushion",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let key = try registerTestMac(in: app)
        let graph = app.descendants(matching: .any)["metricsHistory"]
        let control = app.buttons["historyDisplay"]
        func frame(_ cpu: Double?) -> MacPoll {
            MacPoll(metrics: Metrics(cpuPercent: cpu, memoryUsed: 5, memoryTotal: 10, diskFree: nil), receipt: nil)
        }
        func reading(_ detail: String) -> Bool {
            wait { graph.label == "CPU Usage History" && (graph.value as? String)?.contains(detail) == true }
        }

        try withDashboardUpdates(frame(nil), key: key) {
            selectAutomaticGraph(in: app)
            control.tap()
            tapMenuItem("Keep CPU", in: app)
            XCTAssertTrue(reading("0 readings, unavailable"))
            saveScreenshot(app, named: "Room without CPU readings")
        }
        try withDashboardUpdates(frame(0), key: key) {
            XCTAssertTrue(reading("now 0 percent"))
            XCTAssertFalse(app.buttons["cafe-open"].exists, "Metrics do not supply public team activity")
            saveScreenshot(app, named: "Room measured zero CPU")
            openManagementMenu(in: app)
            tapMenuItem("Weekly Review", in: app, screenshot: "Room menu with Weekly Review")
            XCTAssertTrue(app.staticTexts["No weekly record"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["weekly-moved"].exists)
            XCTAssertFalse(app.buttons["weekly-measurement"].exists)
            saveScreenshot(app, named: "Weekly Review without a provider")
            app.buttons["Done"].tap()
            XCTAssertTrue(app.buttons["managementMenu"].waitForExistence(timeout: 5))
            XCTAssertTrue(reading("now 0 percent"))
        }
        try withDashboardUpdates(frame(nil), key: key) {
            XCTAssertTrue(reading("last 0 percent, current unavailable"))
            saveScreenshot(app, named: "No current CPU reading after zero")
            selectAutomaticGraph(in: app)
        }
    }

    func testPinnedGraphKeepsReceivingReadingsAndCanResumeRotation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestReduceMotion", "-MacLoungeUITestCatStaysOnCushion",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let control = app.buttons["historyDisplay"]
        let graph = app.descendants(matching: .any)["metricsHistory"]
        let cat = app.buttons["loungeCat"]
        let sample = MacPoll(metrics: loungeMetrics, receipt: nil)
        try withDashboardUpdates(sample, key: key) {
            selectAutomaticGraph(in: app)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44 - 0.001)
            XCTAssertGreaterThanOrEqual(control.frame.width, 44 - 0.001)
            let room = cat.frame
            let original = graph.frame
            control.tap()
            tapMenuItem("Keep Memory", in: app)
            XCTAssertTrue(waitFor(graph, label: "Memory Usage History", timeout: 5))
            let oldReading = graph.value as? String
            let rotated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "CPU Usage History"),
                                                    object: graph)
            XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 6), .timedOut)
            XCTAssertNotEqual(graph.value as? String, oldReading)
            XCTAssertEqual(graph.label, "Memory Usage History")
            XCTAssertEqual(control.value as? String, "Keep Memory")
            XCTAssertEqual(graph.frame, original)
            XCTAssertEqual(cat.frame, room)
            saveScreenshot(app, named: "Pinned memory with live readings")
        }
        app.terminate()
        app.launch()
        XCTAssertNil(try pollAfterActivation(sample, key: key).action)
        try withDashboardUpdates(sample, key: key) {
            XCTAssertTrue(waitFor(control, value: "Keep Memory", timeout: 5))
            XCTAssertEqual(graph.label, "Memory Usage History")
            control.tap()
            tapMenuItem("Keep CPU", in: app)
            XCTAssertTrue(waitFor(graph, label: "CPU Usage History", timeout: 5))
            XCTAssertEqual(control.value as? String, "Keep CPU")
            control.tap()
            tapMenuItem("Automatic", in: app)
            XCTAssertTrue(waitFor(graph, label: "Memory Usage History", timeout: 12))
            XCTAssertEqual(control.value as? String, "Automatic")
        }
    }

    func testMetricCardsSwitchTogetherAndKeepTheDashboardStable() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion"]
        app.launch()
        let key = try registerTestMac(in: app)
        let metrics = Metrics(cpuPercent: 37, memoryUsed: 54_240_000_000, memoryTotal: 68_720_000_000,
                              diskFree: 112_310_000_000, memoryPressure: .warning, diskTotal: 994_660_000_000)
        let update = MacPoll(metrics: metrics, receipt: nil)
        // Read the graph, the readings and their frames from one tree per phase, as the TV turns every five seconds.
        func room(_ label: String, timeout: TimeInterval = 12) throws -> (graph: any XCUIElementSnapshot,
                                                                         nodes: [any XCUIElementSnapshot]) {
            let deadline = Date().addingTimeInterval(timeout)
            repeat {
                var nodes = [try app.snapshot()]
                var index = 0
                while index < nodes.count {
                    nodes.append(contentsOf: nodes[index].children)
                    index += 1
                }
                let graphs = nodes.filter { $0.identifier == "metricsHistory" }
                if let graph = graphs.first(where: { $0.label == label }) {
                    XCTAssertEqual(graphs.count, 1)
                    return (graph, nodes)
                }
                Thread.sleep(forTimeInterval: 0.2)
            } while Date() < deadline
            throw NSError(domain: "DashboardTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing \(label)"])
        }

        func checkPhase(_ label: String) throws -> [CGRect] {
            let (graph, nodes) = try room(label)
            func element(_ id: String) throws -> any XCUIElementSnapshot {
                let matches = nodes.filter { $0.identifier == id }
                XCTAssertEqual(matches.count, 1, id)
                return try XCTUnwrap(matches.first, id)
            }
            let cpu = try element("cpuBowl")
            let memory = try element("memoryBowl")
            let disk = try element("diskFree")
            let cat = try element("loungeCat")
            XCTAssertEqual(cpu.value as? String, "37%")
            XCTAssertEqual(memory.value as? String, "79%")
            XCTAssertTrue(disk.label.contains("Disk Free"), disk.label)
            let pressure = try element("pressureStatus")
            XCTAssertEqual(pressure.label, "Memory Pressure")
            XCTAssertEqual(pressure.value as? String, "Warning")
            XCTAssertGreaterThanOrEqual(graph.frame.height, 60)
            XCTAssertGreaterThan(cat.frame.minY, graph.frame.maxY)
            XCTAssertTrue(nodes[0].frame.contains(cat.frame))
            let ranges = try HistoryRange.allCases.map { range in
                let button = try XCTUnwrap(nodes.first { $0.elementType == .button && $0.label == range.displayName })
                XCTAssertGreaterThanOrEqual(button.frame.width, 43.99)
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.99)
                return button.frame
            }
            if label == "Memory Usage History" {
                XCTAssertTrue((graph.value as? String)?.contains("30 min") == true)
                XCTAssertTrue((graph.value as? String)?.contains("0 to 100 percent") == true)
            }
            let frames = [graph.frame, try element("linkStatus").frame, pressure.frame, disk.frame, cpu.frame,
                          memory.frame, cat.frame] + ranges
            XCTAssertTrue(frames.allSatisfy { !$0.isEmpty })
            return frames
        }

        try withDashboardUpdates(update, key: key) {
            selectAutomaticGraph(in: app)
            do {
                let frames = try checkPhase("CPU Usage History")
                app.buttons["30 min"].tap()
                let after = try checkPhase("Memory Usage History")
                XCTAssertEqual(after, frames, "The TV and the room stay where they are across the switch.")
            } catch {
                XCTFail("Could not read the rotating room: \(error)")
            }
        }

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        let resumed = try room("CPU Usage History", timeout: 6)
        XCTAssertTrue((resumed.graph.value as? String)?.contains("30 min") == true)
        _ = try room("Memory Usage History")
        let rotated = try room("CPU Usage History")
        XCTAssertTrue((rotated.graph.value as? String)?.contains("30 min") == true)
    }

    func testPairRefreshActionReceiptStaleAndForegroundRecovery() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR"]
        app.launch()
        let key = try registerTestMac(in: app)
        let help = app.buttons["connectionHelp"]
        XCTAssertTrue(help.waitForExistence(timeout: 5))

        let metrics = Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000,
                              memoryTotal: 20_000_000_000, diskFree: 30_000_000_000,
                              memoryPressure: .warning, diskTotal: 100_000_000_000)
        let update = MacPoll(metrics: metrics, receipt: nil)
        XCTAssertNil(try poll(update, key: key).action)
        let link = app.descendants(matching: .any)["linkStatus"]
        XCTAssertTrue(link.label.contains("Connected via USB"))
        XCTAssertFalse(help.exists)
        let elements = app.descendants(matching: .any)
        let history = elements["metricsHistory"]
        let memoryHistory = elements.matching(NSPredicate(format: "label == %@", "Memory Usage History")).firstMatch
        let pressure = elements["pressureStatus"]
        try withDashboardUpdates(update, key: key) {
            selectAutomaticGraph(in: app)
            guard memoryHistory.waitForExistence(timeout: 12) else {
                return XCTFail("The memory card did not appear under a Korean system locale.")
            }
            XCTAssertEqual(pressure.label, "Memory Pressure")
            XCTAssertEqual(pressure.value as? String, "Warning")
        }
        XCTAssertTrue(["CPU Usage History", "Memory Usage History"].contains(history.label))
        XCTAssertTrue((history.value as? String)?.contains("0 to 100 percent") == true)
        XCTAssertTrue((history.value as? String)?.contains("10 min") == true)
        XCTAssertTrue(app.buttons["10 min"].isSelected)
        app.buttons["30 min"].tap()
        XCTAssertTrue((history.value as? String)?.contains("30 min") == true)
        XCTAssertTrue(app.buttons["30 min"].isSelected)
        XCTAssertFalse(app.buttons["10 min"].isSelected)
        app.buttons["1 hr"].tap()
        XCTAssertTrue((history.value as? String)?.contains("1 hr") == true)
        XCTAssertTrue(app.buttons["1 hr"].isSelected)
        XCTAssertFalse(app.buttons["30 min"].isSelected)
        app.buttons["10 min"].tap()
        // The drive reads free space and the disk's size together.
        let fullDisk = elements["diskFree"]
        XCTAssertEqual(fullDisk.label, "Disk Free")
        XCTAssertTrue((fullDisk.value as? String)?.contains("/") == true)
        XCTAssertTrue(app.buttons["loungeCat"].isHittable)

        let staleNotice = app.staticTexts["lastReading"]
        let windows = try XCTUnwrap(withDashboardUpdates(update, key: key, expecting: .showWindows) {
            XCTAssertTrue(link.label.contains("Connected via USB"))
            XCTAssertFalse(staleNotice.exists)
            tapMacAction("Show All Windows", in: app)
        })
        XCTAssertNil(try poll(MacPoll(metrics: metrics, receipt: ActionReceipt(id: windows.id, outcome: .completed)),
                             key: key).action)
        let action = try XCTUnwrap(withDashboardUpdates(update, key: key, expecting: .captureScreen,
                                                        reply: { self.deniedReply(to: $0, with: metrics) }) {
            tapMacAction("Capture Screen", in: app)
        })
        XCTAssertEqual(action.action, .captureScreen)
        let denied = MacPoll(metrics: metrics, receipt: ActionReceipt(id: action.id, outcome: .screenRecordingDenied))
        let deniedReply = try poll(denied, key: key)
        XCTAssertNil(deniedReply.action)
        XCTAssertTrue(app.staticTexts["actionFeedback"].label.contains("Allow screen recording"))

        XCTAssertTrue(staleNotice.waitForExistence(timeout: 12),
                      "The dashboard should mark the last readings as stale after polling stops.")
        XCTAssertTrue(link.label.contains("Updates Paused"))
        XCTAssertTrue(staleNotice.label.contains("USB"))
        XCTAssertTrue(staleNotice.label.contains(":"), "Show the local arrival time of the last reading.")
        guard help.waitForExistence(timeout: 3) else {
            return XCTFail("A paused dashboard must offer a way to recover without removing the Mac.")
        }
        help.tap()
        XCTAssertTrue(app.navigationBars["Connection Help"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["usbRecovery"].exists)
        XCTAssertTrue(app.staticTexts["wifiRecovery"].exists)
        let last = app.staticTexts["helpLastReading"]
        XCTAssertTrue(last.label.contains("USB"))
        XCTAssertTrue(staleNotice.waitForNonExistence(timeout: 3), "The room behind the help page should be hidden.")
        saveScreenshot(app, named: "Connection Help - last USB reading")
        closeManagementPage("Connection Help", in: app)
        XCTAssertTrue(app.staticTexts["actionFeedback"].label.contains("Allow screen recording"))
        assertMacActions(enabled: false, in: app, because: "updates are paused")

        help.tap()
        XCTAssertTrue(app.navigationBars["Connection Help"].waitForExistence(timeout: 5))
        try withDashboardUpdates(update, key: key) {
            let recovered = app.staticTexts["recoveredConnection"]
            XCTAssertTrue(recovered.waitForExistence(timeout: 5))
            XCTAssertTrue(recovered.label.contains("Connected via USB"))
            XCTAssertFalse(last.exists)
            // Recovery replaces the help content while the Mac is still polling.
            // Wait for the toolbar to settle before the single dismissal tap.
            let done = app.buttons["Done"]
            guard settledCenter(of: done, in: app) != nil, done.isHittable else {
                return XCTFail("The recovered Connection Help page has no usable Done button.")
            }
            closeManagementPage("Connection Help", in: app)
            XCTAssertFalse(help.exists)
        }

        XCUIDevice.shared.press(.home)
        app.activate()
        let hiddenStorage = MacPoll(metrics: metrics.withoutDiskSpace(), receipt: nil)
        XCTAssertNil(try pollAfterActivation(hiddenStorage, key: key).action)
        XCTAssertTrue(link.label.contains("Connected via USB"))
        XCTAssertFalse(help.exists)
        XCTAssertTrue(fullDisk.waitForNonExistence(timeout: 3), "A Mac that keeps its disk space to itself shows no reading.")

        let oldMetrics = Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000,
                                 memoryTotal: 20_000_000_000, diskFree: 30_000_000_000)
        XCTAssertNil(try poll(MacPoll(metrics: oldMetrics, receipt: nil), key: key).action)
        XCTAssertTrue(fullDisk.waitForExistence(timeout: 3))
        XCTAssertFalse((fullDisk.value as? String)?.contains("/") == true, "An older Mac sends free space only.")

        removeRegisteredMac(in: app)
        let pairingButton = app.buttons["pairingButton"]
        XCTAssertTrue(pairingButton.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["registrationAccess"].exists)
        pairingButton.tap()
        let replacementCode = app.staticTexts["pairingCode"].label.filter { $0.isASCII && $0.isNumber }
        XCTAssertEqual(try exchange { _ in .pair(code: replacementCode, key: SessionCipher.makeKey()) }.0, .paired)
        XCTAssertTrue((history.value as? String)?.contains("0 readings") == true)
        XCTAssertFalse(staleNotice.exists, "A new registration has no previous readings.")
        guard memoryHistory.waitForExistence(timeout: 12) else {
            return XCTFail("The memory card did not appear after registration was replaced.")
        }
        XCTAssertEqual(pressure.label, "Memory Pressure")
        XCTAssertEqual(pressure.value as? String, "Unavailable")
        help.tap()
        XCTAssertTrue(app.staticTexts["usbRecovery"].waitForExistence(timeout: 5))
        XCTAssertFalse(last.exists, "Connection Help must not show a previous Mac’s last reading.")
        closeManagementPage("Connection Help", in: app)
        XCTAssertEqual(try exchange { nonce in
            .poll(try SessionCipher.seal(update, key: key, challenge: nonce, direction: .toPhone))
        }.0, .rejected)
    }

    func testPendingActionKeepsMacActionsUnavailableUntilItsReceipt() throws {
        let app = XCUIApplication()
        // The frozen link clock keeps the pending action from expiring while XCUITest opens menus.
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-MacLoungeUITestFrozenClock"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000, memoryTotal: 20_000_000_000,
                             diskFree: 30_000_000_000, memoryPressure: .normal, diskTotal: 100_000_000_000),
            receipt: nil
        )
        XCTAssertNil(try poll(update, key: key).action)
        let feedback = app.staticTexts["actionFeedback"]

        let request = try XCTUnwrap(withDashboardUpdates(update, key: key, expecting: .showWindows) {
            tapMacAction("Show All Windows", in: app)
        })
        // Polling continues during these checks; a second request would fail with unexpectedAction.
        try withDashboardUpdates(update, key: key) {
            XCTAssertEqual(feedback.label, "Waiting for the Mac…")
            // Disabled items have no hit point, so the test checks them instead of tapping them. Polling
            // continues while the menu is open and closed, and any second request fails the test.
            assertMacActions(enabled: false, in: app, because: "the previous action is still waiting for its receipt")
            XCTAssertEqual(feedback.label, "Waiting for the Mac…")
        }

        let completed = MacPoll(metrics: update.metrics, receipt: ActionReceipt(id: request.id, outcome: .completed))
        try withDashboardUpdates(completed, key: key) {
            XCTAssertEqual(feedback.label, "Mission Control opened.")
            assertMacActions(enabled: true, in: app, because: "the receipt for the pending action arrived")
        }
        let next = try XCTUnwrap(withDashboardUpdates(update, key: key, expecting: .captureScreen,
                                                      reply: { self.deniedReply(to: $0, with: update.metrics) }) {
            tapMacAction("Capture Screen", in: app)
        })
        XCTAssertNotEqual(next.id, request.id)
        XCTAssertEqual(feedback.label, "Allow screen recording on your Mac to take a screenshot.")
    }

    func testRoomConnectionAtLargestTextInLandscape() throws {
        try checkLandscape(largest: true)
    }

    func testRoomConnectionInLandscape() throws {
        try checkLandscape(largest: false)
    }

    private func checkLandscape(largest: Bool) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        if largest {
            app.terminate()
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            app.launch()
        }
        func capture(_ stage: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = stage + (largest ? " largest" : " default")
            shot.lifetime = .keepAlways
            add(shot)
        }
        let help = app.buttons["connectionHelp"]
        XCTAssertTrue(help.waitForExistence(timeout: 6))
        let menu = app.buttons["managementMenu"]
        XCTAssertEqual(help.label, "Connection Help")
        XCTAssertEqual(menu.label, "MacLounge Menu")
        for button in [menu, help] {
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.width, 43.99)
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.99)
        }
        capture("Waiting portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(wait { app.frame.width > app.frame.height && app.frame.contains(help.frame) })
        XCTAssertNotNil(settledCenter(of: help, in: app))
        XCTAssertTrue(help.isHittable)
        let status = app.descendants(matching: .any)["linkStatus"]
        XCTAssertEqual(status.label, "Waiting for USB or Wi-Fi")
        capture("Waiting landscape")
        let disk = app.descendants(matching: .any)["diskFree"]
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil), key: key) {
            XCTAssertTrue(wait { status.label.contains("Connected via USB") })
            XCTAssertTrue(status.isHittable)
            XCTAssertGreaterThanOrEqual(status.frame.height, 43.99)
            XCTAssertGreaterThanOrEqual(status.frame.width, 43.99)
            XCTAssertEqual(status.label, "Connected via USB")
            capture("USB landscape")
            status.tap()
            let connected = app.staticTexts["recoveredConnection"]
            XCTAssertTrue(connected.waitForExistence(timeout: 5))
            XCTAssertEqual(connected.label, "Connected via USB")
            capture("USB connection details")
            closeManagementPage("Connection Help", in: app)
            reveal(disk, in: app)
            XCTAssertTrue(disk.isHittable)
            capture("Disk landscape")
        }
        let stale = app.staticTexts["lastReading"]
        XCTAssertTrue(stale.waitForExistence(timeout: 12))
        XCTAssertTrue(stale.label.contains(":"))
        XCTAssertTrue(help.isHittable)
        capture("Paused landscape")
        XCTAssertFalse(stale.frame.intersects(disk.frame))
        XCTAssertFalse(status.frame.intersects(disk.frame))
        let tv = app.descendants(matching: .any)["metricsHistory"]
        XCTAssertTrue(tv.exists)
        print("Paused room: status \(status.frame), time \(stale.frame), TV \(tv.frame), disk \(disk.frame)")
        XCTAssertTrue(tv.isHittable)
        XCTAssertFalse(stale.frame.intersects(tv.frame))
        XCTAssertFalse(status.frame.intersects(tv.frame))
        let staleName = stale.label
        help.tap()
        XCTAssertTrue(app.navigationBars["Connection Help"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["helpConnectionStatus"].label, "Updates Paused")
        XCTAssertEqual(app.staticTexts["helpLastReading"].label, staleName)
    }

    func testLandscapeKeepsTheLoungeFloorAndCatVisible() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion"]
        app.launch()
        let key = try registerTestMac(in: app)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let cat = app.buttons["loungeCat"]
        try withDashboardUpdates(visitUpdate, key: key) {
            XCTAssertGreaterThan(app.frame.width, app.frame.height)
            reveal(cat, in: app)
            XCTAssertTrue(cat.isHittable)
            XCTAssertGreaterThanOrEqual(cat.frame.height, cat.frame.width * 0.6)
            XCTAssertTrue(app.buttons["loungeToy"].isHittable)
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Landscape - lounge"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testFirstReadingAtLargestText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let history = app.descendants(matching: .any)["metricsHistory"]
        let sample = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000,
                             memoryTotal: 20_000_000_000, diskFree: 30_000_000_000,
                             memoryPressure: .normal, diskTotal: 100_000_000_000),
            receipt: nil
        )
        XCTAssertNil(try poll(sample, key: key).action)
        reveal(history, in: app)
        XCTAssertTrue(history.isHittable)
        XCTAssertTrue((history.value as? String)?.contains(", 1 reading,") == true, history.value.debugDescription)
        saveScreenshot(app, named: "Largest text - first reading")
    }

    func testAccessibilityTextKeepsLoungeAndMacActionsReachable() throws {
        let app = XCUIApplication()
        // Keep the same registration while checking the largest controls. A slow accessibility query
        // can outlast the stale interval. The separate recovery test exercises the live clock.
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-MacLoungeUITestFrozenClock",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let key = try registerTestMac(in: app)

        let sample = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000,
                             memoryTotal: 20_000_000_000, diskFree: 30_000_000_000,
                             memoryPressure: .warning, diskTotal: 100_000_000_000),
            receipt: nil
        )
        let cat = app.buttons["loungeCat"]
        let history = app.descendants(matching: .any)["metricsHistory"]
        let tenMinutes = app.buttons["10 min"]
        let thirtyMinutes = app.buttons["30 min"]
        try withDashboardUpdates(sample, key: key) {
            let status = app.descendants(matching: .any)["linkStatus"]
            XCTAssertTrue(waitFor(status, label: "Connected via USB", timeout: 5))
            // The regression split "Connected" in two and took three lines on a
            // portrait phone. A narrow label can still fit the two complete lines.
            reveal(status, in: app, checkHitPoint: false)
            let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
            let line = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).lineHeight
            XCTAssertGreaterThan(status.frame.height, 0)
            XCTAssertLessThanOrEqual(status.frame.height, 2 * ceil(line) + 1)
            saveScreenshot(app, named: "Largest text - connection")

            reveal(history, in: app)
            XCTAssertTrue(history.isHittable)

            reveal(tenMinutes, in: app)
            XCTAssertTrue(tenMinutes.isSelected)
            // The TV's range buttons keep their touch size inside the drawn room at the largest text.
            XCTAssertGreaterThanOrEqual(thirtyMinutes.frame.height, 43.99)
            thirtyMinutes.tap()
            XCTAssertTrue(waitFor(history, value: (history.value as? String ?? "").replacingOccurrences(of: "10 min", with: "30 min"),
                                  timeout: 5) || (history.value as? String)?.contains("30 min") == true)
            XCTAssertTrue(thirtyMinutes.isSelected, "The TV should show the chosen range.")
        }
        try withDashboardUpdates(sample, key: key) {
            XCTAssertTrue((history.value as? String)?.contains("30 min") == true, "A new reading keeps the range.")
            XCTAssertTrue(thirtyMinutes.isSelected)

            let pressure = app.descendants(matching: .any)["pressureStatus"]
            reveal(pressure, in: app)
            XCTAssertEqual(pressure.value as? String, "Warning")
            XCTAssertGreaterThanOrEqual(pressure.frame.minY, thirtyMinutes.frame.maxY)
            let display = app.buttons["historyDisplay"]
            reveal(display, in: app)
            XCTAssertTrue(display.isHittable)
            XCTAssertGreaterThanOrEqual(pressure.frame.minY, display.frame.maxY)
            saveScreenshot(app, named: "Largest text - memory pressure")

            reveal(cat, in: app)
            XCTAssertTrue(cat.isHittable)
            saveScreenshot(app, named: "Largest text - lounge")
        }
        // No background poll can relayout the menu or consume the one-shot request during the tap.
        reveal(app.buttons["managementMenu"], in: app)
        tapMacAction("Capture Screen", in: app, screenshot: "Largest text - Capture Screen before tap")
        let request = try XCTUnwrap(poll(sample, key: key).action)
        XCTAssertEqual(request.action, .captureScreen)

        let denied = MacPoll(metrics: sample.metrics,
                            receipt: ActionReceipt(id: request.id, outcome: .screenRecordingDenied))
        try withDashboardUpdates(denied, key: key) {
            let feedback = app.staticTexts["actionFeedback"]
            reveal(feedback, in: app)
            XCTAssertTrue(feedback.isHittable)
            XCTAssertEqual(feedback.label, "Allow screen recording on your Mac to take a screenshot.")
            saveScreenshot(app, named: "Largest text - Capture Screen refused")
            reveal(cat, in: app)
            XCTAssertTrue(cat.isHittable)
            saveScreenshot(app, named: "Largest text - lounge after the refusal")
        }
    }

    func testKeepAwakeShowsOnThePhoneAndStopsFromIt() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let metrics = Metrics(cpuPercent: 12, memoryUsed: 8_000_000_000, memoryTotal: 16_000_000_000,
                              diskFree: 50_000_000_000, memoryPressure: .normal, diskTotal: 100_000_000_000)
        let first = KeepAwakeStatus(id: UUID(), text: "Mac stays awake until 4:00 PM")
        let a = MacPoll(metrics: metrics, receipt: nil, keepAwake: first)
        XCTAssertNil(try poll(a, key: key).keepAwakeStop)
        let status = app.descendants(matching: .any)["keepAwakeStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "The phone shows what Keep Awake is doing on the Mac.")
        XCTAssertTrue(status.label.contains("Mac stays awake until 4:00 PM"), status.label)
        let stop = app.buttons["keepAwakeStop"]
        reveal(stop, in: app)
        XCTAssertTrue(stop.isHittable)
        stop.tap()
        XCTAssertEqual(try poll(a, key: key).keepAwakeStop, first.id, "Stop names the choice the phone showed.")
        XCTAssertEqual(try poll(a, key: key).keepAwakeStop, first.id, "It repeats while the Mac still reports that choice.")

        // The Mac ended A and the user agreed to B before the phone saw A go: the stop for A is dropped,
        // and the phone can stop B with B's own ID.
        let second = KeepAwakeStatus(id: UUID(), text: "Mac stays awake until this task ends")
        let b = MacPoll(metrics: metrics, receipt: nil, keepAwake: second)
        XCTAssertNil(try poll(b, key: key).keepAwakeStop, "A stop for an earlier choice is not carried over.")
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'this task ends'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed, "The phone shows the new choice.")
        reveal(stop, in: app)
        XCTAssertTrue(stop.isEnabled, "Stop is available again for the new choice.")
        stop.tap()
        XCTAssertEqual(try poll(b, key: key).keepAwakeStop, second.id)
        XCTAssertNil(try poll(MacPoll(metrics: metrics, receipt: nil), key: key).keepAwakeStop)
        XCTAssertTrue(status.waitForNonExistence(timeout: 5), "The line goes once the Mac reports Keep Awake off.")
    }

    func testInvitedCatVisitsTheMacOnceAndComesHome() throws {
        let app = XCUIApplication()
        // Both sides hold their visit clocks only while the cat is away, so the visit lasts until the test has
        // checked the menu during it. Leaving and coming home run on the normal clock.
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-MacLoungeUITestHeldVisitClock", "-MacLoungeUITestShowsCatPosition"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = visitUpdate
        XCTAssertNil(try poll(update, key: key).visit)
        let cat = app.buttons["loungeCat"]
        let position = app.staticTexts["loungeCatPosition"]
        XCTAssertTrue(cat.waitForExistence(timeout: 5))
        XCTAssertEqual(cat.label, "Cat")
        XCTAssertTrue(waitFor(position, label: "rest 18", timeout: 5), "The standard room has the cushion on the left.")
        let theme = try XCTUnwrap((cat.value as? String)?.components(separatedBy: ",").first)
        let restingFrame = cat.frame
        let status = app.staticTexts["visitStatus"]

        // The mock Mac keeps its overlay on screen until the test ends it after the menu check, as the Mac app
        // ends it when its animation finishes.
        let host = VisitHost(overlayLength: nil, holdsClock: true)
        var departureStart: TimeInterval?
        var homeAt = Date.distantPast
        try withVisitHost(host, update: update, key: key) {
            // Petting first keeps the existing interaction, with live updates so the link stays fresh.
            cat.tap()
            XCTAssertEqual(cat.value as? String, "\(theme), purring")
            XCTAssertTrue(waitFor(cat, value: "\(theme), resting", timeout: 5))
            XCTAssertEqual(cat.frame, restingFrame, "Petting keeps the room still.")
            openManagementMenu(in: app)
            tapMenuItem("Invite to Your Mac", in: app)
            XCTAssertTrue(waitFor(status, label: "Visiting your Mac", timeout: 15))
            departureStart = (status.value as? String).flatMap(TimeInterval.init)
            XCTAssertEqual(cat.label, "Empty cushion")
            XCTAssertEqual(cat.value as? String, "\(theme), Visiting your Mac")
            XCTAssertNotNil(host.state.withLock { $0.mac.showing }, "The Mac shows the visit while the cushion is empty.")
            XCTAssertEqual(cat.frame.midX, restingFrame.midX, accuracy: 2, "The empty cushion is where the cat rested.")
            saveScreenshot(app, named: "Visit - away")
            openManagementMenu(in: app)
            let invite = app.buttons["Invite to Your Mac"]
            XCTAssertTrue(invite.waitForExistence(timeout: 5))
            XCTAssertFalse(invite.isEnabled, "A second visit waits until the cat is home.")
            closeMenu(in: app)
            XCTAssertEqual(cat.label, "Empty cushion", "The cat stays away while the Mac shows it.")
            // The Mac saves a room with the cushion in the middle while the cat is away. The room changes at once,
            // and the cat stays away until the Mac ends the visit.
            let movedTheme = try XCTUnwrap(LoungeTheme(rawValue: theme.lowercased()))
            let moved = LoungeRoom(revision: 1, layout: try XCTUnwrap(LoungeLayout(theme: movedTheme,
                                                                                  items: [.toy, .cushion, .box])))
            let toy = app.buttons["loungeToy"]
            XCTAssertFalse(toy.isEnabled, "The yarn ball is unavailable while the cat is away.")
            let toyBefore = toy.frame.midX
            host.state.withLock { $0.lounge = moved }
            let movedBy = Date().addingTimeInterval(10)
            while toy.frame.midX > toyBefore - 100, Date() < movedBy { Thread.sleep(forTimeInterval: 0.25) }
            XCTAssertLessThan(toy.frame.midX, toyBefore - 100, "The yarn ball moves to the left at once.")
            saveScreenshot(app, named: "Visit - room saved while away")
            XCTAssertEqual(cat.label, "Empty cushion", "Saving a room does not bring the cat back early.")
            // The final edit arrives together with the end of the visit. Later polls cannot mask
            // a return to the old cushion by delivering the edit again after the walk.
            let latest = LoungeRoom(revision: 2, layout: try XCTUnwrap(LoungeLayout(theme: movedTheme,
                                                                                   items: [.toy, .box, .cushion])))
            host.state.withLock { $0.loungeOnReturn = latest }
            host.endOverlay()
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 20))
            homeAt = Date()
            XCTAssertEqual(host.state.withLock { $0.returnAcknowledgement },
                           LoungeAcknowledgement(applied: latest.revision, layout: latest.layout))
            XCTAssertTrue(waitFor(position, label: "rest 82", timeout: 5),
                          "The cat comes home to the cushion of the latest room, not \(position.label).")
        }
        let log = host.state.withLock { $0 }
        XCTAssertNil(log.failure)
        XCTAssertEqual(log.commands.count, 1)
        guard case let .show(id)? = log.commands.first else { return XCTFail("The Mac should show the visit once.") }
        XCTAssertEqual(log.signals.first, VisitSignal(id: id, phase: .arrive, interactive: true))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(log.firstOfferUptime) - XCTUnwrap(departureStart), 2.5,
                                    "The phone offers the visit only after the cat has left the cushion.")
        XCTAssertLessThan(try XCTUnwrap(log.endedAt), homeAt, "The cat is home only after the Mac overlay ended.")
        XCTAssertEqual(cat.value as? String, "\(theme), resting")
        XCTAssertEqual(position.label, "rest 82")
        saveScreenshot(app, named: "Visit - home")
    }

    func testRelaunchedPhoneKeepsTheCushionEmptyUntilTheMacEndsTheVisit() throws {
        let app = XCUIApplication()
        // Both sides hold their visit clocks while the cat is away, so a slow XCUITest step cannot let the
        // visit time out before the relaunch. The relaunched app keeps the same arguments.
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-MacLoungeUITestHeldVisitClock"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = visitUpdate
        XCTAssertNil(try poll(update, key: key).visit)
        let cat = app.buttons["loungeCat"]
        XCTAssertTrue(cat.waitForExistence(timeout: 5))
        let status = app.staticTexts["visitStatus"]

        // This mock Mac keeps showing the visit until the phone recalls it.
        let host = VisitHost(overlayLength: nil, holdsClock: true)
        var relaunchedAt = Date.distantFuture
        var homeAt = Date.distantPast
        try withVisitHost(host, update: update, key: key) {
            openManagementMenu(in: app)
            tapMenuItem("Invite to Your Mac", in: app)
            XCTAssertTrue(waitFor(status, label: "Visiting your Mac", timeout: 15))
            openManagementPage("Decorate Lounge", in: app)
            saveScreenshot(app, named: "Decorate Lounge - while visiting")
            closeManagementPage("Decorate Lounge", in: app)

            // Quit the app completely and open it again with the same registration. The Mac keeps showing the
            // visit and holds the recall until the relaunched cushion is checked, however long the relaunch takes.
            host.pause()
            app.terminate()
            app.launch()
            relaunchedAt = Date()
            XCTAssertTrue(cat.waitForExistence(timeout: 10))
            XCTAssertEqual(cat.label, "Empty cushion", "first look after the relaunch: the visit is restored with the registration")
            XCTAssertTrue(host.waitForSignal(.recall, after: relaunchedAt, timeout: 15),
                          "The relaunched phone should ask the Mac to end the visit.")
            XCTAssertNotEqual(cat.label, "Cat", "The Mac still shows the cat, so the cushion stays empty.")
            XCTAssertEqual(cat.label, "Empty cushion")
            XCTAssertNil(host.state.withLock { $0.endedAt }, "The Mac has not ended the visit yet.")
            saveScreenshot(app, named: "Relaunch - recalling")
            host.resume()
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 20))
            homeAt = Date()
        }
        let log = host.state.withLock { $0 }
        XCTAssertNil(log.failure)
        guard case let .show(id)? = log.commands.first else { return XCTFail("The Mac should show the visit.") }
        XCTAssertEqual(log.commands, [.show(id), .dismiss(id)], "The relaunch never shows the visit twice.")
        XCTAssertLessThan(try XCTUnwrap(log.endedAt), homeAt, "The cat is drawn again only after the Mac ended the visit.")
        XCTAssertLessThan(relaunchedAt, homeAt)
        XCTAssertFalse(app.staticTexts["Your Mac did not answer. Update MacLounge on your Mac."].exists,
                       "The Mac showed the visit, so the phone must not say it never answered.")
    }

    func testCallHomeAtLargestTextDismissesTheMacVisitFirst() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        // XCUITest can wait up to a minute for an animated screen to settle, longer than a visit lasts.
        // Both sides hold their visit clocks while the cat is away, so the visit lasts until Call Home.
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
                               "-MacLoungeUITestHeldVisitClock"]
        app.launch()
        let update = visitUpdate
        XCTAssertNil(try pollAfterActivation(update, key: key).visit)
        let cat = app.buttons["loungeCat"]
        let status = app.staticTexts["visitStatus"]
        let callHome = app.buttons["callHome"]

        // This mock Mac keeps the overlay until the phone calls the cat home.
        let host = VisitHost(overlayLength: nil, holdsClock: true)
        try withVisitHost(host, update: update, key: key) {
            reveal(app.buttons["managementMenu"], in: app)
            openManagementMenu(in: app)
            // At AX XXXL the fourth row is clipped by the system menu, even though
            // XCTest reports its off-menu center as hittable. Scroll from a visible row.
            let actions = app.buttons["Mac Actions"]
            XCTAssertTrue(actions.waitForExistence(timeout: 5))
            actions.swipeUp(velocity: .slow)
            tapMenuItem("Invite to Your Mac", in: app)
            reveal(cat, in: app)
            XCTAssertTrue(waitFor(status, label: "Visiting your Mac", timeout: 15))
            reveal(callHome, in: app)
            XCTAssertTrue(callHome.isHittable)
            saveScreenshot(app, named: "Largest text - visit")
            callHome.tap()
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 20))
        }
        let log = host.state.withLock { $0 }
        XCTAssertNil(log.failure)
        guard case let .show(id)? = log.commands.first else { return XCTFail("The Mac should show the visit.") }
        XCTAssertEqual(log.commands, [.show(id), .dismiss(id)])
        XCTAssertTrue(log.signals.contains(VisitSignal(id: id, phase: .recall)))
        reveal(cat, in: app)
        XCTAssertTrue(cat.isHittable)
    }

    func testMacVisitCountsOnlyAfterItsOverlayAppears() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        // XCUITest can wait up to a minute for an animated screen to settle, so both sides hold their
        // visit clocks while the cat is away and the overlay appears only when this test says so.
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-MacLoungeUITestHeldVisitClock"]
        app.launch()
        let update = visitUpdate
        XCTAssertNil(try pollAfterActivation(update, key: key).visit)
        let cat = app.buttons["loungeCat"]
        let status = app.staticTexts["visitStatus"]
        let callHome = app.buttons["callHome"]
        XCTAssertTrue(cat.waitForExistence(timeout: 5))

        let host = VisitHost(overlayLength: nil, holdsClock: true, holdsOverlay: true)
        var calledBack: UUID?
        var shown: UUID?
        try withVisitHost(host, update: update, key: key) {
            // The Mac takes the visit but its overlay has not appeared: the cushion is empty and the cat is on its way.
            openManagementMenu(in: app)
            tapMenuItem("Invite to Your Mac", in: app)
            calledBack = host.waitForDrawingReplies(3, timeout: 30)
            XCTAssertNotNil(calledBack, "The Mac should keep naming the visit as drawing.")
            XCTAssertEqual(cat.label, "Empty cushion")
            XCTAssertEqual(status.label, "Heading to your Mac…", "Nothing has appeared on the Mac yet.")
            saveScreenshot(app, named: "Visit - Mac drawing")
            // Calling the cat home before the overlay appears removes it on the Mac and the cat walks home.
            callHome.tap()
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 20))
            // The cat shows as it walks in; the next invitation is offered once it is home.
            XCTAssertTrue(status.waitForNonExistence(timeout: 20), "the cat is home before the next invitation")

            openManagementMenu(in: app)
            tapMenuItem("Invite to Your Mac", in: app)
            shown = host.waitForDrawingReplies(1, timeout: 30)
            XCTAssertNotNil(shown)
            XCTAssertEqual(status.label, "Heading to your Mac…")
            host.showOverlay()
            XCTAssertTrue(waitFor(status, label: "Visiting your Mac", timeout: 10),
                          "The cat is visiting once the overlay is on screen.")
            XCTAssertEqual(cat.label, "Empty cushion")
            callHome.tap()
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 20))
        }
        let log = host.state.withLock { $0 }
        XCTAssertNil(log.failure)
        let first = try XCTUnwrap(calledBack)
        let second = try XCTUnwrap(shown)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(log.commands, [.show(first), .dismiss(first), .show(second), .dismiss(second)])
        XCTAssertEqual(log.mac.history, [MacVisit.Record(id: first, state: .unseen), MacVisit.Record(id: second, state: .shown)],
                       "Only the visit whose overlay appeared counts as shown.")
        XCTAssertTrue(log.signals.contains(VisitSignal(id: first, phase: .recall)))
    }

    func testReduceMotionVisitUsesStillPosesWithTheSameStatus() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL", "-MacLoungeUITestReduceMotion",
                               "-MacLoungeUITestHeldVisitClock"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = visitUpdate
        XCTAssertNil(try poll(update, key: key).visit)
        let cat = app.buttons["loungeCat"]
        XCTAssertTrue(cat.waitForExistence(timeout: 5))
        let theme = try XCTUnwrap((cat.value as? String)?.components(separatedBy: ",").first)
        let status = app.staticTexts["visitStatus"]

        // The overlay stays until the away checks are done, so a slow XCUITest step cannot end the visit first.
        let host = VisitHost(overlayLength: nil, holdsClock: true)
        var departureStart: TimeInterval?
        try withVisitHost(host, update: update, key: key) {
            cat.tap()
            XCTAssertEqual(cat.value as? String, "\(theme), purring")
            XCTAssertTrue(waitFor(cat, value: "\(theme), resting", timeout: 5))
            openManagementMenu(in: app)
            tapMenuItem("Invite to Your Mac", in: app)
            XCTAssertTrue(waitFor(status, label: "Visiting your Mac", timeout: 10))
            departureStart = (status.value as? String).flatMap(TimeInterval.init)
            XCTAssertEqual(cat.label, "Empty cushion")
            saveScreenshot(app, named: "Reduce Motion - away")
            host.endOverlay()
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 15))
        }
        let log = host.state.withLock { $0 }
        XCTAssertNil(log.failure)
        XCTAssertEqual(log.commands.count, 1)
        let offerDelay = try XCTUnwrap(log.firstOfferUptime) - XCTUnwrap(departureStart)
        XCTAssertGreaterThanOrEqual(offerDelay, 0.5, "The still departure pose is shown before the offer.")
        XCTAssertEqual(cat.value as? String, "\(theme), resting")
    }

    func testBusyMacDeclinesTheVisitAndTheCatStaysHome() throws {
        let app = XCUIApplication()
        // The phone holds its offer while the cushion is empty, so the Mac can answer after a slow tap.
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-MacLoungeUITestHeldVisitClock"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = visitUpdate
        XCTAssertNil(try poll(update, key: key).visit)
        let cat = app.buttons["loungeCat"]
        let status = app.staticTexts["visitStatus"]

        // The busy notice shows for eight seconds. The mock Mac answers the offer only after XCUITest has
        // returned from the tap, so a slow tap cannot hide the notice before the test reads it.
        let host = VisitHost(overlayLength: 4.7, canShow: false, holdsClock: true, startsPaused: true)
        try withVisitHost(host, update: update, key: key) {
            openManagementMenu(in: app)
            tapMenuItem("Invite to Your Mac", in: app)
            // Wait for the visible departure before timing the offer. A delayed simulator
            // can be suspended after synthesizing the menu tap, before the departure starts.
            XCTAssertTrue(waitFor(cat, label: "Empty cushion", timeout: 40))
            XCTAssertTrue(host.waitForSignal(.arrive, after: .distantPast, timeout: 15),
                          "The phone should offer the visit to the Mac.")
            host.resume()
            XCTAssertTrue(waitFor(status, label: "Your Mac is busy, so the cat came home.", timeout: 15))
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 10))
        }
        let log = host.state.withLock { $0 }
        XCTAssertNil(log.failure)
        XCTAssertEqual(log.commands, [], "A busy Mac never draws the cat.")
        XCTAssertEqual(log.signals.first?.phase, .arrive)
    }

    func testVisitThatCannotBeSavedIsNeverOfferedToTheMac() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-MacLoungeUITestVisitStorageFails"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = visitUpdate
        XCTAssertNil(try poll(update, key: key).visit)
        let cat = app.buttons["loungeCat"]
        let status = app.staticTexts["visitStatus"]

        let host = VisitHost(overlayLength: 4.7)
        try withVisitHost(host, update: update, key: key) {
            openManagementMenu(in: app)
            tapMenuItem("Invite to Your Mac", in: app)
            XCTAssertTrue(waitFor(status, label: "MacLounge could not save the visit, so the cat stayed home.", timeout: 15))
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 10))
        }
        let log = host.state.withLock { $0 }
        XCTAssertNil(log.failure)
        XCTAssertEqual(log.signals, [], "A visit that would not survive a relaunch never reaches the Mac.")
        XCTAssertEqual(log.commands, [])
    }

    private var visitUpdate: MacPoll {
        // Match VisitHost from the first reading. Switching from a legacy Mac to a
        // shared disk button mid-visit would also change the height of the LCD.
        MacPoll(metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000, memoryTotal: 20_000_000_000,
                                 diskFree: 30_000_000_000, memoryPressure: .normal, diskTotal: 100_000_000_000),
                receipt: nil, storage: MacStorage(notice: nil, reply: nil))
    }

    private func waitFor(_ element: XCUIElement, label: String, timeout: TimeInterval) -> Bool {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        return XCTWaiter.wait(for: [shown], timeout: timeout) == .completed
    }

    private func waitFor(_ element: XCUIElement, value: String, timeout: TimeInterval) -> Bool {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter.wait(for: [shown], timeout: timeout) == .completed
    }

    func testFileActionsStayWithTheSelectionInAFullList() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000, memoryTotal: 20_000_000_000,
                             diskFree: 300_000_000_000, memoryPressure: .normal, diskTotal: 500_000_000_000),
            receipt: nil
        )
        let listing = (1...8).map { StorageFile(id: "item-\($0)", name: "Trip \($0).mov", bytes: UInt64(9 - $0) * 1_000_000_000) }
        let host = VisitHost(overlayLength: 1) { request in
            switch request.kind {
            case .scan:
                StorageReply(request: request.id, outcome: .listed, folder: "Downloads", files: listing,
                             destinations: [StorageDestination(id: "backup", name: "Backup", freeBytes: 900_000_000_000)])
            case let .reveal(id):
                StorageReply(request: request.id, outcome: .revealed, file: listing.first { $0.id == id })
            case .move: StorageReply(request: request.id, outcome: .unknown)
            }
        }
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        try withVisitHost(host, update: update, key: key) {
            let disk = app.buttons["diskFree"]
            guard disk.waitForExistence(timeout: 6) else { return XCTFail("Disk missing") }
            disk.tap()
            let review = app.buttons["reviewFiles"]
            guard review.waitForExistence(timeout: 5) else { return XCTFail("File review missing") }
            review.tap()
            let files = app.buttons.matching(identifier: "storageFile")
            let first = files.element(boundBy: 0)
            guard first.waitForExistence(timeout: 10) else { return XCTFail("File list missing") }
            XCTAssertEqual(files.count, 8)
            first.tap()
            let reveal = app.buttons["showInFinder"]
            saveScreenshot(app, named: "First file selected")
            guard reveal.isHittable else { return XCTFail("Show in Finder should be available without scrolling past seven other files.") }
            XCTAssertTrue(first.isHittable)
            XCTAssertFalse(app.buttons["reviewMove"].exists)
            reveal.tap()
            let move = app.buttons["reviewMove"]
            XCTAssertTrue(move.waitForExistence(timeout: 10))
            XCTAssertTrue(move.isHittable)
            XCTAssertTrue(first.isHittable)
            saveScreenshot(app, named: "First file confirmed")

            app.descendants(matching: .any)["storageCard"].swipeUp()
            let last = files.element(boundBy: 7)
            if !last.isHittable { app.descendants(matching: .any)["storageCard"].swipeUp() }
            guard last.isHittable else { return XCTFail("Could not reach the last file") }
            last.tap()
            XCTAssertFalse(move.exists, "A different file needs a fresh Finder confirmation.")
            XCTAssertFalse(app.staticTexts["storageResult"].exists)
            XCTAssertTrue(reveal.isHittable)
            reveal.tap()
            guard move.waitForExistence(timeout: 10) else { return XCTFail("Last file not confirmed") }
            saveScreenshot(app, named: "Last file confirmed")
            XCTAssertTrue(last.isHittable)
            XCTAssertTrue(move.isHittable)
            let result = app.staticTexts["storageResult"]
            XCTAssertTrue(result.label.contains("Trip 8.mov"))
            XCTAssertTrue(result.isHittable)
            XCTAssertEqual(host.state.withLock { $0.storageRequests.map(\.kind) },
                           [.scan, .reveal(file: listing[0].id), .reveal(file: listing[7].id)])
        }
    }

    func testReviewFilesFromDiskReadingWithoutAStorageAlert() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000, memoryTotal: 20_000_000_000,
                             diskFree: 300_000_000_000, memoryPressure: .normal, diskTotal: 500_000_000_000),
            receipt: nil
        )
        let file = StorageFile(id: "video", name: "Trip.mov", bytes: 8_000_000_000)
        let host = VisitHost(overlayLength: 1) { request in
            switch request.kind {
            case .scan:
                StorageReply(request: request.id, outcome: .listed, folder: "Downloads", files: [file],
                             destinations: [StorageDestination(id: "backup", name: "Backup", freeBytes: 900_000_000_000)])
            case .reveal: StorageReply(request: request.id, outcome: .revealed, file: file)
            case .move: StorageReply(request: request.id, outcome: .unknown)
            }
        }
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        let disk = app.buttons["diskFree"]
        XCTAssertFalse(disk.exists, "A Mac with no storage field provides readings only.")
        try withVisitHost(host, update: update, key: key) {
            guard disk.waitForExistence(timeout: 6) else { return XCTFail("Shared disk space should open file review.") }
            XCTAssertGreaterThanOrEqual(disk.frame.height, 44 - 0.001)
            XCTAssertGreaterThanOrEqual(disk.frame.width, 44 - 0.001)
            XCTAssertTrue(disk.isHittable)
            XCTAssertFalse(app.buttons["storageSignal"].exists)
            saveScreenshot(app, named: "Disk reading with file review")
            disk.tap()
            let review = app.buttons["reviewFiles"]
            guard review.waitForExistence(timeout: 5) else { return XCTFail("Review Files missing") }
            // Layout can land a hair under a whole point (43.99999…): only that floating point error is allowed.
            XCTAssertGreaterThanOrEqual(review.frame.height, 44 - 0.001)
            XCTAssertTrue(app.staticTexts["reviewScope"].exists)
            XCTAssertTrue(app.staticTexts["storageSummary"].label.contains("Mac Disk Space"))
            XCTAssertTrue(host.state.withLock { $0.storageRequests.isEmpty })
            XCTAssertTrue(host.offeredVisits.isEmpty)
            saveScreenshot(app, named: "Shared disk before requesting names")
            review.tap()
            let item = app.descendants(matching: .any)["storageFile"]
            guard item.waitForExistence(timeout: 10) else { return XCTFail("No files received") }
            host.state.withLock { $0.missingCapacity = true }
            XCTAssertTrue(host.waitForExchanges(2, timeout: 5))
            let summary = app.staticTexts["storageSummary"]
            if summary.exists {
                XCTAssertTrue(summary.label.contains("not available"))
                XCTAssertTrue(item.exists)
            } else {
                XCTFail("A missing capacity measurement closed the active review.")
            }
            host.state.withLock { $0.missingCapacity = false }
            XCTAssertTrue(host.waitForExchanges(2, timeout: 5))
            guard summary.waitForExistence(timeout: 5) else {
                return XCTFail("Review closed when the capacity measurement returned.")
            }
            XCTAssertTrue(summary.label.contains("300 GB"))
            XCTAssertTrue(item.exists)
            item.tap()
            XCTAssertFalse(app.buttons["reviewMove"].exists)
            app.buttons["showInFinder"].tap()
            XCTAssertTrue(waitFor(app.staticTexts["storageResult"], label: "Trip.mov is selected in Finder on your Mac.", timeout: 10))
            XCTAssertTrue(app.buttons["reviewMove"].exists)
            app.buttons["reviewMove"].tap()
            let approval = app.buttons["approveMove"]
            XCTAssertTrue(approval.waitForExistence(timeout: 5))
            host.setStorageNotice(StorageNotice(id: UUID(), threshold: 400_000_000_000, resolved: false))
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: approval)
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 6), .completed)
            XCTAssertTrue(review.waitForExistence(timeout: 6))
            XCTAssertFalse(item.exists)
            host.setStorageNotice(nil)
            host.setSharesDiskSpace(false)
            XCTAssertTrue(app.descendants(matching: .any)["metricsHistory"].waitForExistence(timeout: 6))
            XCTAssertFalse(item.exists)
            XCTAssertFalse(disk.exists)
            host.setSharesDiskSpace(true)
            XCTAssertTrue(disk.waitForExistence(timeout: 6))
            disk.tap()
            XCTAssertTrue(review.waitForExistence(timeout: 5))
            XCTAssertFalse(item.exists)
            XCTAssertFalse(app.buttons["reviewMove"].exists)
            XCTAssertEqual(host.state.withLock { $0.storageRequests.map(\.kind) }, [.scan, .reveal(file: file.id)])
            review.tap()
            guard item.waitForExistence(timeout: 10) else { return XCTFail("The second file list was not received.") }
            item.tap()
            app.buttons["showInFinder"].tap()
            guard app.buttons["reviewMove"].waitForExistence(timeout: 10) else { return XCTFail("Missing move option.") }
            app.buttons["reviewMove"].tap()
            XCTAssertTrue(approval.waitForExistence(timeout: 5))
            host.state.withLock { $0.reviewID = UUID() }
            let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: approval)
            XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 6), .completed)
            XCTAssertTrue(app.staticTexts["storageReviewChanged"].waitForExistence(timeout: 5))
            XCTAssertFalse(item.exists)
            XCTAssertFalse(app.buttons["showInFinder"].exists)
            XCTAssertTrue(review.isEnabled)
            XCTAssertEqual(host.state.withLock { $0.storageRequests.map(\.kind) },
                           [.scan, .reveal(file: file.id), .scan, .reveal(file: file.id)])
            closeManagementPage("Mac Storage", in: app)
            XCTAssertTrue(disk.waitForExistence(timeout: 5))
        }
    }

    func testLowSpaceSuggestionVisitsOnceAndMovesOnlyTheFileFinderConfirmed() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000, memoryTotal: 20_000_000_000,
                             diskFree: 9_000_000_000, memoryPressure: .normal, diskTotal: 500_000_000_000),
            receipt: nil
        )
        let notice = StorageNotice(id: UUID(), threshold: 15_000_000_000, resolved: false)
        let movie = StorageFile(id: "movie", name: "Holiday Movie.mov", bytes: 8_000_000_000)
        let archive = StorageFile(id: "archive", name: "Old Projects.zip", bytes: 3_000_000_000)
        let host = VisitHost(overlayLength: 2, storageNotice: notice) { request in
            switch request.kind {
            case .scan:
                StorageReply(request: request.id, outcome: .listed, folder: "Downloads", files: [movie, archive],
                             destinations: [StorageDestination(id: "backup", name: "Backup", freeBytes: 900_000_000_000)])
            case let .reveal(file):
                StorageReply(request: request.id, outcome: .revealed, file: file == archive.id ? archive : movie)
            case .move:
                StorageReply(request: request.id, outcome: .moved, file: movie, destination: "Backup",
                             freeBefore: 9_000_000_000, freeAfter: 17_000_000_000)
            }
        }
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        let cat = app.buttons["loungeCat"]
        // While the suggestion is open the box carries it; the header has no button for it.
        let signal = app.buttons["signalBox"]
        let history = app.descendants(matching: .any)["metricsHistory"]
        let result = app.staticTexts["storageResult"]
        try withVisitHost(host, update: update, key: key) {
            // A new suggestion sends the cat to the Mac once, then the cat tells the user at home.
            XCTAssertTrue(signal.waitForExistence(timeout: 10), "An open suggestion marks the box.")
            XCTAssertFalse(app.buttons["storageSignal"].exists, "No second button in the header for the same page.")
            XCTAssertTrue(waitFor(cat, label: "Empty cushion", timeout: 15), "The cat visits the Mac for the new suggestion.")
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 20))
            XCTAssertTrue(app.staticTexts["Your Mac is low on disk space. Review what takes the space."].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["signalBox"].exists)
            XCTAssertEqual(host.offeredVisits.count, 1)
            saveScreenshot(app, named: "Storage - Signal")

            // Home again, the cat goes into the box and stays there while the suggestion is open.
            let inBox = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "in the paper box, telling"),
                                                  object: cat)
            XCTAssertEqual(XCTWaiter.wait(for: [inBox], timeout: 20), .completed)
            let lcd = signal.frame
            let room = cat.frame
            // The box is in reach, with a target larger than 44 points, and leaves the TV uncovered.
            XCTAssertTrue(history.exists)
            XCTAssertTrue(signal.isHittable)
            XCTAssertGreaterThanOrEqual(signal.frame.width, 43.99)
            XCTAssertGreaterThanOrEqual(signal.frame.height, 43.99)
            XCTAssertTrue((signal.value as? String ?? "").contains("Review what takes the space"))
            openStorageFromBox(app)
            let review = app.buttons["reviewFiles"]
            XCTAssertTrue(app.navigationBars["Mac Storage"].waitForExistence(timeout: 5))
            XCTAssertTrue(review.waitForExistence(timeout: 5))
            XCTAssertFalse(history.exists, "The storage page covers the room for VoiceOver too.")
            XCTAssertTrue(app.staticTexts["storageSummary"].label.contains("below 15 GB"))

            // Closing the page returns to the same room; the drive opens the same suggestion again.
            closeManagementPage("Mac Storage", in: app)
            XCTAssertTrue(history.waitForExistence(timeout: 5))
            XCTAssertEqual(signal.frame, lcd)
            XCTAssertEqual(cat.frame, room, "Opening the suggestion never moves the lounge.")
            app.buttons["diskFree"].tap()
            XCTAssertTrue(review.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["storageSummary"].label.contains("below 15 GB"))

            review.tap()
            let files = app.descendants(matching: .any).matching(identifier: "storageFile")
            XCTAssertTrue(files.firstMatch.waitForExistence(timeout: 10))
            XCTAssertEqual(files.count, 2)
            XCTAssertEqual(files.element(boundBy: 0).label, "Holiday Movie.mov")
            XCTAssertEqual(files.element(boundBy: 0).value as? String, "8 GB")
            files.element(boundBy: 0).tap()
            XCTAssertFalse(app.buttons["reviewMove"].exists, "Moving waits for Finder to confirm the file.")
            app.buttons["showInFinder"].tap()
            XCTAssertTrue(waitFor(result, label: "Holiday Movie.mov is selected in Finder on your Mac.", timeout: 10))
            // Finder confirmed the file, so the cat visits again to point at it. The storage page covers the room, so
            // the visit is read from the Mac's side.
            let offered = Date().addingTimeInterval(15)
            while host.offeredVisits.count < 2, Date() < offered { Thread.sleep(forTimeInterval: 0.25) }
            XCTAssertEqual(host.offeredVisits.count, 2)
            XCTAssertTrue(host.waitUntilNoVisit(timeout: 20), "The cat comes home after pointing at the file.")
            let reveal = try XCTUnwrap(host.state.withLock { $0.storageRequests.last })
            XCTAssertEqual(host.state.withLock { $0.pointers }, [StoragePointer(visit: host.offeredVisits[1], reveal: reveal.id)],
                           "Only the visit started for the confirmed file points at it.")

            let move = app.buttons["reviewMove"]
            XCTAssertTrue(move.waitForExistence(timeout: 5))
            move.tap()
            XCTAssertTrue(app.staticTexts["Holiday Movie.mov"].waitForExistence(timeout: 5))
            let approval = app.descendants(matching: .any)
            XCTAssertTrue(approval.matching(NSPredicate(format: "label CONTAINS %@", "Downloads on your Mac")).firstMatch.exists,
                          "The approval names the source folder.")
            XCTAssertTrue(approval.matching(NSPredicate(format: "label CONTAINS %@", "Backup › MacLounge Moved")).firstMatch.exists,
                          "The approval names the external disk and folder.")
            saveScreenshot(app, named: "Storage - Approve Move")
            app.buttons["cancelMove"].tap()
            XCTAssertTrue(move.waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 2.5)
            XCTAssertFalse(host.state.withLock { $0.storageRequests.contains { if case .move = $0.kind { true } else { false } } },
                           "Cancel sends no move.")

            move.tap()
            let approve = app.buttons["approveMove"]
            XCTAssertTrue(approve.waitForExistence(timeout: 5))
            approve.tap()
            XCTAssertTrue(waitFor(result, label: "Done. Moved Holiday Movie.mov (8 GB) to Backup. Free space grew by 8 GB (9 GB → 17 GB).",
                                  timeout: 10))
            XCTAssertEqual(files.count, 1, "The moved file leaves the list.")
            saveScreenshot(app, named: "Storage - Moved")

            // The Mac stops sharing disk space while the approval for another file is open.
            files.element(boundBy: 0).tap()
            app.buttons["showInFinder"].tap()
            XCTAssertTrue(waitFor(result, label: "Old Projects.zip is selected in Finder on your Mac.", timeout: 10))
            move.tap()
            XCTAssertTrue(approve.waitForExistence(timeout: 5))
            host.setSharesDiskSpace(false)
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: approve)
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed, "The approval closes with the file list.")
            XCTAssertTrue(history.waitForExistence(timeout: 5), "The suggestion leaves the LCD.")
            XCTAssertEqual(files.count, 0, "The Mac's file names leave the iPhone.")
            XCTAssertFalse(signal.exists)
            host.setSharesDiskSpace(true)
            XCTAssertTrue(signal.waitForExistence(timeout: 5))
            openStorageFromBox(app)
            XCTAssertTrue(app.buttons["reviewFiles"].waitForExistence(timeout: 5), "Files are listed again only on request.")
            XCTAssertEqual(files.count, 0)
        }
        // Without Mac answers the readings go stale, and the storage steps wait instead of queueing.
        let listAgain = app.buttons["reviewFiles"]
        // A failed predicate can spend the stale interval collecting a debug
        // snapshot. Poll the live control directly and require it to stay present.
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var disabled = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard listAgain.exists else { return XCTFail("Review Files disappeared when updates paused.") }
            if !listAgain.isEnabled {
                disabled = true
                break
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertTrue(disabled, "A stale connection must not queue another scan.")
        let kinds = host.state.withLock { $0.storageRequests.map(\.kind) }
        XCTAssertEqual(kinds, [.scan, .reveal(file: "movie"), .move(file: "movie", destination: "backup"),
                               .reveal(file: "archive")],
                       "Each step reaches the Mac once.")
        XCTAssertNil(host.state.withLock { $0.failure })
    }

    func testFinishedMoveStaysReachableWithoutItsNamesWhileSharingIsOff() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000, memoryTotal: 20_000_000_000,
                             diskFree: 9_000_000_000, memoryPressure: .normal, diskTotal: 500_000_000_000),
            receipt: nil
        )
        let notice = StorageNotice(id: UUID(), threshold: 15_000_000_000, resolved: false)
        let movie = StorageFile(id: "movie", name: "Holiday Movie.mov", bytes: 8_000_000_000)
        let host = VisitHost(overlayLength: 1, storageNotice: notice) { request in
            switch request.kind {
            case .scan:
                StorageReply(request: request.id, outcome: .listed, folder: "Downloads", files: [movie],
                             destinations: [StorageDestination(id: "backup", name: "Backup", freeBytes: 900_000_000_000)])
            case .reveal:
                StorageReply(request: request.id, outcome: .revealed, file: movie)
            case .move:
                StorageReply(request: request.id, outcome: .moved, file: movie, destination: "Backup",
                             freeBefore: 9_000_000_000, freeAfter: 9_000_086_000)
            }
        }
        let signal = app.buttons["storageSignal"]
        let result = app.staticTexts["storageResult"]
        let history = app.descendants(matching: .any)["metricsHistory"]
        // The file size differs from the net change. Both readings round to 9 GB.
        let full = "Done. Moved Holiday Movie.mov (8 GB) to Backup. Free space grew by 86 KB overall."
        let general = "Done. The file was moved. Your Mac is not sharing its name or free space now."
        let offline = "Done. The file was moved. Its name and free space show once your Mac answers and shares disk space."
        /// Nothing on screen, VoiceOver labels and values included, names the file or disk or a measurement.
        func assertNothingNamed(_ message: String) {
            for word in ["Holiday", "Backup", "Downloads", "GB", "86 KB"] {
                let named = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", word, word)
                XCTAssertEqual(app.descendants(matching: .any).matching(named).count, 0, "\(word) is shown: \(message)")
            }
        }
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        var lcd = CGRect.zero
        try withVisitHost(host, update: update, key: key) {
            // The open suggestion is on the box; the header button comes only with the move's result.
            XCTAssertTrue(app.buttons["signalBox"].waitForExistence(timeout: 10))
            XCTAssertFalse(signal.exists)
            openStorageFromBox(app)
            app.buttons["reviewFiles"].tap()
            let file = app.buttons["storageFile"]
            XCTAssertTrue(file.waitForExistence(timeout: 10))
            file.tap()
            app.buttons["showInFinder"].tap()
            XCTAssertTrue(waitFor(result, label: "Holiday Movie.mov is selected in Finder on your Mac.", timeout: 10))
            let move = app.buttons["reviewMove"]
            XCTAssertTrue(move.waitForExistence(timeout: 5))
            move.tap()
            let approve = app.buttons["approveMove"]
            XCTAssertTrue(approve.waitForExistence(timeout: 5))
            approve.tap()
            XCTAssertTrue(waitFor(result, label: full, timeout: 10))
            // The low space suggestion resolves, so only the move's result keeps the storage page.
            host.setStorageNotice(nil)

            // The Mac stops sharing disk space while the result is on screen.
            host.setSharesDiskSpace(false)
            XCTAssertTrue(waitFor(result, label: general, timeout: 10))
            assertNothingNamed("the storage page while sharing is off")
            closeManagementPage("Mac Storage", in: app)
            XCTAssertTrue(history.waitForExistence(timeout: 5))
            XCTAssertEqual(signal.label, "Show Move Result", "The result stays reachable from the room by a button.")
            XCTAssertEqual(signal.value as? String, "File moved")
            XCTAssertTrue(signal.isHittable)
            lcd = signal.frame
            signal.tap()
            XCTAssertTrue(waitFor(result, label: general, timeout: 5))
            closeManagementPage("Mac Storage", in: app)
            XCTAssertTrue(history.waitForExistence(timeout: 5))
        }

        // After a relaunch, still without sharing, the general state is still there and still says no names.
        app.terminate()
        app.launch()
        // Before the Mac's first poll the phone cannot know whether disk space is shared: the saved move
        // shows without its file, disks or measurements.
        XCTAssertTrue(signal.waitForExistence(timeout: 10))
        XCTAssertEqual(signal.label, "Show Move Result")
        XCTAssertEqual(signal.value as? String, "File moved")
        signal.tap()
        XCTAssertTrue(waitFor(result, label: offline, timeout: 5))
        assertNothingNamed("after a relaunch, before the Mac's first poll")
        closeManagementPage("Mac Storage", in: app)
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        try withVisitHost(host, update: update, key: key) {
            XCTAssertTrue(signal.waitForExistence(timeout: 10))
            XCTAssertEqual(signal.label, "Show Move Result")
            XCTAssertEqual(signal.frame, lcd)
            signal.tap()
            XCTAssertTrue(waitFor(result, label: general, timeout: 10))
            assertNothingNamed("after a relaunch while sharing is off")
            // The phone and the Mac really talk while sharing is off, and the phone asks about nothing.
            XCTAssertTrue(host.waitForExchanges(2, timeout: 15), "The relaunched phone answers the Mac's polls.")
            XCTAssertTrue(host.state.withLock { $0.lookups.isEmpty }, "Nothing is asked while sharing is off.")
            XCTAssertEqual(result.label, general)

            // Sharing resumes: the phone asks for the same move's record and shows it in full again.
            host.setSharesDiskSpace(true)
            XCTAssertTrue(waitFor(result, label: full, timeout: 10),
                          "Shown: \(result.label). " + host.state.withLock { "Exchanges: \($0.exchanges), lookups: \($0.lookups.count), queued replies: \($0.storageReplies.map(\.outcome)), transport errors: \($0.transportErrors)" })
            let moves = host.state.withLock { $0.storageRequests.filter { if case .move = $0.kind { true } else { false } } }
            XCTAssertEqual(moves.count, 1, "The move itself is never sent again.")
            XCTAssertEqual(Set(host.state.withLock { $0.lookups }), [moves[0].id], "Only that move is looked up.")
        }
        XCTAssertNil(host.state.withLock { $0.failure })
    }

    func testStorageSuggestionIsAnnouncedOnceAcrossRelaunchAndLargestTextKeepsItReachable() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000, memoryTotal: 20_000_000_000,
                             diskFree: 9_000_000_000, memoryPressure: .normal, diskTotal: 500_000_000_000),
            receipt: nil
        )
        let notice = StorageNotice(id: UUID(), threshold: 15_000_000_000, resolved: false)
        let host = VisitHost(overlayLength: 1, storageNotice: notice) { request in
            StorageReply(request: request.id, outcome: .listed, folder: "Downloads", files: [], destinations: [])
        }
        let cat = app.buttons["loungeCat"]
        let signal = app.buttons["signalBox"]
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        try withVisitHost(host, update: update, key: key) {
            XCTAssertTrue(waitFor(cat, label: "Empty cushion", timeout: 15))
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 20))
        }
        XCTAssertEqual(host.offeredVisits.count, 1)

        app.terminate()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        try withVisitHost(host, update: update, key: key) {
            reveal(signal, in: app)
            XCTAssertTrue(signal.isHittable, "At the largest text the marked box stays in reach in the room.")
            XCTAssertFalse(app.buttons["storageSignal"].exists)
            // The same suggestion after a relaunch is not announced again and the cat stays home.
            Thread.sleep(forTimeInterval: 4)
            XCTAssertEqual(host.offeredVisits.count, 1)
            XCTAssertEqual(cat.label, "Cat")
            openStorageFromBox(app)
            let review = app.buttons["reviewFiles"]
            reveal(review, in: app)
            review.tap()
            XCTAssertTrue(app.staticTexts["No files to review in Downloads."].waitForExistence(timeout: 10))
            saveScreenshot(app, named: "Storage - Largest Text")

            host.setStorageNotice(StorageNotice(id: notice.id, threshold: notice.threshold, resolved: true))
            XCTAssertTrue(app.staticTexts["Disk Space Recovered"].waitForExistence(timeout: 10))
            closeManagementPage("Mac Storage", in: app)
            XCTAssertTrue(app.descendants(matching: .any)["metricsHistory"].waitForExistence(timeout: 5))
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: signal)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "A resolved suggestion clears the box.")
            XCTAssertFalse(app.buttons["storageSignal"].exists)
        }
        XCTAssertNil(host.state.withLock { $0.failure })
    }

    /// The Mac's disk stage and its older low space suggestion bring the cat once; a higher stage brings it again, the
    /// same stage after a relaunch does not, and the card shows the stage and why.
    func testDiskStageIsAnnouncedOncePerStageWithTheOlderSuggestion() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000, memoryTotal: 20_000_000_000,
                             diskFree: 19_960_000_000, memoryPressure: .normal, diskTotal: 994_660_000_000),
            receipt: nil
        )
        let episode = UUID()
        func stage(_ stage: StorageStage) -> StorageAlert {
            StorageAlert(episode: episode, volume: "v", stage: stage,
                         reasons: [.ratio(stage: stage, limit: stage == .urgent ? 0.02 : 0.05),
                                   .absolute(threshold: 15_000_000_000)],
                         policy: 1, free: 19_960_000_000, total: 994_660_000_000, date: Date())
        }
        let notice = StorageNotice(id: UUID(), threshold: 15_000_000_000, resolved: false)
        let host = VisitHost(overlayLength: 1, storageNotice: notice) { request in
            StorageReply(request: request.id, outcome: .listed, folder: "Downloads", files: [], destinations: [])
        }
        host.setStoragePressure(stage(.warning))
        let cat = app.buttons["loungeCat"]
        let signal = app.buttons["signalBox"]
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        try withVisitHost(host, update: update, key: key) {
            XCTAssertTrue(waitFor(cat, label: "Empty cushion", timeout: 15))
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 20))
            Thread.sleep(forTimeInterval: 4)
            XCTAssertEqual(host.offeredVisits.count, 1, "the stage and the older suggestion are one announcement")
            host.setStoragePressure(stage(.urgent))
            XCTAssertTrue(waitFor(cat, label: "Empty cushion", timeout: 15))
            XCTAssertTrue(waitFor(cat, label: "Cat", timeout: 20))
            XCTAssertEqual(host.offeredVisits.count, 2, "a higher stage is announced")
            // Easing back to a stage below one already announced only updates the card.
            host.setStoragePressure(stage(.warning))
            Thread.sleep(forTimeInterval: 6)
            XCTAssertEqual(host.offeredVisits.count, 2, "a lower stage in the same episode brings no visit")
            host.setStoragePressure(stage(.urgent))
        }
        app.terminate()
        app.launch()
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        try withVisitHost(host, update: update, key: key) {
            reveal(signal, in: app)
            XCTAssertFalse(app.buttons["storageSignal"].exists, "The box carries the disk stage; no header button.")
            Thread.sleep(forTimeInterval: 4)
            XCTAssertEqual(host.offeredVisits.count, 2, "the same stage is not announced after a relaunch")
            openStorageFromBox(app)
            XCTAssertTrue(app.staticTexts["Disk Space Critical"].waitForExistence(timeout: 10))
            let summary = app.descendants(matching: .any)["storageSummary"]
            XCTAssertTrue(summary.label.contains("At or under 2% of the disk"), summary.label)
            // Test simulators the Mac's Disk Space offers show as a count, pointing back at the Mac.
            host.setStorageSimulators(SimulatorSummary(candidates: 3, candidateBytes: 7_200_000_000, kept: 5))
            let simulators = app.staticTexts["storageSimulators"]
            XCTAssertTrue(simulators.waitForExistence(timeout: 10))
            XCTAssertTrue(simulators.label.contains("3 could go (7.2 GB)"), simulators.label)
            XCTAssertTrue(simulators.label.contains("can’t be undone"), simulators.label)
            saveScreenshot(app, named: "Storage - Disk Stage")
            // The Mac ends the episode and resolves its older suggestion, as it does once space comes back.
            host.setStoragePressure(nil)
            host.setStorageNotice(StorageNotice(id: notice.id, threshold: notice.threshold, resolved: true))
            XCTAssertTrue(app.staticTexts["Disk Space Recovered"].waitForExistence(timeout: 10))
            XCTAssertTrue(simulators.exists, "the count stays while sharing is on")
            host.setSharesDiskSpace(false)
            let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: simulators)
            wait(for: [gone], timeout: 10)
            XCTAssertFalse(simulators.exists, "without sharing the phone keeps no count")
        }
        XCTAssertNil(host.state.withLock { $0.failure })
    }

    /// A mock Mac that runs the product's `MacVisit` state. Its overlay is a record instead of a window.
    private final class VisitHost: Sendable {
        struct Log {
            var mac = MacVisit()
            var commands: [MacVisit.Command] = []
            var signals: [VisitSignal] = []
            var firstOfferUptime: TimeInterval?
            var shownAt: Date?
            var endedAt: Date?
            var lastReply: TimeInterval?
            var transportErrors = 0
            var failure: Error?
            /// When each visit signal from the phone arrived.
            var signalTimes: [Date] = []
            /// A paused Mac keeps answering with its current visit field but does not act on the phone's.
            var paused = false
            /// The room the Mac sends with each poll, such as one saved while the cat visits.
            var lounge: LoungeRoom?
            var loungeOnReturn: LoungeRoom?
            var returnAcknowledgement: LoungeAcknowledgement?
            /// The storage suggestion the Mac sends, if any.
            var storageNotice: StorageNotice?
            var storagePressure: StorageAlert?
            var storageSimulators: SimulatorSummary?
            /// Storage requests in the order the phone sent them, repeats included.
            var storageRequests: [StorageRequest] = []
            /// Replies the Mac sends until the phone acknowledges them.
            var storageReplies: [StorageReply] = []
            /// False after the Mac stops sharing disk space: it then sends only what happened to moves.
            var sharesDiskSpace = true
            var missingCapacity = false
            var reviewID = UUID()
            /// The visits the phone asked to point at a file Finder confirmed.
            var pointers: [StoragePointer] = []
            /// Every reply the Mac recorded, by request, which a lookup answers from as the Mac app's record does.
            var answered: [UUID: StorageReply] = [:]
            /// The moves the phone asked about by id, repeats included.
            var lookups: [UUID] = []
            /// Polls the phone answered, counted so a test can tell that the Mac and phone really talked.
            var exchanges = 0
        }

        let state = OSAllocatedUnfairLock(initialState: Log())
        let overlayLength: TimeInterval?
        let canShow: Bool
        /// Skips the Mac's own visit limits, for tests whose phone holds its visit clock too.
        let holdsClock: Bool
        /// Keeps a visit drawing: the overlay appears only when the test calls `showOverlay()`.
        let holdsOverlay: Bool
        /// Answers each new storage request on the next poll, as the Mac app does.
        let storageReply: (@Sendable (StorageRequest) -> StorageReply)?

        init(overlayLength: TimeInterval?, canShow: Bool = true, holdsClock: Bool = false, holdsOverlay: Bool = false,
             startsPaused: Bool = false, storageNotice: StorageNotice? = nil,
             storageReply: (@Sendable (StorageRequest) -> StorageReply)? = nil) {
            self.overlayLength = overlayLength
            self.canShow = canShow
            self.holdsClock = holdsClock
            self.holdsOverlay = holdsOverlay
            self.storageReply = storageReply
            state.withLock {
                $0.paused = startsPaused
                $0.storageNotice = storageNotice
            }
        }

        /// The visits the phone has offered, each counted once.
        var offeredVisits: [UUID] {
            state.withLock { log in
                log.signals.filter { $0.phase == .arrive }.map(\.id).reduce(into: []) { ids, id in
                    if !ids.contains(id) { ids.append(id) }
                }
            }
        }

        func setStorageNotice(_ notice: StorageNotice?) { state.withLock { $0.storageNotice = notice } }
        func setStoragePressure(_ alert: StorageAlert?) { state.withLock { $0.storagePressure = alert } }

        func setStorageSimulators(_ summary: SimulatorSummary?) { state.withLock { $0.storageSimulators = summary } }

        func setSharesDiskSpace(_ shares: Bool) { state.withLock { $0.sharesDiskSpace = shares } }

        /// Waits until the phone has answered this many more polls.
        func waitForExchanges(_ count: Int, timeout: TimeInterval) -> Bool {
            let start = state.withLock { $0.exchanges }
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if state.withLock({ $0.exchanges }) >= start + count { return true }
                Thread.sleep(forTimeInterval: 0.2)
            }
            return false
        }

        /// What the Mac app's storage session sends: the suggestion while disk space is shared, otherwise
        /// only the outcome of a move.
        static func storage(_ log: Log) -> MacStorage? {
            guard log.sharesDiskSpace else {
                return MacStorage(notice: nil, reply: log.storageReplies.first?.withheld, withheld: true)
            }
            // StorageSession.outbound also sends a storage field before the first alert when sharing is on.
            return MacStorage(notice: log.storageNotice, reply: log.storageReplies.first,
                              noticeAge: log.storageNotice == nil ? nil : 5, reviewID: log.reviewID,
                              pressure: log.storagePressure, pressureAge: log.storagePressure == nil ? nil : 5,
                              simulators: log.storageSimulators)
        }

        /// Waits until the cat is home again on the Mac side: nothing is drawing or showing.
        func waitUntilNoVisit(timeout: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if state.withLock({ $0.mac.showing == nil }) { return true }
                Thread.sleep(forTimeInterval: 0.2)
            }
            return false
        }

        /// Stops acting on the phone's visit field, so the Mac neither answers an offer nor ends a visit.
        func pause() { state.withLock { $0.paused = true } }

        /// Acts on the phone's visit field again from the next poll.
        func resume() { state.withLock { $0.paused = false } }

        /// Waits until the phone has sent a signal of this phase that arrived after `date`.
        func waitForSignal(_ phase: VisitSignal.Phase, after date: Date, timeout: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                let seen = state.withLock { log in
                    zip(log.signals, log.signalTimes).contains { $0.phase == phase && $1 > date }
                }
                if seen { return true }
                Thread.sleep(forTimeInterval: 0.2)
            }
            return false
        }

        /// The held overlay of the visit being drawn reports that it is on screen.
        func showOverlay() {
            state.withLock { log in
                guard let id = log.mac.showing else { return }
                log.mac.overlayShown(id)
                log.shownAt = Date()
            }
        }

        /// The overlay on screen finishes, as the Mac app's does when its animation ends.
        func endOverlay() {
            state.withLock { log in
                guard let id = log.mac.showing, log.shownAt != nil, log.endedAt == nil else { return }
                log.mac.overlayEnded(id)
                log.endedAt = Date()
            }
        }

        /// Waits until the phone has answered this many polls that named the visit as still drawing.
        func waitForDrawingReplies(_ count: Int, timeout: TimeInterval) -> UUID? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                let drawing = state.withLock { log -> UUID? in
                    guard let id = log.mac.showing, log.mac.outbound?.phase == .drawing,
                          log.signals.filter({ $0 == VisitSignal(id: id, phase: .stay) }).count >= count else { return nil }
                    return id
                }
                if let drawing { return drawing }
                Thread.sleep(forTimeInterval: 0.2)
            }
            return nil
        }
    }

    /// Polls once a second like the Mac app, carrying the mock Mac's visit field, while `gesture` runs.
    private func withVisitHost(_ host: VisitHost, update: MacPoll, key: Data, during gesture: () throws -> Void) throws {
        let queue = DispatchQueue(label: "org.maclounge.uitest.visit-host")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let stopped = DispatchSemaphore(value: 0)
        let start = ProcessInfo.processInfo.systemUptime
        let updates = DashboardUpdates()
        let previousUpdates = dashboardUpdates
        dashboardUpdates = updates
        defer { dashboardUpdates = previousUpdates }
        let pollOnce = { [self] in
            guard !updates.holdsNextUpdate else { return }
            let time = ProcessInfo.processInfo.systemUptime - start
            let (outbound, storage) = host.state.withLock { log -> (VisitSignal?, MacStorage?) in
                if let length = host.overlayLength, let shownAt = log.shownAt, log.endedAt == nil,
                   Date().timeIntervalSince(shownAt) >= length, let id = log.mac.showing {
                    log.mac.overlayEnded(id)
                    log.endedAt = Date()
                }
                if !host.holdsClock, !log.paused, let command = log.mac.tick(now: time, lastReply: log.lastReply) {
                    log.commands.append(command)
                    log.endedAt = Date()
                }
                return (log.mac.outbound, VisitHost.storage(log))
            }
            let lounge = host.state.withLock { log -> LoungeRoom? in
                if outbound?.phase == .returned, let room = log.loungeOnReturn { return room }
                return log.lounge ?? update.lounge
            }
            let status: PhoneStatus
            do {
                let metrics = host.state.withLock { $0.missingCapacity } ? update.metrics.withoutDiskSpace() : update.metrics
                status = try poll(MacPoll(metrics: metrics, receipt: nil, visit: outbound, storage: storage,
                                          lounge: lounge, darkAppearance: update.darkAppearance), key: key)
                updates.updated()
            } catch {
                host.state.withLock { $0.transportErrors += 1 }
                return
            }
            host.state.withLock { log in
                guard log.failure == nil else { return }
                if outbound?.phase == .returned, log.loungeOnReturn != nil {
                    log.returnAcknowledgement = status.loungeAcknowledgement
                    log.loungeOnReturn = nil
                }
                if status.action != nil { log.failure = TransportError.unexpectedAction }
                if let signal = status.visit {
                    log.signals.append(signal)
                    log.signalTimes.append(Date())
                    if signal.phase == .arrive, log.firstOfferUptime == nil {
                        log.firstOfferUptime = ProcessInfo.processInfo.systemUptime
                    }
                }
                log.lastReply = time
                log.exchanges += 1
                if let phoneStorage = status.storage {
                    if let done = phoneStorage.acknowledged { log.storageReplies.removeAll { $0.request == done } }
                    if let pointer = phoneStorage.pointAt, !log.pointers.contains(pointer) { log.pointers.append(pointer) }
                    if let request = phoneStorage.request {
                        let repeated = log.storageRequests.contains { $0.id == request.id }
                        log.storageRequests.append(request)
                        if log.sharesDiskSpace, !repeated, let answer = host.storageReply?(request) {
                            log.storageReplies.append(answer)
                            log.answered[request.id] = answer
                        }
                    }
                    if let lookup = phoneStorage.lookup {
                        log.lookups.append(lookup)
                        // Answered while disk space is shared, from the record and only once until acknowledged.
                        if log.sharesDiskSpace, let answer = log.answered[lookup],
                           !log.storageReplies.contains(where: { $0.request == lookup }) {
                            log.storageReplies.append(answer)
                        }
                    }
                }
                guard !log.paused else { return }
                let commands = log.mac.receive(status.visit, now: time, canShow: host.canShow)
                for command in commands {
                    switch command {
                    case let .show(id):
                        // The mock overlay appears as soon as it is asked to draw, unless the test holds it.
                        guard !host.holdsOverlay else { break }
                        log.mac.overlayShown(id)
                        log.shownAt = Date()
                    case .dismiss: log.endedAt = Date()
                    }
                }
                log.commands += commands
            }
        }
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .seconds(1))
        timer.setEventHandler(handler: pollOnce)
        timer.setCancelHandler { stopped.signal() }
        timer.resume()
        defer {
            timer.cancel()
            stopped.wait()
        }
        try gesture()
    }

    /// The poller of the running `withDashboardUpdates` or `withVisitHost`, if any.
    private var dashboardUpdates: DashboardUpdates?

    private func tapMacAction(_ title: String, in app: XCUIApplication, screenshot: String? = nil) {
        openManagementMenu(in: app)
        tapMenuItem("Mac Actions", in: app)
        tapMenuItem(title, in: app, screenshot: screenshot)
    }

    /// Each poll that updates the dashboard lays an open menu out again. On a slow simulator that can keep
    /// XCUITest from seeing the app settle after a menu tap, so it waits 60 seconds, and it can leave a row with
    /// no hit point while its frame stays put. Menu taps therefore run quietly: the mock Mac holds its next update
    /// while a tap runs, but never once `quietLimit` has passed since the last update reached the phone, so the
    /// link stays inside the five seconds before it counts as stale even across several taps in a row. Updates run
    /// as usual between taps and while the test checks results.
    private final class DashboardUpdates: Sendable {
        static let quietLimit: TimeInterval = 3
        private struct State {
            var quiet = false
            var lastUpdate = Date.distantPast
        }
        private let state = OSAllocatedUnfairLock(initialState: State())

        var holdsNextUpdate: Bool {
            state.withLock { $0.quiet && Date().timeIntervalSince($0.lastUpdate) < Self.quietLimit }
        }

        func updated() { state.withLock { $0.lastUpdate = Date() } }

        func quietly(_ body: () -> Void) {
            state.withLock { $0.quiet = true }
            defer { state.withLock { $0.quiet = false } }
            body()
        }
    }

    private func quietly(_ body: () -> Void) {
        if let dashboardUpdates { dashboardUpdates.quietly(body) } else { body() }
    }

    private func openManagementMenu(in app: XCUIApplication) {
        let menu = app.buttons["managementMenu"]
        quietly { menu.tap() }
    }

    /// Closes an open menu by tapping beside it.
    private func closeMenu(in app: XCUIApplication) {
        quietly { app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.87)).tap() }
    }

    // Removing a Mac keeps the graph choice, including pins left by an interrupted test.
    // Only set up the first launch. A relaunch must exercise the stored choice.
    private func selectAutomaticGraph(in app: XCUIApplication) {
        let control = app.buttons["historyDisplay"]
        guard control.waitForExistence(timeout: 5) else { return XCTFail("No graph choice") }
        if let choice = control.value as? String, ["Keep CPU", "Keep Memory"].contains(choice) {
            control.tap()
            tapMenuItem("Automatic", in: app)
        }
        XCTAssertTrue(waitFor(control, value: "Automatic", timeout: 5))
    }

    /// Taps a menu row at the center of its frame, read once the frame is usable. Each poll that updates the dashboard
    /// lays an open menu out again, and on a slow simulator XCUITest's own hit point queries then fail in two ways: asking
    /// whether the row is hittable can fail the test outright ("Activation point invalid"), and a tap on the row's own
    /// coordinate looks the row up again while it synthesizes the touch and can meet an infinite frame. So the row's
    /// frame is read without asking for a hit point, and the tap goes to that screen point. Callers check what the tap
    /// did, such as the request the mock Mac receives or the page that opens.
    /// Taps the row only once the row itself can take the tap. `screenshot` keeps the screen as it was just before.
    private func tapMenuItem(_ title: String, in app: XCUIApplication, screenshot: String? = nil) {
        let item = app.buttons[title]
        quietly {
            // At the largest text a long menu lists only the rows that fit; the rest come in as it scrolls. Scroll only
            // an open menu, so a row the menu never offers still fails here.
            var scrolls = 0
            while !item.waitForExistence(timeout: scrolls == 0 ? 4 : 2), scrolls < 4, app.collectionViews.firstMatch.exists {
                app.collectionViews.firstMatch.swipeUp(velocity: .slow)
                scrolls += 1
            }
            XCTAssertTrue(item.waitForExistence(timeout: 4), "\(title) should be listed.")
            guard let center = settledCenter(of: item, in: app, menuRow: title) else {
                XCTFail("\(title) is not reachable: no settled, hittable frame on screen.")
                return
            }
            if let screenshot { saveScreenshot(app, named: screenshot) }
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: center.x, dy: center.y)).tap()
        }
    }

    /// The center of the element's frame once the frame is finite, not empty, inside the app and the same on two reads
    /// a quarter second apart, which waits out the menu's opening animation, and once the element itself can take the
    /// tap. A single accessibility query can take longer than the polling window on CI. Always allow the second read
    /// needed for comparison. Returns nil rather than a point the user could not reach.
    ///
    /// A swipe scrolls the menu, but a swipe that lands while the menu is laid out again closes it. So the menu is only
    /// scrolled for a row below its visible edge, or for a row on screen that stays covered for a second. A row that
    /// cannot take the tap for a moment while the dashboard behind the menu updates is read again instead.
    private func settledCenter(of element: XCUIElement, in app: XCUIApplication, menuRow: String? = nil) -> CGPoint? {
        let screen = app.frame
        var deadline = Date.now.addingTimeInterval(10)
        var previous: CGRect?
        var reads = 0
        var scrolls = 0
        var covered = 0
        repeat {
            let frame = element.exists ? element.frame : .null
            reads += 1
            let values = [frame.origin.x, frame.origin.y, frame.width, frame.height]
            let usable = values.allSatisfy(\.isFinite) && !frame.isEmpty
            if usable, frame == previous {
                // A system menu can clip a hittable row even when the collection view reports
                // the entire screen height. Scroll inside its actual ancestors before the one tap.
                if let menuRow {
                    let containers = app.otherElements.containing(.button, identifier: menuRow)
                    let viewport = containers.allElementsBoundByAccessibilityElement
                        .reduce(screen) { $0.intersection($1.frame) }
                    guard viewport.width >= 44, viewport.height >= 44 else { return nil }
                    let visible = frame.intersection(viewport)
                    let center = CGPoint(x: frame.midX, y: frame.midY)
                    if visible.height < min(frame.height, 44) || !visible.contains(center) {
                        guard scrolls < 3 else { return nil }
                        let from = app.coordinate(withNormalizedOffset: .zero)
                            .withOffset(CGVector(dx: viewport.midX, dy: viewport.midY))
                        let dy = viewport.height * (center.y > viewport.midY ? -0.35 : 0.35)
                        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: dy)),
                                   withVelocity: .slow, thenHoldForDuration: 0.1)
                        scrolls += 1
                        previous = nil
                        covered = 0
                        continue
                    }
                }
                // The middle of the part of the row on screen: at the largest text the menu can run past the bottom of the
                // screen, and a row whose top 44 points show can be tapped there.
                let center = CGPoint(x: frame.midX, y: (frame.minY + min(frame.maxY, screen.maxY)) / 2)
                // At large text sizes a row can lie below the menu's visible edge while its frame is still on screen,
                // so a tap at its center lands on whatever covers it. Scroll the menu until the row itself is hittable.
                let below = frame.minY > screen.maxY - 44
                let hittable = !below && element.isHittable
                covered = below || hittable ? 0 : covered + 1
                if below || covered >= 4, scrolls < 3, element.exists {
                    app.swipeUp(velocity: .slow)
                    scrolls += 1
                    covered = 0
                    // The swipe can outlast the first window. Require two new reads after it.
                    previous = nil
                    reads = 0
                    deadline = Date.now.addingTimeInterval(10)
                    continue
                }
                if hittable, screen.contains(center) { return center }
            } else {
                covered = 0  // Covered counts only while the row stays where it is.
            }
            previous = usable ? frame : nil
            Thread.sleep(forTimeInterval: 0.25)
        } while reads < 2 || Date.now < deadline
        return nil
    }

    private func assertMacActions(enabled: Bool, in app: XCUIApplication, because reason: String) {
        openManagementMenu(in: app)
        XCTAssertTrue(app.buttons["Mac Actions"].waitForExistence(timeout: 5))
        tapMenuItem("Mac Actions", in: app)
        for title in ["Open Folder", "Show All Windows", "Capture Screen"] {
            let item = app.buttons[title]
            XCTAssertTrue(item.waitForExistence(timeout: 5), "\(title) should stay listed while \(reason).")
            XCTAssertEqual(item.isEnabled, enabled, "\(title) availability is wrong while \(reason).")
        }
        closeMenu(in: app)
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                               object: app.buttons["Show All Windows"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed, "The Mac Actions menu should close.")
    }

    private func removeRegisteredMac(in app: XCUIApplication) {
        openManagementPage("Settings", in: app)
        let remove = app.buttons["Remove Registered Mac"]
        guard settledCenter(of: remove, in: app) != nil, remove.isHittable else {
            return XCTFail("The registration button was not ready in Settings.")
        }
        remove.tap()
        let confirm = app.alerts.buttons["Remove Mac"]
        guard confirm.waitForExistence(timeout: 5) else { return XCTFail("Missing removal confirmation.") }
        confirm.tap()
    }

    private func openManagementPage(_ title: String, in app: XCUIApplication) {
        openManagementMenu(in: app)
        tapMenuItem(title, in: app)
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
    }

    private func closeManagementPage(_ title: String, in app: XCUIApplication) {
        app.buttons["Done"].tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                               object: app.navigationBars[title])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed)
    }

    /// Scrolls until the element is on screen and can take a tap. A list builds only the rows near the screen, so an
    /// element that is not built yet is looked for below first and then above.
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, checkHitPoint: Bool = true) {
        let viewport = app.frame.insetBy(dx: 0, dy: 16)
        // A row off screen can report where it was last laid out, so when a scroll leaves its frame where it was,
        // the other direction is tried.
        var flipped = false
        var last: CGRect?
        for step in 0..<14 {
            if element.exists {
                let frame = element.frame
                // Clear of the navigation bar, which a list scrolls under, and of the keyboard with the bar above its keys.
                let keys = app.keyboards.firstMatch.exists
                let bar = app.navigationBars.firstMatch
                let top = max(viewport.minY, bar.exists && !bar.frame.isEmpty ? bar.frame.maxY : viewport.minY)
                let visible = CGRect(x: viewport.minX, y: top, width: viewport.width,
                                     height: keyboardTop(in: app) - (keys ? 44 : 0) - top)
                if !frame.isEmpty && visible.contains(frame) && (!checkHitPoint || element.isHittable) { return }
                if !frame.isEmpty {
                    if frame == last { flipped.toggle() }
                    last = frame
                    scroll(towardEnd: (frame.minY >= visible.minY) != flipped, in: app)
                    continue
                }
            }
            last = nil
            scroll(towardEnd: step < 6, in: app)
        }
    }

    /// Where the keyboard starts, or the bottom of the screen when there is none.
    private func keyboardTop(in app: XCUIApplication) -> CGFloat {
        let keyboard = app.keyboards.firstMatch
        return keyboard.exists && !keyboard.frame.isEmpty ? keyboard.frame.minY : app.frame.maxY
    }

    /// One slow drag over the part of the screen the keyboard leaves free. A plain swipe on the app starts low on
    /// the screen, on the keys when the keyboard is up, and then moves nothing.
    private func scroll(towardEnd: Bool, in app: XCUIApplication) {
        // The keyboard's frame leaves out the bar above the keys, so the drag starts well clear of it.
        let top = app.frame.minY + 100, bottom = keyboardTop(in: app) - (app.keyboards.firstMatch.exists ? 64 : 24)
        guard bottom - top > 60 else {
            return towardEnd ? app.swipeUp(velocity: .slow) : app.swipeDown(velocity: .slow)
        }
        // Under half the free height at a time, so a row between two drags is not stepped over in both directions.
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let middle = (top + bottom) / 2, half = (bottom - top) * 0.22
        let low = origin.withOffset(CGVector(dx: app.frame.midX, dy: middle + half))
        let high = origin.withOffset(CGVector(dx: app.frame.midX, dy: middle - half))
        let (from, to) = towardEnd ? (low, high) : (high, low)
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    private func registerTestMac(in app: XCUIApplication) throws -> Data {
        let pairingButton = app.buttons["pairingButton"]
        if !pairingButton.waitForExistence(timeout: 2) {
            removeRegisteredMac(in: app)
        }
        XCTAssertTrue(pairingButton.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Register Your Mac"].exists)
        XCTAssertEqual(pairingButton.label, "Show Registration Code")
        if name.contains("TheCatAsksOnceWhetherToReceiveRequests") { saveScreenshot(app, named: "Registration guide") }
        pairingButton.tap()
        let code = app.staticTexts["pairingCode"].label.filter { $0.isASCII && $0.isNumber }
        XCTAssertEqual(code.count, 6)
        let key = SessionCipher.makeKey()
        let badCode = code == "000000" ? "000001" : "000000"
        XCTAssertEqual(try exchange { _ in .pair(code: badCode, key: key) }.0, .rejected)
        XCTAssertEqual(try exchange { _ in .pair(code: code, key: key) }.0, .paired)
        return key
    }

    private func deniedReply(to request: ActionRequest, with metrics: Metrics) -> MacPoll {
        MacPoll(metrics: metrics, receipt: ActionReceipt(id: request.id, outcome: .screenRecordingDenied))
    }

    private func pollAfterActivation(_ update: MacPoll, key: Data) throws -> PhoneStatus {
        let deadline = Date.now.addingTimeInterval(6)
        repeat {
            do {
                return try poll(update, key: key)
            } catch NWError.posix(let code)
                where Date.now < deadline && (code == .ECONNREFUSED || code == .ECONNRESET) {
                Thread.sleep(forTimeInterval: 0.2)
            }
        } while Date.now < deadline
        throw TransportError.activationTimedOut
    }

    /// Polls like the Mac every second while `gesture` runs. When `reply` is set, the Mac answers the
    /// expected request on the next poll, as the real Mac does, instead of waiting for XCUITest to return.
    @discardableResult
    private func withDashboardUpdates(_ update: MacPoll, key: Data, expecting expectedAction: MacAction? = nil,
                                      rejectLoungeReplies: Bool = false,
                                      reply: ((ActionRequest) -> MacPoll)? = nil,
                                      observe: (@Sendable (PhoneStatus) -> Void)? = nil,
                                      refresh: (() throws -> MacPoll)? = nil,
                                      during gesture: () -> Void) throws -> ActionRequest? {
        let initial = try poll(update, key: key)
        observe?(initial)
        XCTAssertNil(initial.action)
        if rejectLoungeReplies { XCTAssertNil(initial.loungeReply) }
        let updates = DashboardUpdates()
        let previousUpdates = dashboardUpdates
        dashboardUpdates = updates
        defer { dashboardUpdates = previousUpdates }
        let queue = DispatchQueue(label: "org.maclounge.uitest.dashboard-updates", qos: .userInteractive)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let stopped = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock<Result<ActionRequest?, Error>>(initialState: .success(nil))
        // The phone can be slow to accept a connection while XCUITest waits for it to settle. Nothing was sent then,
        // so the next poll simply tries again, a few times at most. Any other failure ends the test, including a reply
        // that did not arrive after the poll was sent: the phone delivers an action only once, so polls never repeat it.
        let missedConnections = OSAllocatedUnfairLock(initialState: 0)
        let pollUpdate = { [self] in
            guard !updates.holdsNextUpdate else { return }
            guard case let .success(received) = result.withLock({ $0 }) else { return }
            let answer = received.flatMap { request in reply.map { $0(request) } }
            guard received == nil || answer != nil else { return }
            do {
                let status = try poll(answer ?? refresh?() ?? update, key: key)
                observe?(status)
                if rejectLoungeReplies, status.loungeReply != nil { throw TransportError.unexpectedAction }
                updates.updated()
                missedConnections.withLock { $0 = 0 }
                if let request = status.action {
                    guard expectedAction != nil, received == nil else { throw TransportError.unexpectedAction }
                    result.withLock { $0 = .success(request) }
                }
            } catch TransportError.readTimedOut(Self.challengeStage) where missedConnections.withLock({
                $0 += 1
                return $0 <= 3
            }) {
                // This runs on the poll queue, where XCTContext is not available.
                print("Mock Mac: the phone did not open the connection in time; polling again")
            } catch {
                result.withLock { $0 = .failure(error) }
            }
        }
        timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        timer.setEventHandler(handler: pollUpdate)
        timer.setCancelHandler { stopped.signal() }
        timer.resume()
        gesture()
        // Keep the later action receipt and stale checks free of in-flight updates.
        timer.cancel()
        stopped.wait()
        if expectedAction != nil {
            // Read through the same receiver if the tap finished before the next scheduled poll.
            queue.sync(execute: pollUpdate)
            if reply != nil {
                // Deliver the reply if the request only arrived in that final read.
                queue.sync(execute: pollUpdate)
            }
        }
        let request = try result.withLock { try $0.get() }
        XCTAssertEqual(request?.action, expectedAction)
        return request
    }

    private func poll(_ poll: MacPoll, key: Data) throws -> PhoneStatus {
        let (reply, nonce) = try exchange { nonce in
            .poll(try SessionCipher.seal(poll, key: key, challenge: nonce, direction: .toPhone))
        }
        guard case let .status(payload) = reply else { throw TransportError.invalidResponse }
        return try SessionCipher.open(PhoneStatus.self, sealed: payload, key: key,
                                      challenge: nonce, direction: .toMac)
    }

    private func exchange(_ makeRequest: (Data) throws -> MacRequest) throws -> (PhoneReply, Data) {
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: Wire.usbPort))
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        connection.start(queue: DispatchQueue(label: "org.maclounge.uitest", qos: .userInteractive))
        defer { connection.cancel() }

        let nonce = try receive(SessionCipher.challengeLength, stage: Self.challengeStage, on: connection)
        let sent = XCTestExpectation(description: "request sent")
        let sendError = OSAllocatedUnfairLock<NWError?>(initialState: nil)
        let frame = try Wire.encode(makeRequest(nonce))
        connection.send(content: frame, completion: .contentProcessed { error in
            sendError.withLock { $0 = error }
            sent.fulfill()
        })
        guard XCTWaiter.wait(for: [sent], timeout: 3) == .completed else { throw TransportError.sendTimedOut }
        if let error = sendError.withLock({ $0 }) { throw error }

        // The phone answers a poll on its main actor, which XCUITest can keep busy for a few seconds after a menu tap.
        // The wait stays inside the ten seconds an action may wait for its reply.
        let header = try receive(Wire.headerLength, stage: "response header", timeout: Self.responseTimeout, on: connection)
        let size = try Wire.bodyLength(header)
        let body = try receive(size, stage: "response body", on: connection)
        return (try Wire.decode(PhoneReply.self, body: body), nonce)
    }

    /// The stage before anything is sent, which a poll may therefore try again.
    private static let challengeStage = "USB challenge"
    /// How long a poll waits for the phone to start its reply.
    private static let responseTimeout: TimeInterval = 6

    private enum TransportError: Error {
        case invalidResponse
        case activationTimedOut
        case unexpectedAction
        case sendTimedOut
        case readTimedOut(String)
    }

    private func receive(_ count: Int, stage: String, timeout: TimeInterval = 3,
                         on connection: NWConnection) throws -> Data {
        let ready = XCTestExpectation(description: "read \(stage)")
        let started = Date.now
        let output = OSAllocatedUnfairLock<Result<Data, Error>>(initialState: .failure(TransportError.invalidResponse))
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
            output.withLock {
                if let error {
                    $0 = .failure(error)
                } else if let data, data.count == count {
                    $0 = .success(data)
                }
            }
            ready.fulfill()
        }
        guard XCTWaiter.wait(for: [ready], timeout: timeout) == .completed else {
            throw TransportError.readTimedOut(stage)
        }
        // Slow stages are printed so a failure shows where the time went. Polls also run off the main thread, where
        // XCTContext is not available.
        let waited = Date.now.timeIntervalSince(started)
        if waited > 1 {
            print(String(format: "Mock Mac: read %@ after %.1f s", stage, waited))
        }
        return try output.withLock { try $0.get() }
    }
}

extension DashboardTests {
    /// A menu opened before the Mac's first reading still acts once the readings, the Mac going live and a room arrive
    /// every second while it is open. Its rows reflect the state when it opened; nothing pauses the updates.
    /// A registered iPhone opens on the living room, before the Mac first answers and while it never does: the earlier
    /// split dashboard never shows, not even for a moment, in any light, size or text setting.
    func testRegisteredPhoneShowsOnlyTheLivingRoomBeforeTheMacAnswers() throws {
        for (name, arguments) in [
            ("default", [String]()),
            ("largest text", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]),
            // An install that chose the split dashboard in an earlier release.
            ("earlier classic choice", ["-classicDashboard", "YES"]),
        ] {
            let app = XCUIApplication()
            app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"] + arguments
            app.launch()
            _ = try registerTestMac(in: app)
            app.terminate()
            // No Mac polls from here on: the phone has its registration and nothing else.
            app.launch()
            let room = app.buttons["cpuBowl"]
            let classic = ["statusApple", "metric-CPU", "metric-Memory Used / Total"].map { app.descendants(matching: .any)[$0] }
            let registration = [app.buttons["pairingButton"], app.staticTexts["Register Your Mac"]]
            let start = Date.now
            var sawRoom = false
            while Date.now.timeIntervalSince(start) < 4 {
                XCTAssertFalse(classic.contains { $0.exists }, "\(name): the split dashboard showed")
                XCTAssertFalse(registration.contains { $0.exists }, "\(name): the registration screen showed")
                sawRoom = sawRoom || room.exists
                Thread.sleep(forTimeInterval: 0.1)
            }
            XCTAssertTrue(sawRoom, "\(name): the living room showed before the Mac answered")
            XCTAssertEqual(room.value as? String, "Unavailable", "\(name): no reading yet")
            saveScreenshot(app, named: "Before the Mac answers - " + name)
            app.terminate()
        }
    }

    /// The room keeps the look the Mac last sent across a relaunch with no Mac, and keeps it in landscape, where the
    /// room scrolls instead of switching to another screen.
    func testTheRoomKeepsTheMacsLookWithoutTheMacAndInLandscape() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let room = app.descendants(matching: .any)["livingRoom"]
        try withDashboardUpdates(MacPoll(metrics: loungeMetrics, receipt: nil, darkAppearance: true), key: key) {
            XCTAssertTrue(waitFor(room, value: "Dark, Terracotta", timeout: 8), room.value as? String ?? "")
        }
        app.terminate()
        app.launch()
        XCTAssertTrue(waitFor(room, value: "Dark, Terracotta", timeout: 8), "the last look before the Mac answers")
        saveScreenshot(app, named: "Room after relaunch before the Mac answers")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        // The menu settles once the rotation's animation ends.
        XCTAssertTrue(wait { room.exists && app.buttons["managementMenu"].isHittable }, "the room and its menu in landscape")
        XCTAssertFalse(app.descendants(matching: .any)["metric-CPU"].exists, "No split dashboard card")
        let cat = app.buttons["loungeCat"]
        reveal(cat, in: app)
        XCTAssertTrue(cat.isHittable)
        // The application crop can retain the portrait bounds after rotation.
        let landscape = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        landscape.name = "Landscape before the Mac answers"
        landscape.lifetime = .keepAlways
        add(landscape)
    }

    func testMenuOpenedBeforeTheMacConnectsStillOpensMacAgent() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = RoomMac()
        mac.change {
            $0.add(roomID: "r1", name: "제안서 방", line: RoomLine(seq: 1, author: "Lounge", text: "방을 열었어요"))
        }
        openManagementMenu(in: app)
        XCTAssertTrue(app.buttons["Mac Agent"].waitForExistence(timeout: 5))
        try withRoomUpdates(mac, key: key) {
            XCTAssertTrue(wait { mac.polls >= 3 }, "the Mac went live and sent its room while the menu was open")
            tapMenuItem("Mac Agent", in: app)
            XCTAssertTrue(app.buttons["room"].waitForExistence(timeout: 8), "the row chosen in the open menu acts")
        }
    }

    /// The phone shows a room the Mac shares, sends only about the promise the user chose, and shows each task's real
    /// state and next step as the Mac reports it.
    func testRoomSendsAboutTheChosenPromiseAndShowsTaskStates() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-MacLoungeUITestCatStaysOnCushion", "-AppleLanguages", "(en)"]
        app.launch()
        let key = try registerTestMac(in: app)
        let mac = RoomMac()
        let goals = [RoomInfo.Goal(key: "k1", title: "제안서 PDF", revision: 2, followed: true),
                     RoomInfo.Goal(key: "k2", title: "견적 회신", revision: 1, followed: true)]
        mac.change {
            $0.add(roomID: "r1", name: "제안서 방", line: RoomLine(seq: 1, author: "Lounge", text: "방을 열었어요"))
            $0.update(roomID: "r1", name: "제안서 방", info: RoomInfo(goals: goals, tasks: []))
        }
        try withRoomUpdates(mac, key: key) {
            openManagementMenu(in: app)
            tapMenuItem("Mac Agent", in: app)
            let room = app.buttons["room"]
            guard room.waitForExistence(timeout: 8) else { return XCTFail("Missing room") }
            room.tap()
            XCTAssertTrue(element(containing: "방을 열었어요", in: app).waitForExistence(timeout: 5))
            // Two promises and none chosen: nothing can be sent.
            let field = app.descendants(matching: .any)["roomText"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 3))
            field.tap()
            field.typeText("초안 써 줘")
            let send = app.buttons["roomSend"]
            XCTAssertFalse(send.isEnabled)
            app.buttons.matching(identifier: "roomGoal").element(boundBy: 0).tap()
            turnOn(app.switches["roomMention-claude"])
            XCTAssertTrue(send.isEnabled)
            saveScreenshot(app, named: "Room - chosen promise")
            send.tap()
            XCTAssertTrue(wait { !mac.received.isEmpty }, "the Mac got the post")
            // The host sends back the user's line, a task line and the task's state.
            mac.change {
                $0.add(roomID: "r1", name: "제안서 방", line: RoomLine(seq: 2, author: "나", text: "초안 써 줘"))
                $0.add(roomID: "r1", name: "제안서 방", line: RoomLine(
                    seq: 3, author: "Lounge", text: "Claude에게 과제를 만들었어요. '전달문 복사'로 직접 전달해 주세요."))
                $0.update(roomID: "r1", name: "제안서 방", info: RoomInfo(goals: goals, tasks: [
                    RoomInfo.Task(id: "a1", app: "Claude", goal: "제안서 PDF", revision: 2, state: "직접 전달 대기",
                                  next: "Copy Handoff"),
                ]))
            }
            let task = app.descendants(matching: .any)["roomTask"].firstMatch
            XCTAssertTrue(task.waitForExistence(timeout: 8))
            XCTAssertTrue(task.label.contains("Awaiting handoff"), task.label)
            XCTAssertTrue(task.label.contains("Next: Copy Handoff"), task.label)
            XCTAssertTrue(wait { !app.descendants(matching: .any)["roomPending"].exists }, "the Mac confirmed the post")
            saveScreenshot(app, named: "Room - waiting for handoff")
            // The user copies the handoff on the phone: the Mac asks the host and sends the text back.
            let handoff = app.buttons["roomHandoff"]
            XCTAssertTrue(wait { revealed(handoff, in: app) }, "the copy button shows")
            handoff.tap()
            let copied = app.descendants(matching: .any)["roomHandoffCopied"].firstMatch
            XCTAssertTrue(wait { revealed(copied, in: app) }, "the copy is confirmed")
            XCTAssertTrue(copied.label.contains("Handoff copied."), copied.label)
            saveScreenshot(app, named: "Room - handoff copied")
            mac.change {
                $0.update(roomID: "r1", name: "제안서 방", info: RoomInfo(goals: goals, tasks: [
                    RoomInfo.Task(id: "a1", app: "Claude", goal: "제안서 PDF", revision: 2, state: "사용자 전달 중",
                                  next: "Paste Reply or Stop"),
                ]))
            }
            let answer = app.descendants(matching: .any)["roomAnswer"].firstMatch
            XCTAssertTrue(wait { revealed(answer, in: app) }, "the answer field shows")
            answer.tap()
            answer.typeText("초안입니다")
            let paste = app.buttons["roomPaste"]
            XCTAssertTrue(revealed(paste, in: app))
            paste.tap()
            XCTAssertTrue(wait { mac.tasks.contains { $0.action == .paste } }, "the answer reached the Mac")
            let stop = app.buttons["roomStop"]
            XCTAssertTrue(revealed(stop, in: app))
            stop.tap()
            let confirm = app.buttons["Stop Task"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 3))
            confirm.tap()
            XCTAssertTrue(wait { mac.tasks.contains { $0.action == .stop } }, "the stop reached the Mac")
            XCTAssertTrue(wait { !app.keyboards.firstMatch.exists }, "the keyboard closes once the stop is chosen")
            // An older host refuses the stop: the phone says so and how to send it again from the Mac, then clears.
            mac.refused = "Mac의 라운지 호스트가 요청 1건을 받지 않았어요."
            let refused = app.descendants(matching: .any)["roomRefused"].firstMatch
            XCTAssertTrue(wait { revealed(refused, in: app) }, "the refusal shows on the phone")
            XCTAssertTrue(refused.label.contains("받지 않았어요"), refused.label)
            mac.refused = nil
            XCTAssertTrue(wait { !refused.exists }, "sent again from the Mac, the notice goes")
            // The answer the user carried back arrives, labelled as such.
            mac.change {
                $0.add(roomID: "r1", name: "제안서 방", line: RoomLine(seq: 4, author: "Claude", text: "초안입니다",
                                                                    label: "사용자 전달"))
                // The lounge's note comes in the same batch, after the answer.
                $0.add(roomID: "r1", name: "제안서 방", line: RoomLine(seq: 5, author: "Lounge", text: "답이 도착했어요"))
                $0.update(roomID: "r1", name: "제안서 방", info: RoomInfo(goals: goals, tasks: [
                    RoomInfo.Task(id: "a1", app: "Claude", goal: "제안서 PDF", revision: 2, state: "답변 도착", next: ""),
                ]))
            }
            XCTAssertTrue(element(containing: "초안입니다", in: app).waitForExistence(timeout: 8))
            XCTAssertTrue(wait { task.label.contains("Reply received") }, task.label)
            // The copy notice belonged to the step before: it goes once the answer is in.
            XCTAssertTrue(wait { !copied.exists }, "the copy notice goes once the answer is in")
            // The answer is also named next to the message field, where a small screen with the keyboard up still shows it.
            let arrived = app.descendants(matching: .any)["roomArrived"].firstMatch
            XCTAssertTrue(wait { revealed(arrived, in: app) }, "the new answer is named by the message field")
            XCTAssertTrue(arrived.descendants(matching: .staticText)
                .matching(NSPredicate(format: "label CONTAINS %@", "초안입니다")).firstMatch.exists)
            // Showing it takes the conversation to that line and clears the notice.
            app.buttons["roomArrivedShow"].tap()
            let line = app.staticTexts
                .matching(NSPredicate(format: "label == %@", "Claude, Manual handoff, 초안입니다")).firstMatch
            let bar = app.navigationBars["제안서 방"]
            // Let Show in Chat finish scrolling on its own before asking XCTest for a hit point.
            var previous: CGRect?
            XCTAssertTrue(wait {
                let frame = line.exists ? line.frame : .null
                defer { previous = frame }
                return !frame.isEmpty && frame == previous && app.frame.contains(frame)
                    && bar.exists && frame.minY >= bar.frame.maxY && line.isHittable
            }, "the answer's line is on screen")
            XCTAssertTrue(wait { !arrived.exists }, "the notice goes once the line is shown")
            // The chosen promise is corrected while the user writes again: the choice is dropped and the reason shown.
            reveal(field, in: app)
            field.tap()
            field.typeText("다시")
            XCTAssertTrue(send.isEnabled)
            mac.change {
                $0.update(roomID: "r1", name: "제안서 방", info: RoomInfo(goals: [
                    RoomInfo.Goal(key: "k1", title: "제안서 PDF", revision: 3, followed: true), goals[1],
                ], tasks: []))
            }
            let changed = app.descendants(matching: .any)["roomGoalChanged"].firstMatch
            XCTAssertTrue(wait { revealed(changed, in: app) }, "the change shows")
            XCTAssertTrue(changed.label.contains("from version 2 to 3"), changed.label)
            reveal(send, in: app)
            XCTAssertFalse(send.isEnabled)
            // With the keyboard still up and the send button in view, the reason it stopped is right there, whole.
            let blocked = app.descendants(matching: .any)["roomSendBlocked"].firstMatch
            XCTAssertTrue(wait { revealed(blocked, in: app) }, "why sending stopped shows by the send button")
            XCTAssertTrue(blocked.label.contains("from version 2 to 3"), blocked.label)
            XCTAssertTrue(app.frame.contains(blocked.frame), "the whole notice is on screen")
            saveScreenshot(app, named: "Room - promise changed")
        }
        XCTAssertEqual(mac.tasks.map(\.action), [.handoff, .paste, .stop], "each step reached the Mac once")
        XCTAssertEqual(mac.tasks.first { $0.action == .paste }?.text, "초안입니다")
        let post = try XCTUnwrap(mac.received.first)
        XCTAssertEqual(mac.received.count, 1, "the post reached the Mac once")
        XCTAssertEqual(post.text, "초안 써 줘")
        XCTAssertEqual(post.address, RoomAddress(goal: "k1", revision: 2, mentions: ["claude"], team: false))
    }

    /// Scrolls until the element is on screen, so a tap never lands on a hidden spot.
    @discardableResult
    /// Scrolls the element into view, up or down, and says whether it can be touched there. Named apart from
    /// reveal(_:in:checkHitPoint:) so that calls to that one, which scroll both ways, never resolve to this.
    /// Opens Mac Storage from the marked box: a tap opens it, unless the tap first brings back the cat's words, whose
    /// Review Files button opens it.
    private func openStorageFromBox(_ app: XCUIApplication) {
        let box = app.buttons["signalBox"]
        let page = app.navigationBars["Mac Storage"]
        reveal(box, in: app)
        box.tap()
        if page.waitForExistence(timeout: 3) { return }
        let review = app.buttons["boxReview"]
        if review.exists { reveal(review, in: app); review.tap() } else { box.tap() }
        XCTAssertTrue(page.waitForExistence(timeout: 5), "The box opens Mac Storage.")
    }

    private func revealed(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        reveal(element, in: app)
        // A row the list has not laid out has no frame, and asking whether it can be tapped would fail the test.
        return element.exists && !element.frame.isEmpty && element.isHittable
    }

    private func element(containing text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func turnOn(_ toggle: XCUIElement) {
        guard toggle.waitForExistence(timeout: 3) else { return XCTFail("Missing " + toggle.identifier) }
        // The switch itself, not the middle of its row, which a Form row may not pass on.
        let inner = toggle.switches.firstMatch
        (inner.exists ? inner : toggle).tap()
        XCTAssertTrue(wait { toggle.value as? String == "1" }, "turned on " + toggle.identifier)
    }

    private func wait(timeout: TimeInterval = 8, until done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() {
            if Date() > deadline { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return true
    }

    /// Polls the phone every second as a Mac that shares rooms would, while the test works the screen.
    private func withRoomUpdates(_ mac: RoomMac, key: Data, during gesture: () -> Void) throws {
        let queue = DispatchQueue(label: "org.maclounge.uitest.rooms")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let stopped = DispatchSemaphore(value: 0)
        let failure = OSAllocatedUnfairLock<Error?>(initialState: nil)
        let missed = OSAllocatedUnfairLock(initialState: 0)
        timer.schedule(deadline: .now(), repeating: .seconds(1))
        timer.setEventHandler { [self] in
            guard failure.withLock({ $0 }) == nil else { return }
            let update = MacPoll(metrics: loungeMetrics, receipt: nil, roomCapabilities: [RoomSync.capability],
                                 room: mac.next(), loungeRefused: mac.refused)
            do {
                mac.receive(try poll(update, key: key).room)
                missed.withLock { $0 = 0 }
            } catch where missed.withLock({
                $0 += 1
                return $0 <= 5
            }) {
                // Room frames repeat until confirmed, so a lost exchange while XCUITest keeps the phone busy only
                // delays them. Several in a row still end the test.
                print("Mock Mac: poll failed (\(error)); polling again")
            } catch {
                failure.withLock { $0 = error }
            }
        }
        timer.setCancelHandler { stopped.signal() }
        timer.resume()
        gesture()
        timer.cancel()
        stopped.wait()
        if let error = failure.withLock({ $0 }) { throw error }
    }
}

/// A Mac that sends rooms one frame per poll and takes what the phone writes, as the Mac app does.
private final class RoomMac: @unchecked Sendable {
    private let lock = NSLock()
    private var outbox = RoomOutbox(sessionID: "ui-rooms")
    private var posts: [RoomFrame] = []
    private var refusedNotice: String?

    /// What the Mac says about requests its lounge host refused, as MacLink sends it with every poll.
    var refused: String? {
        get { lock.withLock { refusedNotice } }
        set { lock.withLock { refusedNotice = newValue } }
    }

    func change(_ apply: (inout RoomOutbox) -> Void) { lock.withLock { apply(&outbox) } }
    func next() -> RoomFrame? { lock.withLock { outbox.next() } }
    private var pollCount = 0
    /// Polls the phone has answered, with or without a room frame.
    var polls: Int { lock.withLock { pollCount } }

    func receive(_ frame: RoomFrame?) {
        lock.withLock { pollCount += 1 }
        guard let frame else { return }
        lock.withLock {
            guard let taken = outbox.receive(frame) else { return }
            posts.append(taken)
            // As the Mac app does once the host answers a handoff the phone asked for.
            if taken.action == .handoff, let room = taken.roomID, let task = taken.taskID {
                outbox.handoff(roomID: room, task: task, text: "[Claude에게] 초안을 써 주세요\n(과제 \(task))")
            }
        }
    }
    var received: [RoomFrame] { lock.withLock { posts.filter { $0.kind == .post } } }
    var tasks: [RoomFrame] { lock.withLock { posts.filter { $0.kind == .task } } }
}
