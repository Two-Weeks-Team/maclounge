import Foundation
import MacLoungeKit
import Network
import os
import XCTest

final class DashboardTests: XCTestCase {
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
        let run = app.buttons["runAction"]
        let bottomKey = app.buttons[MacAction.showWindows.rawValue]
        let controls = [header, card, run, bottomKey]
        let upperGutter = app.coordinate(withNormalizedOffset: CGVector(dx: 0.975, dy: 0.38))
        let lowerGutter = app.coordinate(withNormalizedOffset: CGVector(dx: 0.975, dy: 0.66))

        func checkGutterDrags() {
            let frames = controls.map { $0.frame }
            XCTAssertTrue(controls.allSatisfy { $0.isHittable })
            for (start, end) in [(lowerGutter, upperGutter), (upperGutter, lowerGutter)] {
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 1)
                XCTAssertEqual(controls.map { $0.frame }, frames)
                XCTAssertEqual(app.staticTexts["selectedAction"].label, "Open Folder")
            }
        }

        try withDashboardUpdates(update, key: key, during: checkGutterDrags)
        let restingRunFrame = run.frame
        run.tap()
        let action = try XCTUnwrap(poll(update, key: key).action)
        XCTAssertEqual(action.action, .openFolder)
        let completed = MacPoll(metrics: update.metrics, receipt: ActionReceipt(id: action.id, outcome: .completed))
        try withDashboardUpdates(completed, key: key) {
            let feedback = app.staticTexts["actionFeedback"]
            XCTAssertTrue(feedback.waitForExistence(timeout: 3))
            XCTAssertEqual(feedback.label, "Action completed.")
            XCTAssertEqual(run.frame, restingRunFrame, "The action result should fit without moving the wheel.")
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
        let run = app.buttons["runAction"]
        let favoriteKeys = MacAction.allCases.map { app.buttons[$0.rawValue] }
        let rangeButtons = HistoryRange.allCases.map { app.buttons[$0.displayName] }
        let fixedControls = [elements["linkStatus"], pressure, disk, run] + favoriteKeys + rangeButtons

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
            // The center button uses the dial's scale factor plus its 6-point rim.
            let wheelRadius = (run.frame.width - 6) / 0.66
            if app.frame.width >= 390 && app.frame.height >= 820 {
                let bottomGap = app.frame.maxY - run.frame.midY - wheelRadius
                XCTAssertGreaterThanOrEqual(wheelRadius * 2, 295)
                XCTAssertTrue((24...88).contains(bottomGap), "Wheel bottom gap: \(bottomGap) pt")
            }
            for favorite in favoriteKeys {
                let hitArea = favorite.frame
                let dx = max(hitArea.minX - run.frame.midX, run.frame.midX - hitArea.maxX, 0)
                let dy = max(hitArea.minY - run.frame.midY, run.frame.midY - hitArea.maxY, 0)
                XCTAssertGreaterThanOrEqual(hypot(dx, dy), wheelRadius - 1)
            }

            app.buttons["30 min"].tap()
            guard memoryHistory.waitForExistence(timeout: 12) else {
                return XCTFail("The CPU card never switched to memory usage.")
            }
            XCTAssertEqual(elements.matching(identifier: "metricsHistory").count, 1)
            XCTAssertEqual(cpuValue.value as? String, "37%")
            XCTAssertEqual(elements.matching(identifier: "metric-CPU").count, 1)
            XCTAssertLessThan(cpuValue.frame.maxY, disk.frame.minY)
            XCTAssertTrue((memoryValue.value as? String)?.contains("/") == true)
            XCTAssertEqual(pressure.value as? String, "Warning")
            XCTAssertTrue((memoryHistory.value as? String)?.contains("30 min") == true)
            XCTAssertTrue((memoryHistory.value as? String)?.contains("0 to 100 percent") == true)
            XCTAssertEqual(memoryHistory.frame, cpuGraphFrame, "The graph stays aligned when memory has longer values.")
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
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "USB dashboard (simulator fixture)"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let run = app.buttons["runAction"]
        if !run.isHittable { app.swipeUp() }
        for action in MacAction.allCases {
            let favorite = app.buttons[action.rawValue]
            XCTAssertTrue(favorite.isHittable)
            XCTAssertGreaterThanOrEqual(favorite.frame.width, 43.99)
            XCTAssertGreaterThanOrEqual(favorite.frame.height, 43.99)
            XCTAssertLessThanOrEqual(favorite.frame.width, 52)
        }
        if app.frame.width >= 375 {
            XCTAssertGreaterThan(run.frame.width, 68)
        }

        let staleNotice = app.staticTexts["Showing the last received readings."]
        try withDashboardUpdates(update, key: key) {
            XCTAssertTrue(link.label.contains("Connected via USB"))
            XCTAssertFalse(staleNotice.exists)

            let center = run.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let dx = run.frame.width * 0.5
            let dy = run.frame.height * 0.9
            center.withOffset(CGVector(dx: -dx, dy: -dy)).press(forDuration: 0.05, thenDragTo:
                center.withOffset(CGVector(dx: dx, dy: -dy)))
            XCTAssertEqual(app.staticTexts["selectedAction"].label, "Show All Windows")
        }

        app.buttons[MacAction.captureScreen.rawValue].tap()
        XCTAssertNil(try poll(update, key: key).action)
        app.buttons["runAction"].tap()
        let action = try XCTUnwrap(poll(update, key: key).action)
        XCTAssertEqual(action.action, .captureScreen)
        let denied = MacPoll(metrics: metrics, receipt: ActionReceipt(id: action.id, outcome: .screenRecordingDenied))
        let deniedReply = try poll(denied, key: key)
        XCTAssertNil(deniedReply.action)
        XCTAssertTrue(app.staticTexts["actionFeedback"].label.contains("Allow screen recording"))

        XCTAssertTrue(staleNotice.waitForExistence(timeout: 12),
                      "The dashboard should mark the last readings as stale after polling stops.")
        XCTAssertTrue(link.label.contains("Updates Paused"))
        XCTAssertTrue(app.staticTexts["actionFeedback"].label.contains("Allow screen recording"))
        XCTAssertFalse(app.buttons["runAction"].isEnabled)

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

        app.buttons["Registration Settings"].tap()
        app.buttons["Remove Registered Mac"].tap()
        app.buttons["Remove Mac"].tap()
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

    func testAccessibilityTextKeepsFavoriteKeysAndRunReachable() throws {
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

        for action in MacAction.allCases {
            let button = app.buttons[action.rawValue]
            reveal(button, in: app)
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.width, 43.99)
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.99)
            button.tap()
            XCTAssertTrue(button.isSelected)
        }

        let run = app.buttons["runAction"]
        reveal(run, in: app)
        XCTAssertTrue(run.isHittable)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Accessible controls at largest text size"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertNil(try poll(sample, key: key).action)
        XCTAssertTrue(run.isEnabled)
        run.tap()
        let request = try XCTUnwrap(poll(sample, key: key).action)
        XCTAssertEqual(request.action, .captureScreen)

        let denied = MacPoll(metrics: sample.metrics,
                            receipt: ActionReceipt(id: request.id, outcome: .screenRecordingDenied))
        try withDashboardUpdates(denied, key: key) {
            let feedback = app.staticTexts["actionFeedback"]
            reveal(feedback, in: app)
            XCTAssertTrue(feedback.isHittable)
            XCTAssertEqual(feedback.label, "Allow screen recording on your Mac to take a screenshot.")
            reveal(run, in: app)
            XCTAssertTrue(run.isHittable)
        }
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
            app.buttons["Registration Settings"].tap()
            app.buttons["Remove Registered Mac"].tap()
            app.buttons["Remove Mac"].tap()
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

    private func withDashboardUpdates(_ update: MacPoll, key: Data, expecting expectedAction: MacAction? = nil,
                                      during gesture: () -> Void) throws {
        XCTAssertNil(try poll(update, key: key).action)
        let queue = DispatchQueue(label: "org.maclounge.uitest.dashboard-updates")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let stopped = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock<Result<MacAction?, Error>>(initialState: .success(nil))
        let pollUpdate = { [self] in
            guard case .success(nil) = result.withLock({ $0 }) else { return }
            do {
                if let request = try poll(update, key: key).action {
                    guard expectedAction != nil else { throw TransportError.unexpectedAction }
                    result.withLock { $0 = .success(request.action) }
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
        }
        let receivedAction = try result.withLock { try $0.get() }
        XCTAssertEqual(receivedAction, expectedAction)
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
