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
        /// Whether the Mac's overlay manages to draw a visit it is asked to show.
        var overlayWorks = true
        /// Leaves a visit drawing: the overlay reports neither success nor failure until the test says so.
        var overlayDelayed = false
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
            let received = mac.receive(reply, now: now, canShow: canShow)
            commands += received
            for case let .show(id) in received where !overlayDelayed {
                if overlayWorks { mac.overlayShown(id) } else { mac.drawingFailed(id) }
            }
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

    func testChangingMotionWhileAwayNeverStartsAnAnimationThatWillBeCutShort() throws {
        for initiallyReduced in [true, false] {
            var link = Link()
            let walk = 3.233
            let duration = initiallyReduced ? 0.6 : walk
            let id = try XCTUnwrap(link.phone.invite(now: link.now, departure: 0.6, homecoming: duration))
            link.advance(0.6)
            link.exchange()
            link.advance(1)
            link.exchange()
            XCTAssertTrue(link.phone.acknowledged)
            link.phone.interrupted(now: link.now)
            XCTAssertEqual(link.phone.stage, .recalling)
            link.mac.overlayEnded(id)
            link.exchange()
            XCTAssertEqual(link.phone.stage, .coming)
            XCTAssertFalse(link.phone.canAnimateHomecoming(duration: walk, reduceMotion: true))
            XCTAssertEqual(link.phone.canAnimateHomecoming(duration: walk, reduceMotion: false), !initiallyReduced)
            link.advance(duration)
            XCTAssertEqual(link.phone.stage, .home)
        }
    }

    func testDuplicateAndReplayedOffersShowTheVisitOnce() {
        var link = Link()
        let id = invite(&link)
        let offer = VisitSignal(id: id, phase: .arrive)
        XCTAssertEqual(link.mac.receive(offer, now: link.now, canShow: true), [.show(id)])
        XCTAssertEqual(link.mac.receive(offer, now: link.now, canShow: true), [], "Same offer over USB and Wi-Fi")
        link.mac.overlayShown(id)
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

    func testMacThatShowedTheVisitReportsItEvenWhenTheFirstAcknowledgementIsLost() {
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
        XCTAssertEqual(link.mac.outbound, VisitSignal(id: id, phase: .returned))
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .visited, "The Mac did show the cat, so the phone must not say it never answered.")
    }

    func testCallingHomeBeforeTheMacEverShowedTheVisitIsAQuietCancel() {
        var link = Link()
        let id = invite(&link)
        // The first offers never reach the Mac.
        link.exchange(replyLost: true)
        link.advance(1)
        link.phone.recall(now: link.now)
        XCTAssertEqual(link.phone.stage, .recalling, "An offer may still be in flight, so the cushion stays empty.")
        link.advance(0.5)
        // The Mac's poll names nothing, which proves it never accepted an offer.
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .cancelled)
        XCTAssertEqual(link.commands, [])
        XCTAssertNil(link.mac.outbound)
        _ = id
    }

    func testMacThatNeverShowedTheVisitSaysSoInsteadOfReturned() {
        // A recall the Mac has no record of, for example after its saved history was lost.
        var mac = MacVisit()
        let id = UUID()
        XCTAssertEqual(mac.receive(VisitSignal(id: id, phase: .recall), now: 0, canShow: true), [])
        XCTAssertEqual(mac.outbound, VisitSignal(id: id, phase: .unseen))
        XCTAssertEqual(mac.receive(VisitSignal(id: id, phase: .arrive), now: 1, canShow: true), [],
                       "A visit answered as never shown is not drawn later.")
        var restored = PhoneVisit(restoring: id, now: 0, homecoming: 2.6)
        restored.receive(mac.outbound, exchangeOpenedAt: 1, now: 1)
        XCTAssertEqual(restored.outcome, .unanswered)

        var cancelled = PhoneVisit()
        let visit = cancelled.invite(now: 0, departure: 3, homecoming: 2.6)!
        cancelled.tick(now: 3)
        _ = cancelled.outbound(now: 3)
        cancelled.recall(now: 4)
        cancelled.receive(VisitSignal(id: visit, phase: .unseen), exchangeOpenedAt: 3.5, now: 5)
        XCTAssertEqual(cancelled.outcome, .cancelled)

        var shown = PhoneVisit()
        let other = shown.invite(now: 0, departure: 3, homecoming: 2.6)!
        shown.tick(now: 3)
        _ = shown.outbound(now: 3)
        shown.receive(VisitSignal(id: other, phase: .returned), exchangeOpenedAt: 3.5, now: 5)
        XCTAssertEqual(shown.outcome, .visited, "A returned answer means the Mac showed the cat.")

        var forgotten = PhoneVisit()
        let taken = forgotten.invite(now: 0, departure: 3, homecoming: 2.6)!
        forgotten.tick(now: 3)
        _ = forgotten.outbound(now: 3)
        forgotten.receive(VisitSignal(id: taken, phase: .arrived), exchangeOpenedAt: 3.5, now: 4)
        forgotten.receive(VisitSignal(id: taken, phase: .unseen), exchangeOpenedAt: 4.5, now: 5)
        XCTAssertEqual(forgotten.outcome, .unconfirmed, "The Mac took the visit but has no record that it appeared.")
    }

    // MARK: Only a visit that appeared counts as a visit

    func testOverlayThatCannotDrawReportsAFailureInsteadOfAVisit() {
        var link = Link()
        link.overlayWorks = false
        let id = invite(&link)
        link.exchange()
        XCTAssertEqual(link.commands, [.show(id)])
        XCTAssertNil(link.mac.showing)
        XCTAssertEqual(link.mac.history, [MacVisit.Record(id: id, state: .failed)])
        XCTAssertEqual(link.mac.outbound, VisitSignal(id: id, phase: .failed))
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .failed)
        XCTAssertEqual(link.mac.receive(VisitSignal(id: id, phase: .arrive), now: link.now, canShow: true), [],
                       "A visit that failed is not tried again.")
    }

    func testVisitRemovedBeforeItsOverlayAppearedIsNotAVisit() {
        var mac = MacVisit()
        let id = UUID()
        XCTAssertEqual(mac.receive(VisitSignal(id: id, phase: .arrive), now: 0, canShow: true), [.show(id)])
        XCTAssertEqual(mac.outbound, VisitSignal(id: id, phase: .drawing))
        XCTAssertEqual(mac.receive(VisitSignal(id: id, phase: .recall), now: 1, canShow: true), [.dismiss(id)])
        XCTAssertEqual(mac.outbound, VisitSignal(id: id, phase: .unseen))
        mac.overlayShown(id)
        XCTAssertEqual(mac.history, [MacVisit.Record(id: id, state: .unseen)], "A late report from a removed overlay changes nothing.")
    }

    func testMacSaysDrawingUntilItsOverlayAppearsAndOnlyThenArrived() {
        var link = Link()
        link.overlayDelayed = true
        let id = invite(&link)
        link.exchange()
        XCTAssertEqual(link.commands, [.show(id)])
        XCTAssertEqual(link.mac.outbound, VisitSignal(id: id, phase: .drawing))
        // Longer than the phone's offer window and shorter than the Mac's limit.
        for _ in 0..<10 {
            link.advance(1)
            link.exchange()
            XCTAssertEqual(link.phone.stage, .away, "The Mac owns the cat while it draws.")
            XCTAssertTrue(link.phone.accepted)
            XCTAssertFalse(link.phone.acknowledged, "Nothing has appeared, so the phone does not say the cat is visiting.")
            XCTAssertEqual(link.phone.outbound(now: link.now), VisitSignal(id: id, phase: .stay))
            XCTAssertLessThanOrEqual(link.catsDrawn, 1)
        }
        link.mac.overlayShown(id)
        XCTAssertEqual(link.mac.outbound, VisitSignal(id: id, phase: .arrived))
        link.advance(1)
        link.exchange()
        XCTAssertTrue(link.phone.acknowledged, "The cat is visiting only after the overlay is on screen.")
        link.mac.overlayEnded(id)
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.outcome, .visited)
        XCTAssertEqual(link.commands, [.show(id)])
    }

    func testCallingHomeBeforeTheOverlayAppearsDismissesItAndOnlyThePhoneDrawsTheCat() {
        var link = Link()
        link.overlayDelayed = true
        let id = invite(&link)
        link.exchange()
        link.advance(1)
        link.exchange()
        XCTAssertTrue(link.phone.accepted)
        link.phone.recall(now: link.now)
        XCTAssertEqual(link.phone.stage, .recalling)
        link.advance(1)
        // A poll that named nothing here would prove an empty Mac and bring the cat home while the Mac draws it.
        var misled = link.phone
        misled.receive(nil, exchangeOpenedAt: link.now, now: link.now)
        XCTAssertEqual(misled.stage, .coming, "This is why a drawing Mac must keep naming the visit.")
        link.exchange()
        XCTAssertEqual(link.commands, [.show(id), .dismiss(id)], "The recall removes the overlay before it appears.")
        XCTAssertEqual(link.phone.stage, .recalling, "The drawing visit is not proof that the Mac is empty.")
        XCTAssertEqual(link.catsDrawn, 0)
        link.mac.overlayShown(id)
        XCTAssertNil(link.mac.showing, "A late report from the removed overlay draws nothing.")
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .cancelled)
        XCTAssertEqual(link.catsDrawn, 1, "Only the phone draws the cat.")
        XCTAssertEqual(link.mac.history, [MacVisit.Record(id: id, state: .unseen)])
    }

    func testOverlayThatNeverAppearsIsRemovedAtTheMacLimitAndIsNotAVisit() {
        var link = Link()
        link.overlayDelayed = true
        let id = invite(&link)
        link.exchange()
        while link.mac.showing != nil {
            link.advance(1)
            link.exchange()
            XCTAssertFalse(link.phone.acknowledged)
            XCTAssertLessThanOrEqual(link.catsDrawn, 1)
        }
        XCTAssertEqual(link.commands, [.show(id), .dismiss(id)])
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .unconfirmed, "The Mac took the visit but never showed it.")
    }

    func testMacThatQuitWhileDrawingAnswersUnconfirmedAndNeverRedraws() throws {
        var link = Link()
        let id = invite(&link)
        // The record is saved as drawing, then the Mac quits before its overlay reports anything.
        XCTAssertEqual(link.mac.receive(VisitSignal(id: id, phase: .arrive), now: link.now, canShow: true), [.show(id)])
        let saved = try JSONDecoder().decode([MacVisit.Record].self, from: JSONEncoder().encode(link.mac.history))
        XCTAssertEqual(saved, [MacVisit.Record(id: id, state: .drawing)])
        link.mac = MacVisit(history: saved)
        XCTAssertEqual(link.mac.history, [MacVisit.Record(id: id, state: .interrupted)])
        link.lastReply = nil
        for _ in 0..<3 {
            link.advance(1)
            link.exchange()
            XCTAssertLessThanOrEqual(link.catsDrawn, 1)
        }
        XCTAssertEqual(link.commands, [], "The restarted Mac never draws the visit.")
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .unconfirmed)
    }

    func testRestartedMacWithSavedHistoryNeverRedrawsAVisitBeforeItsFirstAcknowledgement() throws {
        var link = Link()
        let id = invite(&link)
        link.exchange()
        XCTAssertEqual(link.commands, [.show(id)])
        // The Mac saves its history before it draws, then quits before any `arrived` reaches the phone.
        let saved = try JSONDecoder().decode([MacVisit.Record].self, from: JSONEncoder().encode(link.mac.history))
        XCTAssertEqual(saved, [MacVisit.Record(id: id, state: .shown)])
        var forgetful = MacVisit()
        XCTAssertEqual(forgetful.receive(VisitSignal(id: id, phase: .arrive), now: link.now, canShow: true), [.show(id)],
                       "Without the saved history a restarted Mac would draw the same visit again.")
        link.mac = MacVisit(history: saved)
        link.lastReply = nil
        XCTAssertFalse(link.phone.acknowledged)
        for _ in 0..<3 {
            link.advance(1)
            link.exchange()
            XCTAssertLessThanOrEqual(link.catsDrawn, 1)
        }
        XCTAssertEqual(link.commands, [.show(id)], "The same visit id is never drawn twice.")
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.phone.outcome, .visited)
    }

    func testMacHistoryStaysBoundedAndKeepsTheNewestVisits() {
        var mac = MacVisit()
        var ids: [UUID] = []
        for second in 0..<(MacVisit.historyLimit + 5) {
            let id = UUID()
            ids.append(id)
            _ = mac.receive(VisitSignal(id: id, phase: .arrive), now: TimeInterval(second), canShow: true)
        }
        XCTAssertEqual(mac.history.count, MacVisit.historyLimit)
        XCTAssertEqual(mac.history.last?.id, ids.last)
        let restored = MacVisit(history: mac.history)
        XCTAssertNil(restored.showing, "An overlay from an earlier run is gone.")
    }

    func testSavedVisitsBelongToOneRegistration() throws {
        let key = SessionCipher.makeKey()
        let tag = VisitRegistration.tag(for: key)
        XCTAssertEqual(tag, VisitRegistration.tag(for: key))
        XCTAssertNotEqual(tag, VisitRegistration.tag(for: SessionCipher.makeKey()))
        XCTAssertEqual(tag.count, 16)
        XCTAssertFalse(tag.contains(key.base64EncodedString()))
        let saved = SavedPhoneVisit(registration: tag, id: UUID())
        XCTAssertEqual(try JSONDecoder().decode(SavedPhoneVisit.self, from: JSONEncoder().encode(saved)), saved)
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

    func testInteractiveVisitRenewsOnlyWhileConnectedAndCanBeRecalled() throws {
        for recall in [false, true] {
            var link = Link()
            let id = try XCTUnwrap(link.phone.invite(now: link.now, departure: 0, homecoming: 1, interactive: true))
            link.advance(1)
            for _ in 0..<45 {
                link.exchange()
                link.advance(1)
                XCTAssertEqual(link.mac.showing, id)
                XCTAssertEqual(link.catsDrawn, 1)
            }
            if recall {
                link.phone.recall(now: link.now)
                link.exchange()
                link.advance(1)
                link.exchange()
            } else {
                link.advance(VisitTiming.silence)
                XCTAssertNil(link.mac.showing)
                link.advance(VisitTiming.longestShow + VisitTiming.transit)
            }
            XCTAssertEqual(link.commands, [.show(id), .dismiss(id)])
            XCTAssertEqual(link.phone.stage, .coming)
        }
    }

    func testQuietChangeEndsAnInteractiveVisitAndConfirmsReturn() throws {
        var link = Link()
        let id = try XCTUnwrap(link.phone.invite(now: link.now, departure: 0, homecoming: 1, interactive: true))
        link.advance(1)
        link.exchange()
        link.advance(1)
        link.exchange()
        link.canShow = false
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.commands, [.show(id), .dismiss(id)])
        XCTAssertEqual(link.mac.outbound?.phase, .returned)
        link.advance(1)
        link.exchange()
        XCTAssertEqual(link.phone.stage, .coming)
        XCTAssertEqual(link.catsDrawn, 1)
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

    // MARK: Records in storage

    private func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("VisitStateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// A file whose folder is a plain file, so nothing can be written there.
    private func unwritableFile() throws -> DurableFile {
        let blocker = try scratchFolder().appendingPathComponent("blocker")
        try Data("not a folder".utf8).write(to: blocker)
        return DurableFile(url: blocker.appendingPathComponent("history.json"))
    }

    private func fileNumber(_ file: DurableFile) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.url.path)[.systemFileNumber] as? Int)
    }

    func testDurableFileReplacesReadsAndRemoves() throws {
        let file = DurableFile(url: try scratchFolder().appendingPathComponent("nested/record.json"))
        XCTAssertNil(try file.read())
        try file.write(Data("one".utf8))
        try file.write(Data("two".utf8))
        XCTAssertEqual(try file.read(), Data("two".utf8))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: file.url.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, ["record.json"], "No draft file is left behind.")
        try file.remove()
        try file.remove()
        XCTAssertNil(try file.read())
        XCTAssertThrowsError(try unwritableFile().write(Data("x".utf8)))
    }

    func testMacSavesAVisitBeforeDrawingItAndARestartedMacNeverDrawsItAgain() throws {
        let file = DurableFile(url: try scratchFolder().appendingPathComponent("history.json"))
        let registration = VisitRegistration.tag(for: SessionCipher.makeKey())
        var first = MacVisitLedger(file: file)
        first.load(registration: registration)
        let id = UUID()
        XCTAssertEqual(first.receive(VisitSignal(id: id, phase: .arrive), now: 0, canShow: true), [.show(id)])
        XCTAssertNil(first.unsaved)
        XCTAssertNotNil(try file.read(), "The record is in storage before the overlay is asked to draw.")

        // Quits before the overlay appeared.
        var restarted = MacVisitLedger(file: file)
        restarted.load(registration: registration)
        XCTAssertEqual(restarted.receive(VisitSignal(id: id, phase: .arrive), now: 0, canShow: true), [])
        XCTAssertEqual(restarted.outbound, VisitSignal(id: id, phase: .unconfirmed))
        var phone = PhoneVisit(restoring: id, now: 0, homecoming: 2.6)
        phone.receive(restarted.outbound, exchangeOpenedAt: 1, now: 1)
        XCTAssertEqual(phone.outcome, .unconfirmed)
    }

    func testShownVisitKeepsItsResultAcrossALostAcknowledgementAndAMacRestart() throws {
        let file = DurableFile(url: try scratchFolder().appendingPathComponent("history.json"))
        let registration = VisitRegistration.tag(for: SessionCipher.makeKey())
        var phone = PhoneVisit()
        let id = phone.invite(now: 0, departure: 3, homecoming: 2.6)!
        phone.tick(now: 3)
        var mac = MacVisitLedger(file: file)
        mac.load(registration: registration)
        XCTAssertEqual(mac.receive(phone.outbound(now: 3), now: 3, canShow: true), [.show(id)])
        mac.overlayShown(id)
        // Every poll carrying `arrived` is lost, then the Mac quits and starts again.
        var restarted = MacVisitLedger(file: file)
        restarted.load(registration: registration)
        XCTAssertEqual(restarted.visit.history, [MacVisit.Record(id: id, state: .shown)])
        XCTAssertEqual(restarted.receive(phone.outbound(now: 4), now: 4, canShow: true), [])
        phone.receive(restarted.outbound, exchangeOpenedAt: 4.5, now: 5)
        XCTAssertEqual(phone.outcome, .visited)
    }

    func testMacThatCannotSaveTheVisitDrawsNothingAndSaysItFailed() throws {
        var mac = MacVisitLedger(file: try unwritableFile())
        mac.load(registration: VisitRegistration.tag(for: SessionCipher.makeKey()))
        var phone = PhoneVisit()
        let id = phone.invite(now: 0, departure: 3, homecoming: 2.6)!
        phone.tick(now: 3)
        XCTAssertEqual(mac.receive(phone.outbound(now: 3), now: 3, canShow: true), [])
        XCTAssertEqual(mac.unsaved, id)
        XCTAssertNil(mac.visit.showing)
        phone.receive(mac.outbound, exchangeOpenedAt: 3.5, now: 4)
        XCTAssertEqual(phone.outcome, .failed)
    }

    func testOverlayFailureIsSavedAsAFailure() throws {
        let file = DurableFile(url: try scratchFolder().appendingPathComponent("history.json"))
        let registration = VisitRegistration.tag(for: SessionCipher.makeKey())
        var mac = MacVisitLedger(file: file)
        mac.load(registration: registration)
        let id = UUID()
        XCTAssertEqual(mac.receive(VisitSignal(id: id, phase: .arrive), now: 0, canShow: true), [.show(id)])
        mac.drawingFailed(id)
        var restarted = MacVisitLedger(file: file)
        restarted.load(registration: registration)
        _ = restarted.receive(VisitSignal(id: id, phase: .arrive), now: 1, canShow: true)
        XCTAssertEqual(restarted.outbound, VisitSignal(id: id, phase: .failed))
    }

    func testMacWritesHistoryOnlyWhenAVisitChangesAndOnlyForItsRegistration() throws {
        let file = DurableFile(url: try scratchFolder().appendingPathComponent("history.json"))
        let registration = VisitRegistration.tag(for: SessionCipher.makeKey())
        var mac = MacVisitLedger(file: file)
        mac.load(registration: registration)
        let id = UUID()
        _ = mac.receive(VisitSignal(id: id, phase: .arrive), now: 0, canShow: true)
        mac.overlayShown(id)
        let written = try fileNumber(file)
        for second in 1...5 {
            _ = mac.receive(VisitSignal(id: id, phase: .stay), now: TimeInterval(second), canShow: true)
            _ = mac.tick(now: TimeInterval(second), lastReply: TimeInterval(second))
        }
        XCTAssertEqual(try fileNumber(file), written, "Polls that change nothing write nothing.")

        var other = MacVisitLedger(file: file)
        other.load(registration: VisitRegistration.tag(for: SessionCipher.makeKey()))
        XCTAssertEqual(other.visit.history, [])
        XCTAssertNil(try file.read(), "History of another registration is removed.")
        let next = UUID()
        XCTAssertEqual(other.receive(VisitSignal(id: next, phase: .arrive), now: 0, canShow: true), [.show(next)])
        XCTAssertEqual(other.use(registration: nil), .dismiss(next), "Removing the registration removes its visit.")
        XCTAssertNil(try file.read())
    }

    func testRelaunchedPhoneReadsItsAwayVisitFromStorage() throws {
        let location = DurableFile(url: try scratchFolder().appendingPathComponent("visit.json"))
        let registration = VisitRegistration.tag(for: SessionCipher.makeKey())
        let id = UUID()
        var first = PhoneVisitFile(file: location)
        XCTAssertTrue(first.keep(SavedPhoneVisit(registration: registration, id: id)))
        let written = try fileNumber(location)
        XCTAssertTrue(first.keep(SavedPhoneVisit(registration: registration, id: id)))
        XCTAssertEqual(try fileNumber(location), written, "An unchanged visit is not written again.")

        var relaunched = PhoneVisitFile(file: location)
        XCTAssertEqual(relaunched.visit(for: registration), id)
        var replaced = PhoneVisitFile(file: location)
        XCTAssertNil(replaced.visit(for: VisitRegistration.tag(for: SessionCipher.makeKey())))
        XCTAssertNil(try location.read(), "A visit of another registration is removed.")
    }

    func testPhoneThatCannotSaveTheVisitNeverOffersIt() throws {
        var storage = PhoneVisitFile(file: try unwritableFile())
        let registration = VisitRegistration.tag(for: SessionCipher.makeKey())
        var phone = PhoneVisit()
        let id = phone.invite(now: 0, departure: 3, homecoming: 2.6)!
        XCTAssertNil(phone.mustSurviveRestart, "Nothing needs saving while the cat is still on the cushion.")
        phone.tick(now: 3)
        XCTAssertEqual(phone.mustSurviveRestart, id)
        // PhoneLink saves the away visit before building each reply and withdraws it when that fails.
        if !storage.keep(SavedPhoneVisit(registration: registration, id: id)) { phone.couldNotSave(now: 3) }
        XCTAssertNil(phone.outbound(now: 3))
        XCTAssertEqual(phone.stage, .coming)
        XCTAssertEqual(phone.outcome, .notSaved)
        XCTAssertTrue(storage.keep(nil))
    }
}
