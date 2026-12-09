import Foundation
import MacLoungeKit
import Network
import os
import XCTest

final class DashboardTests: XCTestCase {
    func testDecoratingLoungeUpdatesHomeAndSurvivesRelaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        let update = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 54_240_000_000, memoryTotal: 68_720_000_000,
                             diskFree: 112_310_000_000, memoryPressure: .warning, diskTotal: 994_660_000_000),
            receipt: nil
        )
        let cat = app.buttons["loungeCat"]
        guard cat.waitForExistence(timeout: 5) else {
            return XCTFail("The resting cat should appear on the paired home.")
        }
        XCTAssertEqual(cat.label, "Sleeping cat")
        try withDashboardUpdates(update, key: key) {
            openManagementPage("Decorate Lounge", in: app)
            let terracotta = app.buttons["loungeTheme-terracotta"]
            XCTAssertTrue(terracotta.waitForExistence(timeout: 5))
            terracotta.tap()
            XCTAssertTrue(terracotta.isSelected)
            closeManagementPage("Decorate Lounge", in: app)
            XCTAssertEqual(cat.value as? String, "Terracotta, resting")
            saveScreenshot(app, named: "Home - Terracotta")

            let restingFrame = cat.frame
            cat.tap()
            XCTAssertEqual(cat.frame, restingFrame)
            XCTAssertFalse(app.navigationBars["Decorate Lounge"].exists)
            XCTAssertTrue(app.descendants(matching: .any)["metricsHistory"].isHittable)

            openManagementPage("Decorate Lounge", in: app)
            let sage = app.buttons["loungeTheme-sage"]
            reveal(sage, in: app)
            sage.tap()
            XCTAssertTrue(sage.isSelected)
            saveScreenshot(app, named: "Decorate Lounge")
            closeManagementPage("Decorate Lounge", in: app)
            XCTAssertEqual(cat.value as? String, "Sage, resting")
            saveScreenshot(app, named: "Home - Sage")
        }

        app.terminate()
        app.launch()
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        XCTAssertEqual(cat.value as? String, "Sage, resting")
    }

    private func saveScreenshot(_ app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testFittingDashboardKeepsControlsInPlaceAfterGutterDrags() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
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
        let header = app.staticTexts["MacLounge"]
        let card = app.descendants(matching: .any)["linkStatus"]
        let cat = app.buttons["loungeCat"]
        let controls = [header, card, app.buttons["managementMenu"], cat]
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
        let action = try XCTUnwrap(withDashboardUpdates(update, key: key, expecting: .openFolder) {
            tapMacAction("Open Folder", in: app)
        })
        XCTAssertEqual(action.action, .openFolder)
        let completed = MacPoll(metrics: update.metrics, receipt: ActionReceipt(id: action.id, outcome: .completed))
        try withDashboardUpdates(completed, key: key) {
            let feedback = app.staticTexts["actionFeedback"]
            XCTAssertTrue(feedback.waitForExistence(timeout: 3))
            XCTAssertEqual(feedback.label, "Action completed.")
            XCTAssertEqual(cat.frame, restingLoungeFrame, "The action result should fit without moving the lounge.")
            checkGutterDrags()
            XCTAssertEqual(feedback.label, "Action completed.")
        }
    }

    func testMetricCardsSwitchTogetherAndKeepTheDashboardStable() throws {
        let app = XCUIApplication()
        app.launch()
        let key = try registerTestMac(in: app)
        let metrics = Metrics(cpuPercent: 37, memoryUsed: 54_240_000_000, memoryTotal: 68_720_000_000,
                              diskFree: 112_310_000_000, memoryPressure: .warning, diskTotal: 994_660_000_000)
        let update = MacPoll(metrics: metrics, receipt: nil)
        let elements = app.descendants(matching: .any)
        let cpuHistory = elements.matching(NSPredicate(format: "label == %@", "CPU Usage History")).firstMatch
        let memoryHistory = elements.matching(NSPredicate(format: "label == %@", "Memory Usage History")).firstMatch
        let cpuValue = elements["metric-CPU"]
        let memoryValue = elements["metric-Memory Used / Total"]
        let pressure = elements["pressureStatus"]
        let disk = elements["metric-Disk Free / Total"]
        let cat = app.buttons["loungeCat"]
        let rangeButtons = HistoryRange.allCases.map { app.buttons[$0.displayName] }
        let fixedControls = [elements["linkStatus"], pressure, disk, cat] + rangeButtons

        try withDashboardUpdates(update, key: key) {
            guard cpuHistory.waitForExistence(timeout: 12) else {
                return XCTFail("CPU usage did not appear.")
            }
            XCTAssertEqual(cpuValue.value as? String, "37%")
            XCTAssertTrue((memoryValue.value as? String)?.contains("/") == true, "Memory stays readable on the CPU phase.")
            XCTAssertEqual(elements.matching(identifier: "metric-Memory Used / Total").count, 1)
            XCTAssertTrue((disk.value as? String)?.contains("/") == true, "Disk free and total belong to one row.")
            XCTAssertLessThan(memoryValue.frame.maxY, disk.frame.minY)
            XCTAssertEqual(pressure.label, "Memory Pressure")
            XCTAssertEqual(pressure.value as? String, "Warning")
            XCTAssertEqual(elements.matching(identifier: "metricsHistory").count, 1)
            let fixedFrames = fixedControls.map { $0.frame }
            XCTAssertTrue(fixedFrames.allSatisfy { !$0.isEmpty })
            let cpuGraphFrame = cpuHistory.frame
            XCTAssertGreaterThanOrEqual(cpuGraphFrame.height, 90)
            for button in rangeButtons {
                XCTAssertGreaterThanOrEqual(button.frame.width, 43.99)
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.99)
            }
            XCTAssertGreaterThan(cat.frame.minY, cpuGraphFrame.maxY)
            XCTAssertTrue(app.frame.contains(cat.frame))

            app.buttons["30 min"].tap()
            guard memoryHistory.waitForExistence(timeout: 12) else {
                return XCTFail("The CPU card never switched to memory usage.")
            }
            XCTAssertTrue((elements["metricsHistory"].value as? String)?.contains("30 min") == true)
            XCTAssertTrue((elements["metricsHistory"].value as? String)?.contains("0 to 100 percent") == true)
            XCTAssertEqual(elements["metricsHistory"].frame, cpuGraphFrame, "The graph stays aligned when memory has longer values.")
            XCTAssertEqual(elements.matching(identifier: "metricsHistory").count, 1)
            XCTAssertEqual(cpuValue.value as? String, "37%")
            XCTAssertEqual(elements.matching(identifier: "metric-CPU").count, 1)
            XCTAssertLessThan(cpuValue.frame.maxY, disk.frame.minY)
            XCTAssertTrue((memoryValue.value as? String)?.contains("/") == true)
            XCTAssertEqual(pressure.value as? String, "Warning")
            XCTAssertEqual(fixedControls.map { $0.frame }, fixedFrames)
        }

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        XCTAssertTrue(cpuHistory.waitForExistence(timeout: 4))
        XCTAssertTrue((cpuHistory.value as? String)?.contains("30 min") == true)

        XCTAssertTrue(memoryHistory.waitForExistence(timeout: 12))
        XCTAssertTrue(cpuHistory.waitForExistence(timeout: 12))
        XCTAssertTrue((cpuHistory.value as? String)?.contains("30 min") == true)
    }

    func testPairRefreshActionReceiptStaleAndForegroundRecovery() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR"]
        app.launch()
        let key = try registerTestMac(in: app)

        let metrics = Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000,
                              memoryTotal: 20_000_000_000, diskFree: 30_000_000_000,
                              memoryPressure: .warning, diskTotal: 100_000_000_000)
        let update = MacPoll(metrics: metrics, receipt: nil)
        XCTAssertNil(try poll(update, key: key).action)
        let link = app.descendants(matching: .any)["linkStatus"]
        XCTAssertTrue(link.label.contains("Connected via USB"))
        let elements = app.descendants(matching: .any)
        let history = elements["metricsHistory"]
        let memoryHistory = elements.matching(NSPredicate(format: "label == %@", "Memory Usage History")).firstMatch
        let pressure = elements["pressureStatus"]
        try withDashboardUpdates(update, key: key) {
            guard memoryHistory.waitForExistence(timeout: 12) else {
                return XCTFail("The memory card did not appear under a Korean system locale.")
            }
            XCTAssertEqual(pressure.label, "Memory Pressure")
            XCTAssertEqual(pressure.value as? String, "Warning")
        }
        XCTAssertTrue(["CPU Usage History", "Memory Usage History"].contains(history.label))
        XCTAssertTrue((history.value as? String)?.contains("0 to 100 percent") == true)
        XCTAssertTrue((history.value as? String)?.contains("10 min") == true)
        app.buttons["30 min"].tap()
        XCTAssertTrue((history.value as? String)?.contains("30 min") == true)
        app.buttons["1 hr"].tap()
        XCTAssertTrue((history.value as? String)?.contains("1 hr") == true)
        app.buttons["10 min"].tap()
        let fullDisk = elements["metric-Disk Free / Total"]
        XCTAssertTrue((fullDisk.value as? String)?.contains("/") == true)
        XCTAssertFalse(elements["metric-Disk Free"].exists)
        XCTAssertFalse(elements["metric-Disk Total"].exists)
        XCTAssertTrue(app.buttons["loungeCat"].isHittable)

        let staleNotice = app.staticTexts["Showing the last received readings."]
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
        XCTAssertTrue(app.staticTexts["actionFeedback"].label.contains("Allow screen recording"))
        assertMacActions(enabled: false, in: app, because: "updates are paused", thenTap: "Open Folder")

        XCUIDevice.shared.press(.home)
        app.activate()
        let hiddenStorage = MacPoll(metrics: metrics.withoutDiskSpace(), receipt: nil)
        XCTAssertNil(try pollAfterActivation(hiddenStorage, key: key).action)
        XCTAssertTrue(link.label.contains("Connected via USB"))
        XCTAssertFalse(fullDisk.exists)
        XCTAssertFalse(elements["metric-Disk Free"].exists)
        XCTAssertFalse(elements["metric-Disk Total"].exists)

        let oldMetrics = Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000,
                                 memoryTotal: 20_000_000_000, diskFree: 30_000_000_000)
        XCTAssertNil(try poll(MacPoll(metrics: oldMetrics, receipt: nil), key: key).action)
        XCTAssertTrue(elements["metric-Disk Free"].exists)
        XCTAssertFalse((elements["metric-Disk Free"].value as? String)?.contains("/") == true)
        XCTAssertFalse(fullDisk.exists)
        XCTAssertFalse(elements["metric-Disk Total"].exists)

        removeRegisteredMac(in: app)
        let pairingButton = app.buttons["pairingButton"]
        XCTAssertTrue(pairingButton.waitForExistence(timeout: 5))
        pairingButton.tap()
        let replacementCode = app.staticTexts["pairingCode"].label.filter { $0.isASCII && $0.isNumber }
        XCTAssertEqual(try exchange { _ in .pair(code: replacementCode, key: SessionCipher.makeKey()) }.0, .paired)
        XCTAssertTrue((history.value as? String)?.contains("0 readings") == true)
        guard memoryHistory.waitForExistence(timeout: 12) else {
            return XCTFail("The memory card did not appear after registration was replaced.")
        }
        XCTAssertEqual(pressure.label, "Memory Pressure")
        XCTAssertEqual(pressure.value as? String, "Unavailable")
        XCTAssertEqual(try exchange { nonce in
            .poll(try SessionCipher.seal(update, key: key, challenge: nonce, direction: .toPhone))
        }.0, .rejected)
    }

    func testPendingActionKeepsMacActionsUnavailableUntilItsReceipt() throws {
        let app = XCUIApplication()
        // The frozen link clock keeps the pending action from expiring while XCUITest opens menus.
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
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
            assertMacActions(enabled: false, in: app, because: "the previous action is still waiting for its receipt",
                             thenTap: "Capture Screen")
            XCTAssertEqual(feedback.label, "Waiting for the Mac…")
        }

        let completed = MacPoll(metrics: update.metrics, receipt: ActionReceipt(id: request.id, outcome: .completed))
        try withDashboardUpdates(completed, key: key) {
            XCTAssertEqual(feedback.label, "Action completed.")
            assertMacActions(enabled: true, in: app, because: "the receipt for the pending action arrived")
        }
        let next = try XCTUnwrap(withDashboardUpdates(update, key: key, expecting: .captureScreen,
                                                      reply: { self.deniedReply(to: $0, with: update.metrics) }) {
            tapMacAction("Capture Screen", in: app)
        })
        XCTAssertNotEqual(next.id, request.id)
        XCTAssertEqual(feedback.label, "Allow screen recording on your Mac to take a screenshot.")
    }

    func testAccessibilityTextKeepsLoungeAndMacActionsReachable() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let key = try registerTestMac(in: app)
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()

        let sample = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000,
                             memoryTotal: 20_000_000_000, diskFree: 30_000_000_000,
                             memoryPressure: .warning, diskTotal: 100_000_000_000),
            receipt: nil
        )
        XCTAssertNil(try pollAfterActivation(sample, key: key).action)
        let history = app.descendants(matching: .any)["metricsHistory"]
        reveal(history, in: app)
        XCTAssertTrue(history.isHittable)

        let rangeMenu = app.buttons["metricsHistoryRangeMenu"]
        let thirtyMinutes = app.buttons["30 min"]
        if rangeMenu.exists {
            reveal(rangeMenu, in: app)
            XCTAssertEqual(rangeMenu.value as? String, "10 min")
            rangeMenu.tap()
            XCTAssertTrue(thirtyMinutes.waitForExistence(timeout: 5))
            thirtyMinutes.tap()
            XCTAssertEqual(rangeMenu.value as? String, "30 min")
        } else {
            XCTAssertGreaterThan(app.frame.width, 375, "Compact screens need an unwrapped History Range menu.")
            reveal(thirtyMinutes, in: app)
            thirtyMinutes.tap()
        }
        XCTAssertTrue((history.value as? String)?.contains("30 min") == true)

        let cat = app.buttons["loungeCat"]
        reveal(cat, in: app)
        XCTAssertTrue(cat.isHittable)
        saveScreenshot(app, named: "Largest text - lounge")
        let request = try XCTUnwrap(withDashboardUpdates(sample, key: key, expecting: .captureScreen,
                                                         reply: { self.deniedReply(to: $0, with: sample.metrics) }) {
            reveal(app.buttons["managementMenu"], in: app)
            tapMacAction("Capture Screen", in: app)
        })
        XCTAssertEqual(request.action, .captureScreen)

        let denied = MacPoll(metrics: sample.metrics,
                            receipt: ActionReceipt(id: request.id, outcome: .screenRecordingDenied))
        try withDashboardUpdates(denied, key: key) {
            let feedback = app.staticTexts["actionFeedback"]
            reveal(feedback, in: app)
            XCTAssertTrue(feedback.isHittable)
            XCTAssertEqual(feedback.label, "Allow screen recording on your Mac to take a screenshot.")
            reveal(cat, in: app)
            XCTAssertTrue(cat.isHittable)
        }
    }

    private func tapMacAction(_ title: String, in app: XCUIApplication) {
        app.buttons["managementMenu"].tap()
        app.buttons["Mac Actions"].tap()
        app.buttons[title].tap()
    }

    private func assertMacActions(enabled: Bool, in app: XCUIApplication, because reason: String,
                                  thenTap attempted: String? = nil) {
        app.buttons["managementMenu"].tap()
        let submenu = app.buttons["Mac Actions"]
        XCTAssertTrue(submenu.waitForExistence(timeout: 5))
        submenu.tap()
        for title in ["Open Folder", "Show All Windows", "Capture Screen"] {
            let item = app.buttons[title]
            XCTAssertTrue(item.waitForExistence(timeout: 5), "\(title) should stay listed while \(reason).")
            XCTAssertEqual(item.isEnabled, enabled, "\(title) availability is wrong while \(reason).")
        }
        if let attempted { app.buttons[attempted].tap() }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.87)).tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                               object: app.buttons["Show All Windows"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed, "The Mac Actions menu should close.")
    }

    private func removeRegisteredMac(in app: XCUIApplication) {
        openManagementPage("Settings", in: app)
        app.buttons["Remove Registered Mac"].tap()
        let confirm = app.alerts.buttons["Remove Mac"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
    }

    private func openManagementPage(_ title: String, in app: XCUIApplication) {
        app.buttons["managementMenu"].tap()
        app.buttons[title].tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
    }

    private func closeManagementPage(_ title: String, in app: XCUIApplication) {
        app.buttons["Done"].tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                               object: app.navigationBars[title])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        let viewport = app.frame.insetBy(dx: 0, dy: 16)
        for _ in 0..<6 {
            if element.exists {
                let frame = element.frame
                if !frame.isEmpty && viewport.contains(frame) && element.isHittable { return }
                if !frame.isEmpty && frame.minY < viewport.minY {
                    app.swipeDown(velocity: .slow)
                    continue
                }
            }
            app.swipeUp(velocity: .slow)
        }
    }

    private func registerTestMac(in app: XCUIApplication) throws -> Data {
        let pairingButton = app.buttons["pairingButton"]
        if !pairingButton.waitForExistence(timeout: 2) {
            removeRegisteredMac(in: app)
        }
        XCTAssertTrue(pairingButton.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Register Your Mac"].exists)
        XCTAssertEqual(pairingButton.label, "Show Registration Code")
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
                                      reply: ((ActionRequest) -> MacPoll)? = nil,
                                      during gesture: () -> Void) throws -> ActionRequest? {
        XCTAssertNil(try poll(update, key: key).action)
        let queue = DispatchQueue(label: "org.maclounge.uitest.dashboard-updates")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let stopped = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock<Result<ActionRequest?, Error>>(initialState: .success(nil))
        let pollUpdate = { [self] in
            guard case let .success(received) = result.withLock({ $0 }) else { return }
            let answer = received.flatMap { request in reply.map { $0(request) } }
            guard received == nil || answer != nil else { return }
            do {
                if let request = try poll(answer ?? update, key: key).action {
                    guard expectedAction != nil, received == nil else { throw TransportError.unexpectedAction }
                    result.withLock { $0 = .success(request) }
                }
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
        connection.start(queue: DispatchQueue(label: "org.maclounge.uitest"))
        defer { connection.cancel() }

        let nonce = try receive(SessionCipher.challengeLength, stage: "USB challenge", on: connection)
        let sent = XCTestExpectation(description: "request sent")
        let sendError = OSAllocatedUnfairLock<NWError?>(initialState: nil)
        let frame = try Wire.encode(makeRequest(nonce))
        connection.send(content: frame, completion: .contentProcessed { error in
            sendError.withLock { $0 = error }
            sent.fulfill()
        })
        guard XCTWaiter.wait(for: [sent], timeout: 3) == .completed else { throw TransportError.sendTimedOut }
        if let error = sendError.withLock({ $0 }) { throw error }

        let header = try receive(Wire.headerLength, stage: "response header", on: connection)
        let size = try Wire.bodyLength(header)
        let body = try receive(size, stage: "response body", on: connection)
        return (try Wire.decode(PhoneReply.self, body: body), nonce)
    }

    private enum TransportError: Error {
        case invalidResponse
        case activationTimedOut
        case unexpectedAction
        case sendTimedOut
        case readTimedOut(String)
    }

    private func receive(_ count: Int, stage: String, on connection: NWConnection) throws -> Data {
        let ready = XCTestExpectation(description: "read \(stage)")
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
        guard XCTWaiter.wait(for: [ready], timeout: 3) == .completed else {
            throw TransportError.readTimedOut(stage)
        }
        return try output.withLock { try $0.get() }
    }
}
