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
