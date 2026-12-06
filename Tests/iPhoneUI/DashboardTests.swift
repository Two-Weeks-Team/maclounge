import Foundation
import MacLoungeKit
import Network
import os
import XCTest

final class DashboardTests: XCTestCase {
    func testMetricCardsSwitchTogetherAndKeepTheDashboardStable() throws {
        let app = XCUIApplication()
        app.launch()
        let key = try registerTestMac(in: app)
        let metrics = Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000, memoryTotal: 20_000_000_000,
                              diskFree: 30_000_000_000, memoryPressure: .warning, diskTotal: 100_000_000_000)
        let update = MacPoll(metrics: metrics, receipt: nil)
        let elements = app.descendants(matching: .any)
        let cpuHistory = elements.matching(NSPredicate(format: "label == %@", "CPU Usage History")).firstMatch
        let memoryHistory = elements.matching(NSPredicate(format: "label == %@", "Memory Usage History")).firstMatch
        let cpuValue = elements["metric-CPU"]
        let memoryValue = elements["metric-Memory Used / Total"]
        let pressure = elements["pressureStatus"]
        let fixedControls = [
            elements["linkStatus"],
            elements["metric-Disk Free"],
            elements["metric-Disk Total"],
            app.buttons[MacAction.openFolder.rawValue],
            app.buttons["runAction"],
        ]

        try withDashboardUpdates(update, key: key) {
            guard cpuHistory.waitForExistence(timeout: 12) else {
                return XCTFail("CPU usage did not appear.")
            }
            XCTAssertEqual(cpuValue.value as? String, "37%")
            XCTAssertFalse(memoryValue.exists, "Only the active metric card should be exposed to accessibility.")
            XCTAssertFalse(pressure.exists, "Memory pressure belongs to the memory card.")
            XCTAssertEqual(elements.matching(identifier: "metricsHistory").count, 1)
            let fixedFrames = fixedControls.map { $0.frame }
            XCTAssertTrue(fixedFrames.allSatisfy { !$0.isEmpty })

            app.buttons["30 min"].tap()
            guard memoryHistory.waitForExistence(timeout: 12) else {
                return XCTFail("The CPU card never switched to memory usage.")
            }
            XCTAssertEqual(elements.matching(identifier: "metricsHistory").count, 1)
            XCTAssertFalse(cpuValue.exists)
            XCTAssertTrue((memoryValue.value as? String)?.contains("/") == true)
            XCTAssertEqual(pressure.value as? String, "Warning")
            XCTAssertTrue((memoryHistory.value as? String)?.contains("30 min") == true)
            XCTAssertTrue((memoryHistory.value as? String)?.contains("0 to 100 percent") == true)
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
        for metric in ["Disk Free", "Disk Total"] {
            let value = app.descendants(matching: .any)["metric-\(metric)"].value as? String
            XCTAssertNotNil(value)
            XCTAssertNotEqual(value, "—")
        }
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
        XCTAssertFalse(app.buttons["runAction"].isEnabled)

        XCUIDevice.shared.press(.home)
        app.activate()
        let hiddenStorage = MacPoll(metrics: metrics.withoutDiskSpace(), receipt: nil)
        XCTAssertNil(try pollAfterActivation(hiddenStorage, key: key).action)
        XCTAssertTrue(link.label.contains("Connected via USB"))
        XCTAssertFalse(app.descendants(matching: .any)["metric-Disk Free"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["metric-Disk Total"].exists)

        let oldMetrics = Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000,
                                 memoryTotal: 20_000_000_000, diskFree: 30_000_000_000)
        XCTAssertNil(try poll(MacPoll(metrics: oldMetrics, receipt: nil), key: key).action)
        XCTAssertTrue(app.descendants(matching: .any)["metric-Disk Free"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["metric-Disk Total"].exists)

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
        XCTAssertEqual(try poll(sample, key: key).action?.action, .captureScreen)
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
            } catch NWError.posix(.ECONNREFUSED) where Date.now < deadline {
                Thread.sleep(forTimeInterval: 0.2)
            }
        } while Date.now < deadline
        throw TransportError.activationTimedOut
    }

    private func withDashboardUpdates(_ update: MacPoll, key: Data, during gesture: () -> Void) throws {
        XCTAssertNil(try poll(update, key: key).action)
        let queue = DispatchQueue(label: "org.maclounge.uitest.dashboard-updates")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let stopped = DispatchSemaphore(value: 0)
        let failure = OSAllocatedUnfairLock<Error?>(initialState: nil)
        timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        timer.setEventHandler {
            guard failure.withLock({ $0 == nil }) else { return }
            do {
                if try self.poll(update, key: key).action != nil {
                    throw TransportError.unexpectedAction
                }
            } catch {
                failure.withLock { $0 = error }
            }
        }
        timer.setCancelHandler { stopped.signal() }
        timer.resume()
        gesture()
        // Keep the later action receipt and stale checks free of in-flight updates.
        timer.cancel()
        stopped.wait()
        if let error = failure.withLock({ $0 }) { throw error }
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
