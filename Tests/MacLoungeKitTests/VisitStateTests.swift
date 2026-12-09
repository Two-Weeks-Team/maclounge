import Foundation
import XCTest
@testable import MacLoungeKit

final class VisitStateTests: XCTestCase {
    private let metrics = Metrics(cpuPercent: 12, memoryUsed: 1, memoryTotal: 2, diskFree: 3)

    // MARK: Compatibility with apps that predate visits

    private struct EarlierMacPoll: Codable, Equatable {
        let metrics: Metrics
        let receipt: ActionReceipt?
    }

    private struct EarlierPhoneStatus: Codable, Equatable {
        let action: ActionRequest?
    }

    func testEarlierAppsAndVisitAppsExchangeReadingsActionsAndReceipts() throws {
        let receipt = ActionReceipt(id: UUID(), outcome: .completed)
        let action = ActionRequest(action: .showWindows)
        let visit = VisitSignal(id: UUID(), phase: .arrived)

        let fromEarlierMac = try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(EarlierMacPoll(metrics: metrics, receipt: receipt)))
        XCTAssertEqual(fromEarlierMac, MacPoll(metrics: metrics, receipt: receipt))
        XCTAssertNil(fromEarlierMac.visit)
        let toEarlierPhone = try JSONDecoder().decode(EarlierMacPoll.self, from: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: receipt, visit: visit)))
        XCTAssertEqual(toEarlierPhone, EarlierMacPoll(metrics: metrics, receipt: receipt))

        let fromEarlierPhone = try JSONDecoder().decode(PhoneStatus.self, from: JSONEncoder().encode(EarlierPhoneStatus(action: action)))
        XCTAssertEqual(fromEarlierPhone, PhoneStatus(action: action))
        let toEarlierMac = try JSONDecoder().decode(EarlierPhoneStatus.self, from: JSONEncoder().encode(PhoneStatus(action: action, visit: VisitSignal(id: visit.id, phase: .arrive))))
        XCTAssertEqual(toEarlierMac, EarlierPhoneStatus(action: action))

        let withoutVisit = try JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil))
        XCTAssertFalse(String(decoding: withoutVisit, as: UTF8.self).contains("visit"))
    }

    func testUnknownVisitPhaseKeepsReadingsAndAction() throws {
        let action = ActionRequest(action: .openFolder)
        let status = try JSONEncoder().encode(PhoneStatus(action: action, visit: VisitSignal(id: UUID(), phase: .arrive)))
        let future = String(decoding: status, as: UTF8.self).replacingOccurrences(of: "\"arrive\"", with: "\"dance\"")
        let decoded = try JSONDecoder().decode(PhoneStatus.self, from: Data(future.utf8))
        XCTAssertEqual(decoded.action, action)
        XCTAssertNil(decoded.visit)
    }

    func testVisitTravelsInsideTheSealedPollAndReply() throws {
        let key = SessionCipher.makeKey()
        let challenge = SessionCipher.makeChallenge()
        let signal = VisitSignal(id: UUID(), phase: .arrive)
        let sealed = try SessionCipher.seal(PhoneStatus(action: nil, visit: signal), key: key, challenge: challenge, direction: .toMac)
        XCTAssertEqual(try SessionCipher.open(PhoneStatus.self, sealed: sealed, key: key, challenge: challenge, direction: .toMac).visit, signal)
        XCTAssertThrowsError(try SessionCipher.open(PhoneStatus.self, sealed: sealed, key: key,
                                                    challenge: SessionCipher.makeChallenge(), direction: .toMac))
    }

    // MARK: A visit across the link

    /// One Mac poll and its reply. The Mac builds the poll from its state, the phone handles it and replies,
    /// and the Mac handles the reply unless it is lost.
    private struct Link {
        var phone = PhoneVisit()
        var mac = MacVisit()
        var now: TimeInterval = 100
        var canShow = true
        var commands: [MacVisit.Command] = []
        var lastReply: TimeInterval?

        var catsDrawn: Int {
            let phoneDraws = [.home, .leaving, .coming].contains(phone.stage) ? 1 : 0
            return phoneDraws + (mac.showing == nil ? 0 : 1)
        }

        mutating func exchange(pollLost: Bool = false, replyLost: Bool = false, openedAt: TimeInterval? = nil) {
            let poll = mac.outbound
            if pollLost { return }
            phone.receive(poll, exchangeOpenedAt: openedAt ?? now, now: now)
            let reply = phone.outbound(now: now)
            if replyLost { return }
            lastReply = now
            commands += mac.receive(reply, now: now, canShow: canShow)
        }

        mutating func advance(_ seconds: TimeInterval) {
            now += seconds
            phone.tick(now: now)
            if let command = mac.tick(now: now, lastReply: lastReply) { commands.append(command) }
        }
    }

    private func invite(_ link: inout Link) -> UUID {
        let id = link.phone.invite(now: link.now, departure: 3, homecoming: 2.6)!
        XCTAssertNil(link.phone.outbound(now: link.now), "Nothing is offered while the cat is still on screen.")
        link.advance(3)
        XCTAssertEqual(link.phone.stage, .away)
        return id
    }

    func testOneVisitLeavesArrivesReturnsAndNeverDrawsTwoCats() {
        var link = Link()
        let id = invite(&link)
        XCTAssertEqual(link.catsDrawn, 0)
        link.exchange()
        XCTAssertEqual(link.commands, [.show(id)])
        XCTAssertEqual(link.catsDrawn, 1)
        link.advance(1)
        link.exchange()
        XCTAssertTrue(link.phone.acknowledged)
        for _ in 0..<4 {
            link.advance(1)
            link.exchange()
            XCTAssertEqual(link.catsDrawn, 1)
        }
        link.mac.overlayEnded(id)
        XCTAssertEqual(link.catsDrawn, 0)
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .visited)
        XCTAssertEqual(link.catsDrawn, 1)
        link.advance(1)
        link.exchange()
        XCTAssertNil(link.mac.outbound, "The Mac stops answering once the phone no longer names the visit.")
        link.advance(2)
        XCTAssertEqual(link.phone.stage, .home)
        XCTAssertNil(link.phone.id)
        XCTAssertEqual(link.commands, [.show(id)])
    }

    func testDuplicateAndReplayedOffersShowTheVisitOnce() {
        var link = Link()
        let id = invite(&link)
        let offer = VisitSignal(id: id, phase: .arrive)
        XCTAssertEqual(link.mac.receive(offer, now: link.now, canShow: true), [.show(id)])
        XCTAssertEqual(link.mac.receive(offer, now: link.now, canShow: true), [], "Same offer over USB and Wi-Fi")
        link.mac.overlayEnded(id)
        XCTAssertEqual(link.mac.receive(offer, now: link.now + 1, canShow: true), [], "A late offer after the visit ended")
        XCTAssertEqual(link.mac.outbound, VisitSignal(id: id, phase: .returned))
    }

    func testLateMacAnswersAfterTheCatIsHomeAreIgnored() {
        var link = Link()
        let id = invite(&link)
        link.exchange()
        link.advance(1)
        link.exchange()
        link.mac.overlayEnded(id)
        link.advance(1)
        link.exchange()
        link.advance(3)
        XCTAssertEqual(link.phone.stage, .home)
        link.phone.receive(VisitSignal(id: id, phase: .arrived), exchangeOpenedAt: link.now, now: link.now)
        XCTAssertEqual(link.phone.stage, .home)
        XCTAssertNil(link.phone.outbound(now: link.now))
    }

    func testLostDepartureRecallsWithoutEverDrawingOnTheMac() {
        var link = Link()
        _ = invite(&link)
        for _ in 0..<8 {
            link.exchange(replyLost: true)
            link.advance(1)
        }
        XCTAssertEqual(link.phone.stage, .recalling)
        link.exchange()
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .unanswered)
        XCTAssertEqual(link.commands, [])
    }

    func testLostArrivalAcknowledgementDismissesTheMacBeforeTheCatReturns() {
        var link = Link()
        let id = invite(&link)
        link.exchange()
        XCTAssertEqual(link.commands, [.show(id)])
        // Polls carrying the acknowledgement are lost, so the Mac also hears nothing back.
        for _ in 0..<8 {
            link.advance(1)
            link.exchange(pollLost: true)
            XCTAssertLessThanOrEqual(link.catsDrawn, 1)
        }
        XCTAssertEqual(link.phone.stage, .recalling)
        XCTAssertEqual(link.commands, [.show(id), .dismiss(id)])
        XCTAssertEqual(link.catsDrawn, 0)
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .unanswered)
    }

    func testLostReturnUsesTheMacLimitsAsTheBoundary() {
        var link = Link()
        let id = invite(&link)
        link.exchange()
        link.advance(1)
        link.exchange()
        XCTAssertTrue(link.phone.acknowledged)
        let lastOffer = link.now - 1
        // The link fails. The Mac ends the visit after five silent seconds.
        var dismissedAt: TimeInterval?
        while link.phone.stage == .away {
            link.advance(0.5)
            if dismissedAt == nil, link.commands.last == .dismiss(id) { dismissedAt = link.now }
            XCTAssertLessThanOrEqual(link.catsDrawn, 1)
        }
        XCTAssertNotNil(dismissedAt)
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .unconfirmed)
        XCTAssertGreaterThanOrEqual(link.now, lastOffer + VisitTiming.longestShow + VisitTiming.transit)
    }

    func testMacEndsAVisitAtItsLongestShowEvenWhileThePhoneKeepsAnswering() {
        var link = Link()
        let id = invite(&link)
        link.exchange()
        for _ in 0..<12 {
            link.advance(1)
            link.exchange()
        }
        XCTAssertEqual(link.commands, [.show(id), .dismiss(id)])
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
    }

    func testCallingHomeDismissesTheMacFirst() {
        var link = Link()
        let id = invite(&link)
        link.exchange()
        link.advance(1)
        link.exchange()
        link.phone.recall(now: link.now)
        XCTAssertEqual(link.catsDrawn, 1, "The cushion stays empty until the Mac confirms.")
        link.advance(0.5)
        link.exchange()
        XCTAssertEqual(link.commands, [.show(id), .dismiss(id)])
        link.advance(0.5)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .cancelled)
    }

    func testCallingHomeWhileLeavingNeverOffersTheVisit() {
        var phone = PhoneVisit()
        phone.invite(now: 0, departure: 3, homecoming: 2.6)
        phone.recall(now: 1)
        XCTAssertEqual(phone.stage, .coming)
        XCTAssertNil(phone.outbound(now: 1))
        phone.tick(now: 4)
        XCTAssertEqual(phone.stage, .home)
    }

    func testRestartedMacNeverRedrawsAnAcknowledgedVisit() {
        var link = Link()
        let id = invite(&link)
        link.exchange()
        link.advance(1)
        link.exchange()
        link.mac = MacVisit()
        link.advance(1)
        link.exchange()
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.commands, [.show(id)])
    }

    func testRestartedPhoneRecallsTheVisitBeforeDrawingTheCat() {
        var link = Link()
        let id = invite(&link)
        link.exchange()
        link.phone = PhoneVisit(restoring: id, now: link.now + 1, homecoming: 2.6)
        XCTAssertEqual(link.phone.stage, .recalling)
        XCTAssertEqual(link.catsDrawn, 1)
        link.advance(2)
        link.exchange()
        XCTAssertEqual(link.commands, [.show(id), .dismiss(id)])
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
    }

    func testEarlierMacThatIgnoresOffersReturnsTheCatAfterTheOfferWindow() {
        var phone = PhoneVisit()
        phone.invite(now: 0, departure: 3, homecoming: 2.6)
        phone.tick(now: 3)
        for second in 3..<11 {
            XCTAssertEqual(phone.outbound(now: TimeInterval(second))?.phase, .arrive)
            phone.receive(nil, exchangeOpenedAt: TimeInterval(second) + 0.5, now: TimeInterval(second) + 1)
        }
        phone.tick(now: 11)
        XCTAssertEqual(phone.stage, .recalling)
        phone.receive(nil, exchangeOpenedAt: 10, now: 11.5)
        XCTAssertEqual(phone.stage, .recalling, "This connection opened before the last offer was sent.")
        phone.receive(nil, exchangeOpenedAt: 11.2, now: 12)
        XCTAssertEqual(phone.stage, .coming)
        XCTAssertEqual(phone.outcome, .unanswered)
    }

    func testBusyMacDeclinesAndShowsNothing() {
        var link = Link()
        link.canShow = false
        _ = invite(&link)
        link.exchange()
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.commands, [])
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .declined)
    }

    func testBackgroundingSettlesWithOneOwner() {
        var phone = PhoneVisit()
        phone.invite(now: 0, departure: 3, homecoming: 2.6)
        phone.interrupted(now: 1)
        XCTAssertEqual(phone.stage, .home, "Nothing was offered while leaving.")

        var link = Link()
        let id = invite(&link)
        link.exchange()
        link.phone.interrupted(now: link.now)
        XCTAssertEqual(link.phone.stage, .recalling)
        link.advance(VisitTiming.silence)
        XCTAssertEqual(link.commands, [.show(id), .dismiss(id)], "No replies while the phone is in the background.")
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
    }

    func testMacDropsAVisitThePhoneNoLongerNames() {
        var mac = MacVisit()
        let first = UUID()
        let second = UUID()
        XCTAssertEqual(mac.receive(VisitSignal(id: first, phase: .arrive), now: 0, canShow: true), [.show(first)])
        XCTAssertEqual(mac.receive(VisitSignal(id: second, phase: .arrive), now: 1, canShow: true), [.dismiss(first), .show(second)])
        XCTAssertEqual(mac.receive(nil, now: 2, canShow: true), [.dismiss(second)])
        XCTAssertNil(mac.outbound)
        XCTAssertEqual(mac.reset(), nil)
    }
}
