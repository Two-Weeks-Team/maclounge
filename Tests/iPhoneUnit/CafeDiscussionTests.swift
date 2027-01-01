import Foundation
import MacLoungeKit
import XCTest

@MainActor
final class CafeDiscussionTests: XCTestCase {
    typealias Index = CottageEvidenceIndex
    typealias Event = Index.Evidence
    typealias Object = [String: Any]
    private let visit = CafeVisit()
    private let source = DiscussionFeed()

    private func data(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json")))
    }

    @discardableResult private func receive(_ bytes: Data, full: Bool = true) throws -> Index.Update {
        let access = source.access()?.current
        let read = try XCTUnwrap(source.index.begin(source.key, frame: source.nextFrame(), current: access, full: full))
        let result = source.index.receive(bytes, for: read, current: access)
        source.changed?()
        return result
    }

    private func start(_ name: String = "cache-a-full") throws -> [Event] {
        visit.activate(paired: true, active: true, live: true)
        visit.bind(source)
        XCTAssertEqual(try receive(data(name)), .updated)
        visit.enter()
        return try XCTUnwrap(visit.page?.events)
    }

    private func modify(_ change: (inout [Object], inout [Object]) -> Void) throws -> Data {
        var page = try XCTUnwrap(JSONSerialization.jsonObject(with: data("cache-a-full")) as? Object)
        var events = try XCTUnwrap(page["events"] as? [Object])
        var agents = try XCTUnwrap(page["agents"] as? [Object])
        change(&events, &agents)
        page["events"] = events
        page["agents"] = agents
        page["seq"] = events.last?["seq"]
        page["measured_at"] = events.last?["measured_at"]
        return try JSONSerialization.data(withJSONObject: page, options: .sortedKeys)
    }

    func testAllThreeEntriesResolveOneReviewAndNeverUseTheSeparateVote() throws {
        let chain = Array(try start().suffix(3))
        XCTAssertEqual(try receive(data("cache-b-delta"), full: false), .updated)
        XCTAssertEqual(try receive(data("cache-empty-delta"), full: false), .updated)
        let events = try XCTUnwrap(visit.page?.events)
        XCTAssertEqual(events.map(\.seq), [1, 2, 3, 5, 6, 7, 8, 9, 10, 11])
        XCTAssertEqual(chain.map(\.assignment.agentID), ["actor-11", "actor-12", "actor-12"])
        XCTAssertEqual(chain.map(\.action), [.reviewRequested, .opinionRead(request: 5), .replied(read: 6)])
        XCTAssertEqual(chain.map(\.measuredAt), ["2030-01-01T00:00:25Z", "2030-01-01T00:00:26Z", "2030-01-01T00:00:27Z"])
        XCTAssertEqual(events.last?.cafeAction, "Disagreed")
        for event in events {
            visit.select(event, detail: true)
            let record = visit.discussion(for: event)
            XCTAssertEqual(record?.events, chain.contains(event) ? chain : nil)
            XCTAssertEqual(record?.sharedUTCDate, chain.contains(event) ? "2030-01-01" : nil)
            XCTAssertNil(visit.review(using: { _ in true }))
        }
        XCTAssertNil(source.pending)
        XCTAssertEqual(source.frame, 3)
    }

    func testLongGapOverMidnightKeepsTheLinksAndBothDates() throws {
        let bytes = try modify { rows, _ in rows[5]["measured_at"] = "2030-01-02T00:00:02Z" }
        visit.activate(paired: true, active: true, live: true)
        visit.bind(source)
        XCTAssertEqual(try receive(bytes), .updated)
        visit.enter()
        let event = try XCTUnwrap(visit.page?.events.last)
        visit.select(event, detail: true)
        let record = try XCTUnwrap(visit.discussion(for: event))
        XCTAssertNil(record.sharedUTCDate)
        XCTAssertEqual(record.events.map(\.seq), [5, 6, 7])
    }

    func testSameTimeInterleavedRequestsUseTheirActualReferences() throws {
        let bytes = try modify { rows, agents in
            func point(_ seq: Int) -> Object { ["device_id": "mac-a", "stream": "cache", "seq": seq] }
            func row(_ template: Int, _ seq: Int, _ previous: Int? = nil) -> Object {
                var result = rows[template]
                result["ref"] = point(seq)
                result["seq"] = seq
                result["measured_at"] = "2030-01-01T00:00:27Z"
                result["previous"] = previous.map(point)
                return result
            }
            rows = Array(rows.prefix(3)) + [row(3, 5), row(3, 6), row(4, 7, 6), row(4, 8, 5),
                                           row(5, 9, 8), row(5, 10, 7)]
            agents[0]["evidence"] = [1, 3, 5, 6].map(point)
            agents[1]["evidence"] = [2, 7, 8, 9, 10].map(point)
        }
        visit.activate(paired: true, active: true, live: true)
        visit.bind(source)
        XCTAssertEqual(try receive(bytes), .updated)
        visit.enter()
        let events = try XCTUnwrap(visit.page?.events)
        for event in events.suffix(6) {
            visit.select(event, detail: true)
            let expected: [UInt64] = [5, 8, 9].contains(event.seq) ? [5, 8, 9] : [6, 7, 10]
            XCTAssertEqual(visit.discussion(for: event)?.events.map(\.seq), expected)
        }
        visit.showDiscussionEvent(events[3], from: events[8])
        XCTAssertEqual(visit.selection?.seq, 10)
    }

    func testWrongPredecessorsPeersRevisionsAndAppointmentsFailClosed() throws {
        let corruptions: [(inout [Object], inout [Object]) -> Void] = [
            { rows, _ in rows[4]["previous"] = rows[2]["ref"] },
            { rows, _ in rows[5]["previous"] = rows[3]["ref"] },
            { rows, _ in rows[3]["peer_id"] = "actor-11" },
            { rows, _ in rows[5]["peer_id"] = "actor-12" },
            { rows, _ in rows[4]["case_id"] = "case-22"; rows[4]["source_revision"] = 1 },
            { rows, _ in rows[5]["source_revision"] = 3 },
            { rows, _ in rows[5]["role"] = "researcher" },
            { rows, _ in rows[5]["ref"] = ["device_id": "mac-b", "stream": "cache", "seq": 7] },
            { rows, _ in rows[4]["previous"] = ["device_id": "mac-a", "stream": "document", "seq": 5] },
            { _, agents in agents[1]["assignment_id"] = "assignment-53" },
            { rows, _ in rows.removeLast() }
        ]
        for change in corruptions {
            let old = try XCTUnwrap(start().last)
            visit.select(old, detail: true)
            XCTAssertNotNil(visit.discussion(for: old))
            source.registration = UUID() // Exercise invalid input without a prior immutable row.
            XCTAssertEqual(try receive(modify(change)), .needsFull)
            XCTAssertNil(visit.discussion(for: old))
            XCTAssertNil(visit.selection)
        }
    }

    func testOneMissingCitationHidesAllThreeAndReturningPositionsGetFreshIdentities() throws {
        for seq in [5, 6, 7] {
            let original = Array(try start().suffix(3))
            visit.select(original[1], detail: true)
            let narrowed = try modify { _, agents in
                let position = seq == 5 ? 0 : 1
                let points = agents[position]["evidence"] as? [Object]
                agents[position]["evidence"] = points?.filter { $0["seq"] as? Int != seq }
            }
            XCTAssertEqual(try receive(narrowed), .updated)
            XCTAssertEqual(visit.page?.events.map(\.seq), [1, 2, 3])
            XCTAssertNil(visit.selection)
            XCTAssertEqual(try receive(data("cache-a-full")), .updated)
            let next = try XCTUnwrap(visit.page?.events.last)
            visit.select(next, detail: true)
            let restored = try XCTUnwrap(visit.discussion(for: next))
            for old in original {
                XCTAssertFalse(restored.events.contains(old))
                XCTAssertNil(source.index.discussion(containing: old, current: source.access()?.current))
                visit.showDiscussionEvent(old, from: next)
                XCTAssertEqual(visit.selection, next)
            }
        }
    }

    func testChangedScopeIsCheckedEvenBeforeTheNextNotification() throws {
        let changes: [(DiscussionFeed) -> Void] = [
            { $0.registration = UUID() }, { $0.roster = UUID() }, { $0.consent = UUID() },
            { $0.publication = UUID() }, { $0.grant = UUID() }, { $0.pair = UUID() },
            { $0.assignment = "assignment-53" }, { $0.until = .now }, { $0.tick = 300 },
            { $0.allowed = false }, { $0.connection = nil }, { $0.connection = UUID() }
        ]
        for change in changes {
            source.reset()
            let old = try XCTUnwrap(start().last)
            visit.select(old, detail: true)
            XCTAssertNotNil(visit.discussion(for: old))
            change(source)
            XCTAssertNil(visit.discussion(for: old))
            source.changed?()
            XCTAssertNil(visit.selection)
        }
    }

    // AC 41b0a184. Each capture names the role that ended. The registered aliases,
    // publications and connection stay fixed. Only the public response narrows.
    func testEndingResearcherWhileReplyIsOpen() throws {
        try checkEnd("researcher", remaining: "actor-12", positions: [2, 4, 9, 11])
    }

    func testEndingReviewerWhileReplyIsOpen() throws {
        try checkEnd("reviewer", remaining: "actor-11", positions: [1, 3, 8, 10])
    }

    private func checkEnd(_ role: String, remaining: String, positions: [UInt64]) throws {
        source.tick = 32
        visit.activate(paired: true, active: true, live: true)
        visit.bind(source)
        let index = source.index
        let key = source.key
        func request() throws -> Index.Request {
            try XCTUnwrap(index.begin(key, frame: source.nextFrame(), current: source.access()?.current))
        }
        func accept(_ bytes: Data, _ frame: Index.Request) -> Index.Update {
            let result = index.receive(bytes, for: frame, current: source.access()?.current)
            source.changed?()
            return result
        }
        let before = try data(role + "-01-before")
        let initial = try request()
        XCTAssertEqual(initial.frame, 1)
        XCTAssertNil(initial.acceptedReply)
        XCTAssertNil(initial.afterSeq)
        XCTAssertEqual(accept(before, initial), .updated)
        visit.enter()
        let original = try XCTUnwrap(visit.page)
        XCTAssertEqual(original.seq, 11)
        XCTAssertEqual(original.events.map(\.seq), [1, 2, 3, 5, 6, 7, 8, 9, 10, 11])
        let reply = try XCTUnwrap(original.events.first { $0.seq == 7 })
        visit.select(reply, detail: true)
        XCTAssertEqual(visit.discussion(for: reply)?.events.map(\.seq), [5, 6, 7])

        source.tick = 34
        let update = try request()
        XCTAssertEqual(update.connection, initial.connection)
        XCTAssertEqual(update.frame, 2)
        XCTAssertEqual(update.acceptedReply, 1)
        XCTAssertEqual(update.afterSeq, 11)
        XCTAssertEqual(accept(try data(role + "-02-accepted"), update), .unavailable(nil))
        XCTAssertNil(visit.page)
        XCTAssertNil(visit.selection)
        XCTAssertNil(visit.deadline)
        XCTAssertFalse(visit.showing || visit.detail || visit.checking || visit.inRoomReview)
        XCTAssertNil(visit.discussion(for: reply))

        let reset = try request()
        XCTAssertEqual(reset.connection, initial.connection)
        XCTAssertEqual(reset.frame, 3)
        XCTAssertNil(reset.acceptedReply)
        XCTAssertNil(reset.afterSeq)
        XCTAssertEqual(accept(before, initial), .ignored)
        visit.enter()
        XCTAssertFalse(visit.showing)
        XCTAssertNil(visit.page)
        XCTAssertEqual(accept(try data(role + "-03-reset-full"), reset), .updated)
        let fresh = try XCTUnwrap(visit.page)
        XCTAssertEqual(fresh.seq, original.seq)
        XCTAssertEqual(fresh.measuredAt, original.measuredAt)
        XCTAssertEqual(fresh.agents.map { $0.id.agentID }, [remaining])
        XCTAssertEqual(fresh.events.map(\.seq), positions)
        XCTAssertEqual(fresh.assignments.flatMap(\.positions), positions)
        XCTAssertFalse(visit.showing || visit.detail)
        XCTAssertEqual(accept(before, initial), .ignored)
        XCTAssertEqual(accept(try data(role + "-02-accepted"), update), .ignored)
        visit.enter()
        XCTAssertTrue(visit.showing)
        XCTAssertEqual(visit.page, fresh)
        for event in original.events {
            visit.select(event, detail: true)
            XCTAssertNil(visit.selection)
            XCTAssertNil(index.discussion(containing: event, current: source.access()?.current))
        }
        for event in fresh.events {
            visit.select(event, detail: true)
            XCTAssertEqual(visit.selection, event)
            XCTAssertNil(visit.discussion(for: event))
        }
        visit.leave()
        visit.enter()
        XCTAssertNil(visit.selection)
        XCTAssertEqual(visit.page, fresh)
        XCTAssertEqual(source.frame, 3)
    }

    func testTwoPagesAtTheSameWatermarkKeepReappointmentAndNarrowerPublicationSeparate() throws {
        let original = try XCTUnwrap(start("cache-a-and-b-full").first { $0.seq == 5 })
        visit.select(original, detail: true)
        XCTAssertNotNil(visit.discussion(for: original))
        source.registration = UUID()
        source.assignment = "assignment-53"
        XCTAssertEqual(try receive(data("cache-reappointed")), .updated)
        let successor = try XCTUnwrap(visit.page)
        XCTAssertEqual(successor.seq, 12)
        XCTAssertEqual(successor.events.map(\.seq), [12])
        let newRead = try XCTUnwrap(successor.events.last)
        visit.select(newRead, detail: true)
        XCTAssertNil(visit.discussion(for: newRead))
        source.narrowed = true
        XCTAssertEqual(try receive(data("cache-source-replaced")), .updated)
        XCTAssertEqual(visit.page?.seq, successor.seq)
        XCTAssertEqual(visit.page?.measuredAt, successor.measuredAt)
        XCTAssertEqual(visit.page?.events.map(\.seq), [8, 10])
        XCTAssertNil(visit.selection)
        for old in [original, newRead] {
            visit.select(old, detail: true)
            XCTAssertNil(visit.selection)
            XCTAssertNil(source.index.discussion(containing: old, current: source.access()?.current))
        }
    }

    func testSameLabelsOnAnotherConnectionCannotReuseTheDisplayedScene() throws {
        let old = try XCTUnwrap(start().last)
        visit.select(old, detail: true)
        let first = try XCTUnwrap(visit.discussion(for: old))
        source.connection = UUID()
        XCTAssertEqual(try receive(data("cache-a-full")), .updated)
        let new = try XCTUnwrap(visit.page?.events.last)
        visit.select(new, detail: true)
        let second = try XCTUnwrap(visit.discussion(for: new))
        XCTAssertEqual(first.events.map(\.seq), second.events.map(\.seq))
        XCTAssertEqual(first.events.map(\.assignment), second.events.map(\.assignment))
        XCTAssertEqual(Set([first, second]).count, 2)
        visit.showDiscussionEvent(first.request, from: first.reply)
        XCTAssertEqual(visit.selection, new)
    }

    func testOnlyActiveDetailCanReselectAndLateTapsCannotUndoBackOrWithdrawal() throws {
        let chain = Array(try start().suffix(3))
        visit.select(chain[0], detail: false)
        XCTAssertNil(visit.discussion(for: chain[0]))
        visit.select(chain[0], detail: true)
        visit.showDiscussionEvent(chain[1], from: chain[0])
        visit.showDiscussionEvent(chain[2], from: chain[0])
        XCTAssertEqual(visit.selection, chain[1])
        visit.back()
        visit.showDiscussionEvent(chain[0], from: chain[1])
        XCTAssertFalse(visit.detail)
        XCTAssertEqual(visit.selection, chain[1])
        visit.select(chain[2], detail: true)
        XCTAssertEqual(try receive(data("cache-revoked")), .unavailable(nil))
        visit.showDiscussionEvent(chain[1], from: chain[2])
        XCTAssertNil(visit.selection)
        XCTAssertFalse(visit.showing)
    }

    func testOfflineHistoryAndReconnectedFullDoNotRestoreTheOriginalChoice() throws {
        let old = try XCTUnwrap(start().last)
        visit.select(old, detail: true)
        source.connection = nil
        source.changed?()
        XCTAssertEqual(visit.page?.offline, true)
        visit.select(old, detail: true)
        XCTAssertNil(visit.discussion(for: old))
        source.connection = UUID()
        source.changed?()
        XCTAssertNil(visit.discussion(for: old))
        XCTAssertEqual(try receive(data("cache-a-full")), .updated)
        XCTAssertNil(visit.selection)
        visit.select(old, detail: true)
        XCTAssertNil(visit.selection)
        let fresh = try XCTUnwrap(visit.page?.events.last)
        visit.select(fresh, detail: true)
        XCTAssertNotNil(visit.discussion(for: fresh))
        visit.activate(paired: false, active: true, live: false)
        XCTAssertNil(visit.discussion(for: fresh))
    }

    func testLivingRoomStillRequiresTheIndependentCheckAndReturnsToTheSameEvidence() throws {
        let chain = Array(try start().suffix(3))
        let offer = CacheOffer(id: UUID(), target: "test", revision: 5, project: "Example", kind: "Build",
                               allocated: 400, lastChanged: nil, expires: .now.addingTimeInterval(60), secondsLeft: 60)
        let route = CafeRoute(registration: source.registration, publication: source.publication,
                              caseID: "case-21", revision: 2, card: .cache(.init(offer: offer, session: UUID())))
        source.target = route
        visit.select(chain[2], detail: true)
        XCTAssertEqual(visit.review(using: { _ in true }), route)
        var opened = [CafeRoute.Card]()
        visit.check(route, using: { _ in true }) { opened.append($0) }
        XCTAssertTrue(visit.checking)
        XCTAssertNil(visit.discussion(for: chain[2]))
        visit.showDiscussionEvent(chain[1], from: chain[2])
        XCTAssertEqual(visit.selection, chain[2])
        visit.cancelCheck()
        source.pending?(try data("cache-a-full"))
        XCTAssertTrue(opened.isEmpty)
        visit.check(route, using: { _ in true }) { opened.append($0) }
        source.pending?(try data("cache-a-full"))
        XCTAssertEqual(opened, [route.card])
        XCTAssertTrue(visit.inRoomReview)
        XCTAssertNil(visit.discussion(for: chain[2]))
        visit.returned()
        XCTAssertEqual(visit.discussion(for: chain[2])?.events, chain)
        visit.leave()
        XCTAssertNil(visit.discussion(for: chain[2]))
    }

    func testDocumentReadbackIsNeverAConsultation() throws {
        source.key = .init(deviceID: "mac-a", stream: .document)
        let event = try XCTUnwrap(start("document-full").last)
        visit.select(event, detail: true)
        XCTAssertEqual(event.assignment.role, .observer)
        XCTAssertEqual(event.cafeReference, "Executed by Your Mac")
        XCTAssertNil(visit.discussion(for: event))
        XCTAssertNil(source.index.discussion(containing: event, current: source.access()?.current))
    }

    func testReviewKeepsTheAssignedAppearancesAndFeetInsideEveryFrame() throws {
        let floor = try XCTUnwrap(CafeFloor(folder: Bundle(for: Self.self).resourceURL))
        let chain = Array(try start().suffix(3))
        XCTAssertEqual(chain.map { floor.appearance(device: $0.key.deviceID, agent: $0.assignment.agentID) },
                       ["shiba", "charcoal", "charcoal"])
        for step in CafeFloor.ReviewStep.allCases {
            let motion = try XCTUnwrap(floor.reviewMotion(step))
            XCTAssertEqual(motion.duration, step == .request ? 1.22 : 1.55)
            XCTAssertEqual(motion.frames, step == .request ? 32 : 8)
            for tick in 0...motion.frames {
                let (left, right) = motion.poses(at: tick)
                XCTAssertEqual(left.action, step == .request ? "carry" : step == .read ? "sit" : "listen")
                XCTAssertEqual(right.action, step == .read ? "listen" : "sit")
                XCTAssertEqual(left.x, 65 + 2.56 * Double(step == .request ? tick : 32), accuracy: 0.001)
                XCTAssertLessThan(left.rect.maxX, right.rect.minX)
                XCTAssertFalse(left.mirrored)
                XCTAssertTrue(right.mirrored)
                for pet in [left, right] {
                    XCTAssertEqual(pet.frame, pet.action == "sit" ? 0 : tick % (pet.action == "carry" ? 16 : 8))
                    XCTAssertEqual(pet.rect.minY + 302 * 128 / 400, pet.y, accuracy: 0.001)
                    for width in [320.0, 360, 375, 390, 414, 430, 812] {
                        let span = min(width - 36, 390)
                        let scale = span / CafeFloor.ReviewMotion.width
                        XCTAssertGreaterThanOrEqual(pet.rect.minX * scale, 0)
                        XCTAssertLessThanOrEqual(pet.rect.maxX * scale, span)
                        XCTAssertGreaterThan((pet.rect.minY - 52) * scale, 0)
                        XCTAssertLessThan(pet.rect.maxY * scale, span * 600 / 615)
                    }
                }
            }
        }
    }
}

@MainActor private final class DiscussionFeed: CafeSource {
    typealias Index = CottageEvidenceIndex
    let index = Index()
    var key = Index.Key(deviceID: "mac-a", stream: .cache)
    var changed: (() -> Void)?
    var registration = UUID(), publication = UUID(), consent = UUID(), roster = UUID()
    var grant = UUID(), pair = UUID(), connection: UUID? = UUID()
    let setup = UUID(), second = UUID()
    var allowed = true, frame: UInt64 = 0, tick: Int64 = 65
    var until = ContinuousClock.now + .seconds(300)
    var assignment = "assignment-52"
    var narrowed = false
    var target: CafeRoute?
    var pending: ((Data?) -> Void)?

    func reset() {
        registration = UUID()
        connection = UUID()
        allowed = true
        tick = 65
        until = .now + .seconds(300)
        assignment = "assignment-52"
    }

    func access() -> CafeAccess? {
        guard allowed else { return nil }
        let document = key.stream == .document
        var members: Set<Index.Assignment> = document
            ? [.init(agentID: "actor-31", assignmentID: "assignment-71", role: .executor),
               .init(agentID: "actor-32", assignmentID: "assignment-72", role: .observer)]
            : [.init(agentID: "actor-11", assignmentID: "assignment-51", role: .researcher),
               .init(agentID: "actor-12", assignmentID: assignment, role: .reviewer)]
        if narrowed { members = members.filter { $0.role == .researcher } }
        let consultation = CacheWorkView.Pair(researcher: "actor-11", reviewer: "actor-12", permission: pair)
        let cases: [String: Index.Source] = document
            ? ["case-17": .init(publication: publication, revision: 2, assignments: members)]
            : ["case-21": .init(publication: publication, revision: 2, assignments: members,
                               consultations: narrowed ? [] : [consultation]),
               "case-22": .init(publication: second, revision: 1, assignments: members)]
        let channel = DocumentReadbackView.Scope(source: key.deviceID, reader: "phone", registration: registration,
                                                  roster: roster, consent: consent, since: 9,
                                                  actors: Set(members.map(\.agentID)), cases: Set(cases.keys))
        let scope = Index.Scope(channel: channel, feed: document ? .document : .cache(setup: setup, grant: grant),
                                sources: cases, expires: 300)
        return CafeAccess(current: .init(scope: scope, connection: connection, now: tick), until: until)
    }

    func route(for evidence: Index.Evidence) -> CafeRoute? { target }
    func nextFrame() -> UInt64 { frame += 1; return frame }
    func request(_ request: Index.Request, completion: @escaping (Data?) -> Void) {
        XCTAssertNil(request.afterSeq)
        pending = completion
    }
}
