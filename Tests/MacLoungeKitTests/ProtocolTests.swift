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

    func testWiFiTrafficAuthenticatesBothChallenges() throws {
        let key = SessionCipher.makeKey()
        let firstMac = SessionCipher.makeChallenge()
        let secondMac = SessionCipher.makeChallenge()
        let firstPhone = SessionCipher.makeChallenge()
        let secondPhone = SessionCipher.makeChallenge()
        let context = SessionCipher.Context.wifi(mac: firstMac, phone: firstPhone)

        for direction in [SessionCipher.Direction.toMac, .toPhone] {
            let sealed = try SessionCipher.seal("authenticated payload", key: key, context: context, direction: direction)
            XCTAssertEqual(try SessionCipher.open(String.self, sealed: sealed, key: key,
                                                  context: context, direction: direction), "authenticated payload")
            XCTAssertThrowsError(try SessionCipher.open(String.self, sealed: sealed, key: key,
                                                        context: .wifi(mac: secondMac, phone: firstPhone), direction: direction))
            XCTAssertThrowsError(try SessionCipher.open(String.self, sealed: sealed, key: key,
                                                        context: .wifi(mac: firstMac, phone: secondPhone), direction: direction))
        }
    }

    func testSessionTrafficAuthenticatesOnlyOnItsOwnRoute() throws {
        let key = SessionCipher.makeKey()
        let challenge = SessionCipher.makeChallenge()
        let poll = MacPoll(metrics: Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil), receipt: nil)
        let wifiContext = SessionCipher.Context.wifi(mac: SessionCipher.makeChallenge(), phone: challenge)
        let usb = try SessionCipher.seal(poll, key: key, challenge: challenge, direction: .toPhone)
        let wifi = try SessionCipher.seal(poll, key: key, context: wifiContext, direction: .toPhone)

        XCTAssertEqual(try SessionCipher.open(MacPoll.self, sealed: usb, key: key,
                                              context: .usb(challenge), direction: .toPhone), poll)
        XCTAssertEqual(try SessionCipher.open(MacPoll.self, sealed: wifi, key: key,
                                              context: wifiContext, direction: .toPhone), poll)
        XCTAssertThrowsError(try SessionCipher.open(MacPoll.self, sealed: usb, key: key,
                                                    context: wifiContext, direction: .toPhone))
        XCTAssertThrowsError(try SessionCipher.open(MacPoll.self, sealed: wifi, key: key,
                                                    context: .usb(challenge), direction: .toPhone))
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
        XCTAssertEqual(selected?.context, .usb(challenge))
    }

    func testWiFiIsTriedOnlyWhenTheUSBExchangeIsUnavailable() async {
        let mac = SessionCipher.makeChallenge()
        let phone = SessionCipher.makeChallenge()
        let reply = PhoneReply.status(Data([7]))
        let fallback = await PollResponse.preferred(usb: nil) { (reply, mac, phone) }
        let unavailable = await PollResponse.preferred(usb: nil) { nil }

        XCTAssertEqual(fallback?.route, .wifi)
        XCTAssertEqual(fallback?.reply, reply)
        XCTAssertEqual(fallback?.context, .wifi(mac: mac, phone: phone))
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

    func testFeedbackNamesOnlyTheAcceptedAction() throws {
        var queue = ActionQueue()
        XCTAssertNil(queue.lastAction)
        for action in MacAction.allCases {
            let request = try XCTUnwrap(queue.submit(action, now: 10))
            XCTAssertEqual(queue.takeForDelivery(), request)
            XCTAssertNil(queue.submit(action == .openFolder ? .captureScreen : .openFolder, now: 11))
            XCTAssertEqual(queue.lastAction, action)
            queue.receive(ActionReceipt(id: UUID(), outcome: .completed))
            XCTAssertEqual(queue.feedback, .sending)
            queue.receive(ActionReceipt(id: request.id, outcome: .completed))
            queue.disconnected()
            XCTAssertEqual(queue.feedback, .result(.completed))
            XCTAssertEqual(queue.lastAction, action)
        }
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

    func testLoungeFieldsAreOptionalBothWays() throws {
        let metrics = Metrics(cpuPercent: 12, memoryUsed: 1, memoryTotal: 2, diskFree: 3)
        let room = LoungeRoom(revision: 4, layout: LoungeLayout(theme: .sage, items: [.toy, .box, .cushion])!)
        // A new Mac's poll read by a new phone keeps the room.
        let poll = MacPoll(metrics: metrics, receipt: nil, lounge: room)
        XCTAssertEqual(try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(poll)).lounge, room)
        // A poll from an earlier Mac has no room, and the rest still arrives.
        let earlier = #"{"metrics":{"memoryTotal":2,"cpuPercent":12}}"#
        let decoded = try JSONDecoder().decode(MacPoll.self, from: Data(earlier.utf8))
        XCTAssertNil(decoded.lounge)
        XCTAssertEqual(decoded.metrics.cpuPercent, 12)
        // A room from a newer Mac with a theme this app does not know is ignored, not the whole poll.
        let newer = #"{"metrics":{"memoryTotal":2},"lounge":{"revision":9,"layout":{"theme":"velvet","items":["toy","box","cushion"]}}}"#
        let fromNewer = try JSONDecoder().decode(MacPoll.self, from: Data(newer.utf8))
        XCTAssertNil(fromNewer.lounge)
        XCTAssertEqual(fromNewer.metrics.memoryTotal, 2)

        let status = PhoneStatus(action: nil, loungeAcknowledgement: LoungeAcknowledgement(applied: 4))
        XCTAssertEqual(try JSONDecoder().decode(PhoneStatus.self, from: JSONEncoder().encode(status)), status)
        let earlierPhone = try JSONDecoder().decode(PhoneStatus.self, from: Data("{}".utf8))
        XCTAssertNil(earlierPhone.loungeAcknowledgement)
    }

    func testTheSameRoomArrivesOverUSBAndWiFi() throws {
        let key = SessionCipher.makeKey()
        let room = LoungeRoom(revision: 2, layout: LoungeLayout(theme: .terracotta, items: [.box, .cushion, .toy])!)
        let poll = MacPoll(metrics: Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                           receipt: nil, lounge: room)
        let usb = SessionCipher.Context.usb(SessionCipher.makeChallenge())
        let wifi = SessionCipher.Context.wifi(mac: SessionCipher.makeChallenge(), phone: SessionCipher.makeChallenge())
        for context in [usb, wifi] {
            let sealed = try SessionCipher.seal(poll, key: key, context: context, direction: .toPhone)
            let frame = try Wire.encode(MacRequest.poll(sealed))
            XCTAssertLessThan(frame.count, Wire.maximumBodyLength)
            XCTAssertEqual(try SessionCipher.open(MacPoll.self, sealed: sealed, key: key, context: context,
                                                  direction: .toPhone).lounge, room)
        }
    }
}
