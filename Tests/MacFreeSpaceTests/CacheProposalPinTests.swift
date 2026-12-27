import Foundation
@testable import MacLoungeKit
import XCTest
@testable import MacFreeSpace

/// The Mac keeps its own copy of an offer's saved number and time before the iPhone can see the card, so a later
/// task can pin them. Synthetic SwiftPM markers on disk; nothing moves.
final class CacheProposalPinTests: XCTestCase {
    private final class Pins: @unchecked Sendable {
        var made: [PhoneCacheDesk.Proposal] = []
        var shownWhenPinned: [Bool] = []
    }

    private func fixture() throws -> (URL, PhoneCacheDesk.Live) {
        let tmp = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let base = try XCTUnwrap(BuildCaches.realRoot(URL(fileURLWithPath: tmp)))
        let root = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let home = root.appendingPathComponent(".build")
        let config = home.appendingPathComponent("fixture/debug")
        let folder = config.appendingPathComponent("item.build")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("part"))
        try Data("{}".utf8).write(to: home.appendingPathComponent("workspace-state.json"))
        try Data("{}".utf8).write(to: config.appendingPathComponent("description.json"))
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (root, PhoneCacheDesk.Live(registration: "P", folders: ["demo": root.path]))
    }

    private func desk(_ root: URL, pins: Pins,
                      team: (@Sendable (UUID) -> CacheTeamNote?)? = nil) -> (PhoneCacheDesk, CacheLedger) {
        let ledger = CacheLedger(url: root.appendingPathComponent("record.json"))
        let now = Date(timeIntervalSince1970: 4_102_444_800)
        var tools = PhoneCacheDesk.Tools(now: { now }, activity: .init(openFiles: { _ in false },
            working: { _ in false }, reproducible: { _ in true }), ledger: ledger,
            spent: SpentApprovals(url: root.appendingPathComponent("spent.json")), free: { _ in 98 },
            mover: { _ in XCTFail("nothing moves here"); throw ResultCleanup.Held.changed },
            confirm: { $0.path == root.path })
        tools.team = team
        var made: PhoneCacheDesk?
        tools.proposed = { proposal in
            pins.made.append(proposal)
            pins.shownWhenPinned.append(made?.cacheOffer != nil)
        }
        let desk = PhoneCacheDesk(tools: tools, eligible: { _ in true })
        made = desk
        return (desk, ledger)
    }

    func testTheSavedNumberIsPinnedBeforeTheCardCanBeShown() throws {
        let (root, live) = try fixture()
        let pins = Pins()
        let (desk, ledger) = desk(root, pins: pins)
        desk.update(live)
        desk.searchIfNeeded()
        desk.settle()

        let card = try XCTUnwrap(desk.cacheOffer)
        let pin = try XCTUnwrap(pins.made.first)
        XCTAssertEqual(pins.made.count, 1)
        XCTAssertEqual(pins.shownWhenPinned, [false], "the card was visible before the Mac kept its copy")
        XCTAssertEqual(pin.offer, card.id)
        XCTAssertEqual(pin.target, card.target)
        XCTAssertEqual(pin.scope.registration, "P")
        XCTAssertEqual(pin.scope.root.standardizedFileURL.lastPathComponent, root.lastPathComponent)
        XCTAssertEqual(pin.stamp.sequence, try ledger.read().hostSequence)
        XCTAssertEqual(pin.stamp.at, Date(timeIntervalSince1970: 4_102_444_800))
    }

    func testTheAgentsNoteIsAddedOnlyToAFinishedResult() throws {
        let (root, live) = try fixture()
        let note = CacheTeamNote(parts: [.init(agent: "viewer", role: .researcher)], reading: nil, owner: nil, advisor: nil)
        let asked = Pins()
        let (desk, _) = desk(root, pins: Pins(), team: { _ in
            asked.shownWhenPinned.append(true)
            return note
        })
        desk.update(live)
        desk.searchIfNeeded()
        desk.settle()
        let card = try XCTUnwrap(desk.cacheOffer)
        XCTAssertNil(desk.cacheOutcome)
        desk.receive(CacheAnswer(offer: card.id, target: card.target, revision: card.revision, approve: false),
                     registration: "P")
        desk.settle()
        let kept = try XCTUnwrap(desk.cacheOutcome)
        XCTAssertEqual(kept.state, .kept)
        XCTAssertEqual(kept.team, note, "the person's answer and the agents' part sit side by side")
        desk.update(nil)
        XCTAssertNil(desk.cacheOutcome, "nothing is shown once sharing stops")
        XCTAssertEqual(asked.shownWhenPinned.count, 1)
    }

    func testOnlyTheBoundOfferCanReceiveTheCloseOrTheExplanation() async throws {
        let (root, _) = try fixture()
        let pins = Pins()
        let (desk, _) = desk(root, pins: pins)
        let live = PhoneCacheDesk.Live(registration: "P", folders: .init(
            registration: "P", paths: ["demo": root.path], bindings: ["demo": "A"]))
        desk.update(live)
        desk.searchIfNeeded()
        desk.settle()
        let offer = try XCTUnwrap(pins.made.first)
        let key = try XCTUnwrap(CacheTeamLink.Key(offer))
        let json = String(decoding: try JSONEncoder().encode(key), as: UTF8.self)
        XCTAssertFalse(json.contains(root.path))
        let row = CacheMoveBridge.PlanRow(closeID: UUID(), offer: offer.offer, index: 0, selection: key.selection)
        let note = CacheTeamNote(parts: [], reading: nil, owner: nil, advisor: nil)
        let link = CacheTeamLink { action, sent, reply in
            XCTAssertEqual(sent, key)
            switch action {
            case "proposed": reply(.init(ready: true, row: nil, note: nil))
            case "closedRow": reply(.init(ready: nil, row: row, note: nil))
            case "team": reply(.init(ready: nil, row: nil, note: note))
            default: XCTFail("Unexpected action")
            }
        }
        var tools = PhoneCacheDesk.Tools()
        link.attach(to: &tools)
        let close = try XCTUnwrap(tools.closedRow)
        XCTAssertNil(close(offer.offer, offer.scope, offer.target, offer.cache))
        tools.proposed?(offer)
        XCTAssertEqual(close(offer.offer, offer.scope, offer.target, offer.cache), row)
        XCTAssertNil(close(offer.offer, offer.scope, "changed", offer.cache))
        let replaced = PhoneCacheDesk.Live(registration: "P", folders: .init(
            registration: "P", paths: ["demo": root.path], bindings: ["demo": "B"]))
        XCTAssertNil(close(offer.offer, try XCTUnwrap(replaced.scope(root)), offer.target, offer.cache))
        XCTAssertNil(link.note(offer.offer))
        await link.refresh()
        XCTAssertEqual(link.note(offer.offer), note)
        XCTAssertNil(link.note(offer.offer))
        await link.refresh()
        link.reset()
        XCTAssertNil(link.note(offer.offer))
        XCTAssertNil(close(offer.offer, offer.scope, offer.target, offer.cache))
    }

    func testNoSavedNumberMeansNoPinButTheOfferStillShows() throws {
        let (root, live) = try fixture()
        // A counter the Mac cannot continue: the proposal's number stays unknown, never filled in later.
        try Data(#"{"version":1,"cleaned":[],"hostSequence":0}"#.utf8)
            .write(to: root.appendingPathComponent("record.json"))
        let pins = Pins()
        let (desk, ledger) = desk(root, pins: pins)
        desk.update(live)
        desk.searchIfNeeded()
        desk.settle()

        XCTAssertNotNil(desk.cacheOffer, "C5 must not hold back the C4 offer")
        XCTAssertTrue(pins.made.isEmpty)
        XCTAssertEqual(try ledger.read().hostSequence, 0)
    }
}
