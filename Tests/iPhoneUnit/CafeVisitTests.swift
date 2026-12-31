import Foundation
import MacLoungeKit
import XCTest

@MainActor
final class CafeVisitTests: XCTestCase {
    typealias Index = CottageEvidenceIndex
    typealias Event = Index.Evidence
    private let visit = CafeVisit()
    private let source = SampleFeed()

    private func load(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json")))
    }

    private func start(_ name: String = "cache-a-full") throws {
        visit.activate(paired: true, active: true, live: true)
        visit.bind(source)
        XCTAssertNil(visit.page)
        try receive(name)
        visit.enter()
        XCTAssertTrue(visit.showing)
    }

    private func receive(_ name: String, full: Bool = false) throws {
        let request = try XCTUnwrap(source.index.begin(source.key, frame: source.nextFrame(),
                                                       current: source.access()?.current, full: full))
        let result = source.index.receive(try load(name), for: request, current: source.access()?.current)
        if name.hasSuffix("revoked") {
            guard case .unavailable = result else { return XCTFail("Unexpected update \(result)") }
        } else {
            XCTAssertEqual(result, .updated, name)
        }
        source.changed?()
    }

    func testNoProviderMeansNoEntryOrEvidence() {
        visit.activate(paired: true, active: true, live: true)
        visit.enter()
        XCTAssertNil(visit.page)
        XCTAssertFalse(visit.showing)
        visit.bind(source)
        visit.enter()
        XCTAssertNil(visit.page)
        XCTAssertFalse(visit.showing)
    }

    func testOnlyCheckedEmptyRecordsDescribeAnEmptyCafe() throws {
        try start()
        XCTAssertEqual(visit.activityStatus, "Shared activity is available in the living room.")
        let request = try XCTUnwrap(source.index.begin(source.key, frame: source.nextFrame(),
                                                       current: source.access()?.current, full: true))
        var full = try XCTUnwrap(JSONSerialization.jsonObject(with: load("cache-a-full")) as? [String: Any])
        full["agents"] = [Any]()
        let data = try JSONSerialization.data(withJSONObject: full)
        XCTAssertEqual(source.index.receive(data, for: request, current: source.access()?.current), .updated)
        source.changed?()
        XCTAssertEqual(visit.page?.events.count, 0)
        XCTAssertEqual(visit.activityStatus, "No public activity to show for this Mac.")
        source.connection = nil
        source.changed?()
        XCTAssertEqual(visit.activityStatus, "Offline. Current team activity can’t be verified.")
        visit.bind(nil)
        XCTAssertEqual(visit.activityStatus, "Team records are unavailable. Activity can’t be verified.")
    }

    func testTwoCasesAndEmptyUpdateKeepOneAnimalPerAgentAndExactSelection() throws {
        try start()
        let first = try XCTUnwrap(visit.page?.events.last)
        visit.select(first, detail: true)
        XCTAssertEqual(visit.page?.events.count, 6)
        try receive("cache-b-delta")
        let page = try XCTUnwrap(visit.page)
        XCTAssertEqual(page.agents.count, 2)
        XCTAssertEqual(page.events.map(\.seq), [1, 2, 3, 5, 6, 7, 8, 9, 10, 11])
        XCTAssertEqual(page.events.map(\.caseID), Array(repeating: "case-21", count: 6) + Array(repeating: "case-22", count: 4))
        XCTAssertEqual(page.events.last?.cafeAction, "Disagreed")
        XCTAssertEqual(page.events.last?.cafeReason, "Candidate is still in use")
        XCTAssertEqual(page.events.last?.measuredAt, "2030-01-01T00:00:32Z")
        XCTAssertEqual(page.events[4].cafeAction, "Read the opinion")
        XCTAssertEqual(page.events[5].cafeAction, "Replied to the review request")
        XCTAssertEqual(page.events[5].cafeReference, "Read #6")
        XCTAssertEqual(visit.selection, first)
        try receive("cache-empty-delta")
        XCTAssertEqual(visit.page, page)
        XCTAssertEqual(visit.selection, first)
        XCTAssertTrue(visit.detail)
    }

    func testClosingAndReopeningDoesNotRestoreSelection() throws {
        try start()
        visit.select(try XCTUnwrap(visit.page?.events.first), detail: true)
        visit.leave()
        XCTAssertFalse(visit.showing)
        visit.enter()
        XCTAssertTrue(visit.showing)
        XCTAssertNil(visit.selection)
        XCTAssertFalse(visit.detail)
    }

    func testRevocationAndUnpairingDropTheWholeVisit() throws {
        try start()
        let old = try XCTUnwrap(visit.page?.events.first)
        visit.select(old, detail: true)
        try receive("cache-revoked")
        XCTAssertNil(visit.page)
        XCTAssertFalse(visit.showing)
        XCTAssertNil(visit.selection)
        try receive("cache-a-full")
        visit.enter()
        visit.select(old, detail: true)
        XCTAssertNil(visit.selection)
        visit.activate(paired: false, active: true, live: false)
        visit.activate(paired: true, active: true, live: true)
        XCTAssertNil(visit.page)
        XCTAssertNil(source.index.snapshot(source.key, current: source.access()?.current))
    }

    func testSameWatermarkNewRegistrationAndNarrowedPublicationNeverReviveAnAnimalOrSelection() throws {
        try start("cache-a-and-b-full")
        let initial = try XCTUnwrap(visit.page)
        visit.select(try XCTUnwrap(initial.events.last), detail: true)
        source.registration = UUID()
        source.authority = .successor
        try receive("cache-reappointed")
        let one = try XCTUnwrap(visit.page)
        XCTAssertEqual(one.events.map(\.seq), [12])
        XCTAssertNotEqual(one.agents.first?.id, initial.agents.last?.id)
        XCTAssertNil(visit.selection)
        XCTAssertFalse(visit.detail)
        let stale = try XCTUnwrap(one.events.first)
        visit.select(stale, detail: true)
        source.publication = UUID()
        source.authority = .reduced
        try receive("cache-source-replaced")
        let two = try XCTUnwrap(visit.page)
        XCTAssertEqual(one.seq, two.seq)
        XCTAssertEqual(one.measuredAt, two.measuredAt)
        XCTAssertEqual(two.events.map(\.seq), [8, 10])
        XCTAssertEqual(two.assignments.map(\.assignment.assignmentID), ["assignment-51"])
        visit.select(stale, detail: true)
        XCTAssertNil(visit.selection)
        XCTAssertFalse(visit.detail)
    }

    func testDocumentReadbackShowsOnlyTheObserverAndNamesTheExecutorSeparately() throws {
        source.key = .init(deviceID: "mac-a", stream: .document)
        try start("document-full")
        let page = try XCTUnwrap(visit.page)
        XCTAssertEqual(page.agents.map(\.id.agentID), ["actor-32"])
        XCTAssertEqual(page.events.first?.cafeReference, "Executed by Your Mac")
        XCTAssertEqual(page.events.first?.cafeRole, "Observer")
        try receive("document-empty-delta")
        XCTAssertEqual(page, visit.page)
        try receive("document-revoked")
        XCTAssertNil(visit.page)
    }

    func testDisconnectUsesHistoryAndReconnectNeedsANewSelection() throws {
        try start()
        let old = try XCTUnwrap(visit.page?.events.first)
        visit.select(old, detail: true)
        source.connection = nil
        source.changed?()
        visit.activate(paired: true, active: true, live: false)
        XCTAssertEqual(visit.page?.offline, true)
        XCTAssertNil(visit.selection)
        XCTAssertTrue(visit.textOnly)
        visit.select(old, detail: true)
        XCTAssertEqual(visit.selection, old)
        XCTAssertNil(visit.review(using: { _ in true }))
        source.connection = UUID()
        visit.activate(paired: true, active: true, live: true)
        XCTAssertEqual(visit.page?.offline, true)
        try receive("cache-a-and-b-full")
        XCTAssertEqual(visit.page?.offline, false)
        XCTAssertNil(visit.selection)
        visit.select(old, detail: true)
        XCTAssertNil(visit.selection)
    }

    func testUnknownConsentOnEntryAndExpiredConsentOnTapFailClosedWithoutANotification() throws {
        try start()
        let old = try XCTUnwrap(visit.page?.events.first)
        source.authorized = false
        visit.select(old, detail: true)
        XCTAssertNil(visit.page)
        source.authorized = true
        try receive("cache-a-full")
        source.until = .now - .seconds(1)
        visit.enter()
        XCTAssertFalse(visit.showing)
        XCTAssertNil(visit.page)
    }

    func testInactiveAndDisconnectedWithoutHistoricalPermissionStayHidden() throws {
        try start()
        visit.activate(paired: true, active: false, live: true)
        XCTAssertNil(visit.page)
        source.authorized = false
        visit.activate(paired: true, active: true, live: true)
        XCTAssertNil(visit.page)
        source.authorized = true
        try receive("cache-a-full")
        visit.activate(paired: true, active: true, live: false)
        XCTAssertNil(visit.page)
        visit.activate(paired: true, active: true, live: true)
        XCTAssertNil(visit.page)
    }
    private func route(_ card: CafeRoute.Card? = nil, publication: UUID? = nil) -> CafeRoute {
        CafeRoute(registration: source.registration, publication: publication ?? source.publication,
                  caseID: "case-21", revision: 2,
                  card: card ?? .cache(.init(offer: CacheOffer(id: UUID(), target: "target", revision: 5, project: "Project",
                                                   kind: "Build", allocated: 400, lastChanged: nil,
                                                   expires: Date().addingTimeInterval(60), secondsLeft: 60), session: UUID())))
    }

    private func reviewing() throws -> CafeRoute {
        try start()
        let chosen = route()
        source.target = chosen
        visit.select(try XCTUnwrap(visit.page?.events.first), detail: true)
        return chosen
    }

    func testFullCheckSurvivesOnlyTheCountdownChanging() throws {
        let original = try reviewing()
        guard case .cache(let review) = original.card else { return XCTFail() }
        let offer = review.offer
        let fresh = route(.cache(.init(offer: CacheOffer(id: offer.id, target: offer.target, revision: offer.revision,
                                            project: offer.project, kind: offer.kind, allocated: offer.allocated,
                                            lastChanged: offer.lastChanged, expires: offer.expires, secondsLeft: 59), session: review.session)))
        var opened: [CafeRoute.Card] = []
        visit.check(original, using: { _ in true }) { opened.append($0) }
        source.target = fresh
        source.changed?()
        XCTAssertTrue(visit.checking)
        source.pending?(try load("cache-a-and-b-full"))
        XCTAssertEqual(opened, [fresh.card])
    }

    func testSameIDDoesNotOverrideTheReviewOrTheRoomSession() throws {
        let original = try reviewing()
        guard case .cache(let review) = original.card else { return XCTFail() }
        let offer = review.offer
        func changed(_ edit: (inout [String: Any]) -> Void) throws -> CacheOffer {
            var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(offer)) as? [String: Any])
            edit(&fields)
            return try JSONDecoder().decode(CacheOffer.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let hidden = try changed { $0["keptByActivity"] = ["Other project"] }
        XCTAssertNil(PhoneCacheChoice.Review(offer: hidden, session: review.session).cafeReview(for: offer))
        XCTAssertNil(review.cafeReview(for: nil))
        let alternatives = try [
            changed { $0["target"] = "other" }, changed { $0["revision"] = 6 },
            changed { $0["kind"] = "Changed" }, changed { $0["project"] = "Elsewhere" },
            changed { $0["allocated"] = 1 }, changed { $0["lastChanged"] = 1234 },
            changed { $0["expires"] = 0 }, changed { $0["secondsLeft"] = 0 },
            changed { $0["secondsLeft"] = 61 }, hidden
        ]
        for next in alternatives {
            XCTAssertNil(review.cafeReview(for: next))
            XCTAssertFalse(route(.cache(.init(offer: next, session: review.session))).continues(original))
        }
        visit.check(original, using: { _ in true }) { _ in XCTFail("New session") }
        source.target = route(.cache(.init(offer: offer, session: UUID())))
        source.changed?()
        source.target = original
        source.changed?()
        source.pending?(try load("cache-a-and-b-full"))
        XCTAssertFalse(visit.checking)
        XCTAssertFalse(visit.inRoomReview)
        XCTAssertFalse(visit.needsRecheck)
    }

    func testOnlyCurrentMissingReplyOffersAnExplicitRecheck() throws {
        let original = try reviewing()
        var opened = [CafeRoute.Card]()
        let frame = source.frame
        func check() { visit.check(original, using: { _ in true }) { opened.append($0) } }
        check()
        let first = try XCTUnwrap(source.pending)
        check()
        XCTAssertEqual(source.frame, frame + 1)
        XCTAssertTrue(visit.checking)
        XCTAssertFalse(visit.needsRecheck)
        first(nil)
        XCTAssertTrue(visit.needsRecheck)
        XCTAssertFalse(visit.checking)
        XCTAssertEqual(source.frame, frame + 1)
        XCTAssertTrue(opened.isEmpty)
        check()
        XCTAssertEqual(source.frame, frame + 2)
        first(nil)
        first(try load("cache-a-and-b-full"))
        XCTAssertTrue(visit.checking)
        XCTAssertFalse(visit.needsRecheck)
        XCTAssertTrue(opened.isEmpty)
        source.pending?(try load("cache-a-and-b-full"))
        XCTAssertEqual(opened, [original.card])
        visit.returned()
        check()
        source.pending?(nil)
        XCTAssertTrue(visit.needsRecheck)
        let late = source.pending
        visit.select(try XCTUnwrap(visit.page?.events.last), detail: true)
        late?(nil)
        XCTAssertFalse(visit.needsRecheck)
        XCTAssertEqual(opened.count, 1)
    }

    func testNewDeadlineOrWithdrawnGrantCannotExplainOrOpenAnOldCheck() throws {
        let original = try reviewing()
        for data in [nil, try load("cache-a-and-b-full")] {
            visit.check(original, using: { _ in true }) { _ in XCTFail("Changed deadline") }
            XCTAssertTrue(visit.checking)
            source.until += .seconds(1)
            source.pending?(data)
            XCTAssertFalse(visit.needsRecheck)
            XCTAssertFalse(visit.checking)
            XCTAssertFalse(visit.inRoomReview)
        }
        visit.check(original, using: { _ in true }) { _ in XCTFail("Permission ended") }
        source.authorized = false
        source.pending?(nil)
        XCTAssertFalse(visit.needsRecheck)
        XCTAssertNil(visit.page)
    }

    func testReviewRequiresIndependentCardAndSource() throws {
        let chosen = try reviewing()
        XCTAssertNil(visit.review(using: { _ in false }))
        XCTAssertEqual(visit.review(using: { $0 == chosen.card }), chosen)
        for bad in [route(publication: UUID()), route(.team(LoungeCard(id: "different", kind: "team.v1", title: "Other"))),
                    CafeRoute(registration: UUID(), publication: source.publication,
                              caseID: "case-21", revision: 2, card: chosen.card),
                    CafeRoute(registration: source.registration, publication: source.publication,
                              caseID: "case-21", revision: 1, card: chosen.card),
                    CafeRoute(registration: source.registration, publication: source.publication,
                              caseID: "case-22", revision: 2, card: chosen.card)] {
            source.target = bad
            source.changed?()
            XCTAssertNil(visit.review(using: { _ in true }))
        }
        source.target = nil
        source.changed?()
        XCTAssertNil(visit.review(using: { _ in true }))
    }

    func testFullConfirmationThenReturnChecksPermissionAndPosition() throws {
        let route = try reviewing()
        var opened: [CafeRoute.Card] = []
        let event = try XCTUnwrap(visit.selection)
        visit.check(route, using: { $0 == route.card }) { opened.append($0) }
        XCTAssertTrue(visit.checking)
        XCTAssertTrue(opened.isEmpty)
        let response = try load("cache-a-and-b-full")
        source.pending?(response)
        source.pending?(response)
        XCTAssertEqual(opened, [route.card])
        XCTAssertTrue(visit.inRoomReview)
        visit.returned()
        XCTAssertEqual(visit.selection, event)
        XCTAssertTrue(visit.detail)
        visit.check(route, using: { $0 == route.card }) { opened.append($0) }
        source.pending?(response)
        source.authorized = false
        visit.returned()
        XCTAssertFalse(visit.showing)
        XCTAssertNil(visit.page)
    }

    func testNoNavigationOnCardChangeBetweenCheckAndReply() throws {
        let route = try reviewing()
        var live: CafeRoute.Card? = route.card
        visit.check(route, using: { $0 == live }) { _ in XCTFail("Card disappeared") }
        live = nil
        source.pending?(try load("cache-a-and-b-full"))
        XCTAssertFalse(visit.inRoomReview)
        XCTAssertFalse(visit.checking)
    }

    func testAWithdrawnRoomBindingCannotBeReinstatedByDelayedFull() throws {
        let route = try reviewing()
        visit.check(route, using: { _ in true }) { _ in XCTFail("Withdrawn") }
        source.target = nil
        source.changed?()
        source.target = route
        source.changed?()
        source.pending?(try load("cache-a-and-b-full"))
        XCTAssertFalse(visit.inRoomReview)
    }

    func testBackOrWithdrawalCancelsAConfirmation() throws {
        let route = try reviewing()
        visit.check(route, using: { _ in true }) { _ in XCTFail("Left the detail") }
        visit.back()
        source.pending?(try load("cache-a-and-b-full"))
        XCTAssertFalse(visit.detail)
        visit.select(try XCTUnwrap(visit.selection), detail: true)
        visit.check(route, using: { _ in true }) { _ in XCTFail("Revoked") }
        source.pending?(try load("cache-revoked"))
        XCTAssertNil(visit.page)
        XCTAssertFalse(visit.showing)
    }

    func testRoomCardNeedsASameGenerationAndVerifiedDocumentBinding() throws {
        source.key = .init(deviceID: "mac-a", stream: .document)
        try start("document-full")
        var card = LoungeCard(id: "team:request", kind: "team.v1", title: "Check", digest: "binding",
                              fields: ["Target": "schedule.md", "Change": "Read", "Version": "2"])
        func attach(_ card: LoungeCard) {
            source.target = CafeRoute(registration: source.registration, publication: source.publication,
                                      caseID: "case-17", revision: 2, card: .team(card))
            source.changed?()
        }
        visit.select(try XCTUnwrap(visit.page?.events.first), detail: true)
        attach(card)
        XCTAssertNil(visit.review(using: { _ in true }))
        card.generation = "new"
        attach(card)
        let route = try XCTUnwrap(visit.review(using: { $0 == .team(card) }))
        visit.check(route, using: { $0 == .team(card) }) { _ in XCTFail("Changed generation") }
        card.generation = "later"
        source.pending?(try load("document-full"))
        XCTAssertFalse(visit.inRoomReview)
    }
    func testLeavingDetailStopsNavigationButStillReceivesWithdrawal() throws {
        let route = try reviewing()
        visit.check(route, using: { _ in true }) { _ in XCTFail("Cancelled") }
        visit.back()
        source.pending?(try load("cache-revoked"))
        XCTAssertNil(visit.page)
        XCTAssertNil(visit.selection)
        XCTAssertFalse(visit.showing)
    }

    func testAChangedDeviceCannotResurfaceAFormerReadersPage() throws {
        try start()
        let original = source.key
        source.key = .init(deviceID: "mac-b", stream: .cache)
        source.changed?()
        XCTAssertNil(visit.page)
        source.key = original
        source.changed?()
        XCTAssertNil(visit.page)
        XCTAssertNil(source.index.snapshot(original, current: source.access()?.current))
    }

    func testOneActorWithTwoCurrentAppointmentsKeepsIndependentPositions() throws {
        source.separateAppointment = true
        try start()
        let first = try XCTUnwrap(visit.page?.events.first)
        let data = try load("cache-a-and-b-full")
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var agents = try XCTUnwrap(root["agents"] as? [[String: Any]])
        var extra = agents[0]
        let points = try XCTUnwrap(extra["evidence"] as? [[String: Any]])
        extra["assignment_id"] = "assignment-54"
        extra["evidence"] = Array(points.suffix(2))
        agents[0]["evidence"] = Array(points.dropLast(2))
        agents.append(extra)
        root["agents"] = agents
        let frame = try XCTUnwrap(source.index.begin(source.key, frame: source.nextFrame(), current: source.access()?.current,
                                                     full: true))
        let update = source.index.receive(try JSONSerialization.data(withJSONObject: root), for: frame,
                                          current: source.access()?.current)
        XCTAssertEqual(update, .updated)
        source.changed?()
        let page = try XCTUnwrap(visit.page)
        XCTAssertEqual(page.agents.count, 2)
        XCTAssertEqual(page.agents.first?.assignments.map(\.positions), [[1, 3, 5], [8, 10]])
        visit.select(first, detail: true)
        XCTAssertEqual(visit.selection?.assignment.assignmentID, "assignment-51")
        visit.select(try XCTUnwrap(page.events.first(where: { $0.seq == 8 })), detail: true)
        XCTAssertEqual(visit.selection?.assignment.assignmentID, "assignment-54")
    }

    func testNoEvidenceMeansNoFabricatedAgent() throws {
        visit.activate(paired: true, active: true, live: true)
        visit.bind(source)
        let data = try load("cache-a-full")
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        root["agents"] = []
        let frame = try XCTUnwrap(source.index.begin(source.key, frame: source.nextFrame(), current: source.access()?.current))
        let update = source.index.receive(try JSONSerialization.data(withJSONObject: root), for: frame,
                                          current: source.access()?.current)
        XCTAssertEqual(update, .updated)
        source.changed?()
        visit.enter()
        XCTAssertTrue(visit.textOnly)
        XCTAssertEqual(visit.page?.agents, [])
        XCTAssertEqual(visit.page?.events, [])
        XCTAssertNil(visit.selection)
    }

    func testDisplayDeadlineClosesAnOpenDetailWithoutAReply() async throws {
        source.until = .now + .milliseconds(100)
        try start()
        visit.select(try XCTUnwrap(visit.page?.events.first), detail: true)
        await visit.waitForExpiry()
        XCTAssertNil(visit.page)
        XCTAssertNil(visit.selection)
        XCTAssertFalse(visit.showing)
        XCTAssertNil(source.index.snapshot(source.key, current: source.access()?.current))
    }
}

// This local grant is independent of all public JSON, including the returned roster.
@MainActor
private final class SampleFeed: CafeSource {
    typealias Index = CottageEvidenceIndex
    enum Authority { case original, successor, reduced }
    var changed: (() -> Void)?
    let index = Index()
    var key = Index.Key(deviceID: "mac-a", stream: .cache)
    var separateAppointment = false
    var authorized = true
    var authority = Authority.original
    var registration = UUID(), publication = UUID(), connection: UUID? = UUID()
    let other = UUID(), roster = UUID(), consent = UUID(), pairing = UUID(), grant = UUID(), permission = UUID()
    var until = ContinuousClock.now + .seconds(300)
    var frame: UInt64 = 0
    var target: CafeRoute?
    var pending: ((Data?) -> Void)?

    func access() -> CafeAccess? {
        guard authorized else { return nil }
        let document = key.stream == .document
        let researcher = Index.Assignment(agentID: "actor-11", assignmentID: "assignment-51", role: .researcher)
        let reviewer = Index.Assignment(agentID: "actor-12", assignmentID: "assignment-52", role: .reviewer)
        let pair = CacheWorkView.Pair(researcher: "actor-11", reviewer: "actor-12", permission: permission)
        let members: Set<Index.Assignment>
        switch (document, authority) {
        case (true, _):
            members = [.init(agentID: "actor-31", assignmentID: "assignment-71", role: .executor),
                       .init(agentID: "actor-32", assignmentID: "assignment-72", role: .observer)]
        case (false, .original): members = [researcher, reviewer]
        case (false, .successor): members = [.init(agentID: "actor-12", assignmentID: "assignment-53", role: .reviewer)]
        case (false, .reduced): members = [researcher]
        }
        let second: Set<Index.Assignment> = separateAppointment
            ? [.init(agentID: "actor-11", assignmentID: "assignment-54", role: .researcher), reviewer] : members
        let cases: [String: Index.Source] = document
            ? ["case-17": .init(publication: publication, revision: 2, assignments: members)]
            : ["case-21": .init(publication: publication, revision: 2, assignments: members,
                               consultations: authority == .original ? [pair] : []),
               "case-22": .init(publication: other, revision: 1, assignments: second)]
        let channel = DocumentReadbackView.Scope(source: key.deviceID, reader: "phone", registration: registration,
                                                  roster: roster, consent: consent, since: 9,
                                                  actors: Set(members.map(\.agentID)), cases: Set(cases.keys))
        let scope = Index.Scope(channel: channel, feed: document ? .document : .cache(setup: pairing, grant: grant),
                                sources: cases, expires: 300)
        return CafeAccess(current: .init(scope: scope, connection: connection, now: 65), until: until)
    }

    func route(for evidence: Index.Evidence) -> CafeRoute? { target }
    func nextFrame() -> UInt64 { frame += 1; return frame }
    func request(_ request: Index.Request, completion: @escaping (Data?) -> Void) {
        XCTAssertNil(request.acceptedReply)
        XCTAssertNil(request.afterSeq)
        pending = completion
    }
}
