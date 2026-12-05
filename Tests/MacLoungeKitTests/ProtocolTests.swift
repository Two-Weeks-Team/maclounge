import Foundation
import XCTest
@testable import MacLoungeKit

final class ProtocolTests: XCTestCase {
    func testPollRoundTripPreservesMetricsAndActionReceipt() throws {
        let key = SessionCipher.makeKey()
        let challenge = SessionCipher.makeChallenge()
        let poll = MacPoll(
            metrics: Metrics(cpuPercent: 37, memoryUsed: 10_000, memoryTotal: 20_000, diskFree: 30_000),
            receipt: ActionReceipt(id: UUID(), outcome: .screenRecordingDenied)
        )
        let request = MacRequest.poll(try SessionCipher.seal(poll, key: key, challenge: challenge, direction: .toPhone))
        let frame = try Wire.encode(request)
        XCTAssertEqual(try Wire.bodyLength(frame.prefix(Wire.headerLength)), frame.count - Wire.headerLength)
        XCTAssertEqual(try Wire.decode(MacRequest.self, body: frame.dropFirst(Wire.headerLength)), request)
        guard case let .poll(sealed) = request else { return XCTFail("Expected a poll") }
        XCTAssertEqual(try SessionCipher.open(MacPoll.self, sealed: sealed, key: key,
                                              challenge: challenge, direction: .toPhone), poll)
    }

    func testPollCannotBeReplayedOnAnotherConnectionOrAsAReply() throws {
        let key = SessionCipher.makeKey()
        let challenge = SessionCipher.makeChallenge()
        let poll = MacPoll(metrics: Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil), receipt: nil)
        let sealed = try SessionCipher.seal(poll, key: key, challenge: challenge, direction: .toPhone)
        XCTAssertThrowsError(try SessionCipher.open(MacPoll.self, sealed: sealed, key: key,
                                                    challenge: SessionCipher.makeChallenge(), direction: .toPhone))
        XCTAssertThrowsError(try SessionCipher.open(MacPoll.self, sealed: sealed, key: key,
                                                    challenge: challenge, direction: .toMac))
        XCTAssertThrowsError(try SessionCipher.open(MacPoll.self, sealed: sealed, key: SessionCipher.makeKey(),
                                                    challenge: challenge, direction: .toPhone))
    }

    func testSessionTrafficAuthenticatesOnlyOnItsOwnRoute() throws {
        let key = SessionCipher.makeKey()
        let challenge = SessionCipher.makeChallenge()
        let poll = MacPoll(metrics: Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil), receipt: nil)
        let usb = try SessionCipher.seal(poll, key: key, challenge: challenge, direction: .toPhone)
        let wifi = try SessionCipher.seal(poll, key: key, challenge: challenge, direction: .toPhone, route: .wifi)

        XCTAssertEqual(try SessionCipher.open(MacPoll.self, sealed: usb, key: key,
                                              challenge: challenge, direction: .toPhone, route: .usb), poll)
        XCTAssertEqual(try SessionCipher.open(MacPoll.self, sealed: wifi, key: key,
                                              challenge: challenge, direction: .toPhone, route: .wifi), poll)
        XCTAssertThrowsError(try SessionCipher.open(MacPoll.self, sealed: usb, key: key,
                                                    challenge: challenge, direction: .toPhone, route: .wifi))
        XCTAssertThrowsError(try SessionCipher.open(MacPoll.self, sealed: wifi, key: key,
                                                    challenge: challenge, direction: .toPhone, route: .usb))
    }

    func testWiFiDiscoveryNameIsDerivedFromTheRegistrationKey() throws {
        let firstKey = Data(repeating: 0x41, count: 32)
        let secondKey = Data(repeating: 0x42, count: 32)

        XCTAssertEqual(try SessionCipher.wifiServiceName(key: firstKey), "46c3a90f08fe75921177ab1eef2e928b")
        XCTAssertNotEqual(try SessionCipher.wifiServiceName(key: firstKey),
                          try SessionCipher.wifiServiceName(key: secondKey))
        XCTAssertThrowsError(try SessionCipher.wifiServiceName(key: Data()))
    }

    func testUSBResponseNeverStartsACompetingWiFiExchange() async {
        let challenge = SessionCipher.makeChallenge()
        let selected = await PollResponse.preferred(usb: (.rejected, challenge)) {
            XCTFail("Wi-Fi must not replace a USB response")
            return nil
        }

        XCTAssertEqual(selected?.route, .usb)
        XCTAssertEqual(selected?.reply, .rejected)
        XCTAssertEqual(selected?.challenge, challenge)
    }

    func testWiFiIsTriedOnlyWhenTheUSBExchangeIsUnavailable() async {
        let challenge = SessionCipher.makeChallenge()
        let reply = PhoneReply.status(Data([7]))
        let fallback = await PollResponse.preferred(usb: nil) { (reply, challenge) }
        let unavailable = await PollResponse.preferred(usb: nil) { nil }

        XCTAssertEqual(fallback?.route, .wifi)
        XCTAssertEqual(fallback?.reply, reply)
        XCTAssertEqual(fallback?.challenge, challenge)
        XCTAssertNil(unavailable)
    }

    func testFrameSizeIsBoundedBeforeReadingBody() {
        XCTAssertThrowsError(try Wire.bodyLength(Data([0, 0, 0, 0])))
        XCTAssertThrowsError(try Wire.bodyLength(Data([0xff, 0xff, 0xff, 0xff])))
        XCTAssertThrowsError(try Wire.bodyLength(Data([0, 1])))
    }

    func testUnsupportedProtocolVersionIsRejected() {
        let body = Data(#"{"version":99,"message":{"rejected":{}}}"#.utf8)
        XCTAssertThrowsError(try Wire.decode(PhoneReply.self, body: body))
    }

    func testActionIsDeliveredOnceEvenIfReceiptIsLost() {
        var action = ActionQueue()
        let request = action.submit(.openFolder, now: 10)
        XCTAssertNotNil(request)
        XCTAssertEqual(action.takeForDelivery(), request)
        XCTAssertNil(action.takeForDelivery())
        XCTAssertNil(action.submit(.captureScreen, now: 11))
        action.expire(now: 20)
        XCTAssertEqual(action.feedback, .unconfirmed)
        XCTAssertNil(action.takeForDelivery())
    }

    func testOnlyMatchingActionReceiptClearsPending() {
        var queue = ActionQueue()
        let request = queue.submit(.captureScreen, now: 10)!
        _ = queue.takeForDelivery()
        queue.receive(ActionReceipt(id: UUID(), outcome: .completed))
        XCTAssertTrue(queue.isPending)
        queue.receive(ActionReceipt(id: request.id, outcome: .screenRecordingDenied))
        XCTAssertFalse(queue.isPending)
        XCTAssertEqual(queue.feedback, .result(.screenRecordingDenied))
    }

    func testStaleStatusUsesTimeSinceLastLocalReceipt() {
        XCTAssertEqual(ConnectionStatus.resolve(lastReceivedAt: nil, now: 20), .waiting)
        XCTAssertEqual(ConnectionStatus.resolve(lastReceivedAt: 15, now: 19.99), .live)
        XCTAssertEqual(ConnectionStatus.resolve(lastReceivedAt: 15, now: 20), .stale)
    }

    func testPairingAttemptLimitAndExpiry() {
        var challenge = PairingChallenge(code: "123456", now: 10)
        for _ in 0..<5 {
            XCTAssertFalse(challenge.accept("000000", now: 11))
        }
        XCTAssertFalse(challenge.accept("123456", now: 11))
        challenge = PairingChallenge(code: "123456", now: 10)
        XCTAssertFalse(challenge.accept("123456", now: 130))
        challenge = PairingChallenge(code: "123456", now: 10)
        XCTAssertTrue(challenge.accept("123456", now: 11))
        XCTAssertFalse(challenge.accept("123456", now: 11))
    }
}
