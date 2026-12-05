import Foundation
import MacLoungeKit
import Network
import XCTest

final class DashboardTests: XCTestCase {
    func testPairRefreshActionReceiptStaleAndForegroundRecovery() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(ko)", "-AppleLocale", "ko_KR"]
        app.launch()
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

        let metrics = Metrics(cpuPercent: 37, memoryUsed: 10_000_000_000,
                              memoryTotal: 20_000_000_000, diskFree: 30_000_000_000, memoryPressure: .warning)
        let update = MacPoll(metrics: metrics, receipt: nil)
        XCTAssertNil(try poll(update, key: key).action)
        let link = app.descendants(matching: .any)["linkStatus"]
        XCTAssertTrue(link.label.contains("Connected via USB"))
        XCTAssertTrue(app.descendants(matching: .any)["pressureStatus"].label.contains("Warning"))
        let history = app.descendants(matching: .any)["memoryHistory"]
        XCTAssertTrue((history.value as? String)?.contains("10 min") == true)
        app.buttons["30 min"].tap()
        XCTAssertTrue((history.value as? String)?.contains("30 min") == true)
        app.buttons["1 hr"].tap()
        XCTAssertTrue((history.value as? String)?.contains("1 hr") == true)
        app.buttons["10 min"].tap()
        for metric in ["CPU", "Memory Used / Total", "Disk Free"] {
            let value = app.descendants(matching: .any)["metric-\(metric)"].value as? String
            XCTAssertNotNil(value)
            XCTAssertNotEqual(value, "—")
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "USB dashboard (simulator fixture)"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.buttons[MacAction.captureScreen.rawValue].tap()
        XCTAssertNil(try poll(update, key: key).action)
        app.buttons["runAction"].tap()
        let action = try XCTUnwrap(poll(update, key: key).action)
        XCTAssertEqual(action.action, .captureScreen)
        let denied = MacPoll(metrics: metrics, receipt: ActionReceipt(id: action.id, outcome: .screenRecordingDenied))
        XCTAssertNil(try poll(denied, key: key).action)
        XCTAssertTrue(app.staticTexts["actionFeedback"].label.contains("Allow screen recording"))

        let staleNotice = app.staticTexts["Showing the last received readings."]
        XCTAssertTrue(staleNotice.waitForExistence(timeout: 12),
                      "The dashboard should mark the last readings as stale after polling stops.")
        XCTAssertTrue(link.label.contains("Updates Paused"))
        XCTAssertFalse(app.buttons["runAction"].isEnabled)

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertNil(try pollAfterActivation(update, key: key).action)
        XCTAssertTrue(link.label.contains("Connected via USB"))

        app.buttons["Registration Settings"].tap()
        app.buttons["Remove Registered Mac"].tap()
        app.buttons["Remove Mac"].tap()
        XCTAssertTrue(pairingButton.waitForExistence(timeout: 5))
        pairingButton.tap()
        let replacementCode = app.staticTexts["pairingCode"].label.filter { $0.isASCII && $0.isNumber }
        XCTAssertEqual(try exchange { _ in .pair(code: replacementCode, key: SessionCipher.makeKey()) }.0, .paired)
        XCTAssertTrue((history.value as? String)?.contains("0 readings") == true)
        XCTAssertTrue(app.descendants(matching: .any)["pressureStatus"].label.contains("Unavailable"))
        XCTAssertEqual(try exchange { nonce in
            .poll(try SessionCipher.seal(update, key: key, challenge: nonce, direction: .toPhone))
        }.0, .rejected)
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
        throw TransportError.timedOut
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

        let nonce = try receive(SessionCipher.challengeLength, on: connection)
        let sent = expectation(description: "request sent")
        let frame = try Wire.encode(makeRequest(nonce))
        connection.send(content: frame, completion: .contentProcessed { error in
            XCTAssertNil(error)
            sent.fulfill()
        })
        wait(for: [sent], timeout: 3)

        let size = try Wire.bodyLength(receive(Wire.headerLength, on: connection))
        return (try Wire.decode(PhoneReply.self, body: receive(size, on: connection)), nonce)
    }

    private enum TransportError: Error { case invalidResponse, timedOut }

    private func receive(_ count: Int, on connection: NWConnection) throws -> Data {
        let ready = expectation(description: "read \(count) bytes")
        var output: Result<Data, Error> = .failure(TransportError.invalidResponse)
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
            if let error {
                output = .failure(error)
            } else if let data, data.count == count {
                output = .success(data)
            }
            ready.fulfill()
        }
        guard XCTWaiter.wait(for: [ready], timeout: 3) == .completed else {
            throw TransportError.timedOut
        }
        return try output.get()
    }
}
