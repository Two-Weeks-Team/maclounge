import Foundation
import XCTest
@testable import MacLoungeKit

final class LoungeLayoutTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LoungeLayoutTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String) -> DurableFile { DurableFile(url: folder.appendingPathComponent(name)) }
    /// A file that can never be written, like a full or read-only disk.
    private let unwritable = DurableFile(url: URL(fileURLWithPath: "/dev/null/Lounge.json"))

    func testMovingOntoATakenSpotSwapsTheTwoItems() {
        var layout = LoungeLayout.standard()
        XCTAssertEqual(layout.items, [.cushion, .box, .toy])
        layout.move(.box, to: .left)
        XCTAssertEqual(layout.items, [.box, .cushion, .toy])
        XCTAssertEqual(layout.spot(of: .cushion), .middle)
        layout.move(.toy, to: .right)
        XCTAssertEqual(layout.items, [.box, .cushion, .toy])
        XCTAssertNil(LoungeLayout(theme: .sage, items: [.box, .box, .toy]))
        XCTAssertNil(LoungeLayout(theme: .sage, items: [.box, .toy]))
    }

    func testALayoutThatDoesNotPlaceEveryItemOnceIsNotDecoded() throws {
        let valid = try JSONEncoder().encode(LoungeLayout(theme: .sage, items: [.toy, .cushion, .box]))
        XCTAssertEqual(try JSONDecoder().decode(LoungeLayout.self, from: valid).items, [.toy, .cushion, .box])
        for json in [#"{"theme":"sage","items":["toy","toy","box"]}"#, #"{"theme":"sage","items":["toy","cushion"]}"#,
                     #"{"theme":"velvet","items":["toy","cushion","box"]}"#,
                     #"{"theme":"sage","items":["toy","cushion","lamp"]}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(LoungeLayout.self, from: Data(json.utf8)), json)
        }
    }

    func testMacSavesNumberedRoomsThatSurviveARelaunch() throws {
        var mac = MacLoungeKeeper(file: file("Mac.json"))
        XCTAssertNil(mac.room)
        XCTAssertEqual(mac.sync(registration: "a"), .none)
        var layout = LoungeLayout.standard(theme: .sage)
        XCTAssertEqual(try mac.save(layout).revision, 1)
        layout.move(.box, to: .left)
        XCTAssertEqual(try mac.save(layout).revision, 2)
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 2))

        let relaunched = MacLoungeKeeper(file: file("Mac.json"))
        XCTAssertEqual(relaunched.room, LoungeRoom(revision: 2, layout: layout))
        XCTAssertEqual(relaunched.sync(registration: "a"), .waitingForPhone(revision: 2))
    }

    func testAppliedOnPhoneOnlyOnceThePhoneConfirmsTheLatestSave() throws {
        var mac = MacLoungeKeeper(file: file("Mac.json"))
        let first = try mac.save(.standard())
        XCTAssertTrue(mac.receive(LoungeAcknowledgement(applied: first.revision), registration: "a"))
        XCTAssertEqual(mac.sync(registration: "a"), .appliedOnPhone(revision: 1))
        var moved = LoungeLayout.standard()
        moved.move(.box, to: .left)
        try mac.save(moved)
        // A reply still confirming the earlier room does not mark the new one as applied.
        mac.receive(LoungeAcknowledgement(applied: 1), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 2))
        // An earlier app sends no acknowledgement at all, and the room keeps waiting.
        XCTAssertFalse(mac.receive(nil, registration: "a"))
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 2))
        mac.receive(LoungeAcknowledgement(applied: 2), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .appliedOnPhone(revision: 2))
        // A new registration does not reuse the earlier phone's confirmation, even before its phone replies.
        XCTAssertEqual(mac.sync(registration: "b"), .waitingForPhone(revision: 2))
        // An earlier app on the new registration sends nothing, and the room keeps waiting.
        mac.receive(nil, registration: "b")
        XCTAssertEqual(mac.sync(registration: "b"), .waitingForPhone(revision: 2))
        mac.receive(LoungeAcknowledgement(applied: 0), registration: "b")
        XCTAssertEqual(mac.sync(registration: "b"), .waitingForPhone(revision: 2))
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 2))
        XCTAssertEqual(mac.room?.layout, moved, "The Mac keeps its own room across registrations.")
    }

    func testAFailedSaveKeepsTheEarlierRoomAndItsState() throws {
        var mac = MacLoungeKeeper(file: unwritable)
        XCTAssertThrowsError(try mac.save(.standard(theme: .sage)))
        XCTAssertNil(mac.room)
        XCTAssertEqual(mac.sync(registration: "a"), .none)
    }

    func testTheMacAdoptsThePhonesEarlierThemeOnlyWithoutARoomOfItsOwn() throws {
        var mac = MacLoungeKeeper(file: file("Mac.json"))
        mac.receive(LoungeAcknowledgement(applied: 0, candidate: .standard(theme: .sage)), registration: "a")
        XCTAssertEqual(mac.room, LoungeRoom(revision: 1, layout: .standard(theme: .sage)))
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 1))
        XCTAssertEqual(MacLoungeKeeper(file: file("Mac.json")).room?.layout.theme, .sage)

        var own = MacLoungeKeeper(file: file("Own.json"))
        var layout = LoungeLayout.standard(theme: .terracotta)
        layout.move(.toy, to: .left)
        try own.save(layout)
        own.receive(LoungeAcknowledgement(applied: 0, candidate: .standard(theme: .sage)), registration: "a")
        XCTAssertEqual(own.room?.layout, layout)
    }

    func testAMacThatLostItsRoomContinuesAfterThePhonesRevision() throws {
        var mac = MacLoungeKeeper(file: file("Mac.json"))
        var shown = LoungeLayout.standard(theme: .sage)
        shown.move(.box, to: .right)
        mac.receive(LoungeAcknowledgement(applied: 7, candidate: shown), registration: "a")
        XCTAssertEqual(mac.room, LoungeRoom(revision: 7, layout: shown))
        XCTAssertEqual(mac.sync(registration: "a"), .appliedOnPhone(revision: 7))
        XCTAssertEqual(try mac.save(.standard()).revision, 8)
    }

    func testThePhoneAppliesOnlyNewerRoomsAndKeepsThemForItsRegistration() throws {
        var phone = PhoneLoungeKeeper(file: file("Phone.json"))
        let second = LoungeRoom(revision: 2, layout: LoungeLayout(theme: .sage, items: [.box, .toy, .cushion])!)
        XCTAssertEqual(phone.receive(second, registration: "a"), second)
        // A delayed earlier room and the same room again change nothing.
        XCTAssertNil(phone.receive(LoungeRoom(revision: 1, layout: .standard()), registration: "a"))
        XCTAssertNil(phone.receive(second, registration: "a"))
        XCTAssertEqual(phone.acknowledgement(registration: "a", offered: true, earlierTheme: nil),
                       LoungeAcknowledgement(applied: 2))

        let relaunched = PhoneLoungeKeeper(file: file("Phone.json"))
        XCTAssertEqual(relaunched.room(for: "a"), second)
        XCTAssertEqual(relaunched.layout(for: "a", earlierTheme: .terracotta), second.layout)
        // Another registration does not see this Mac's room.
        XCTAssertNil(relaunched.room(for: "b"))
        XCTAssertEqual(relaunched.layout(for: "b", earlierTheme: nil), .standard())
        XCTAssertEqual(relaunched.acknowledgement(registration: "b", offered: true, earlierTheme: nil),
                       LoungeAcknowledgement(applied: 0))
    }

    func testAPhoneThatCannotSaveTheRoomDoesNotConfirmIt() {
        var phone = PhoneLoungeKeeper(file: unwritable)
        XCTAssertNil(phone.receive(LoungeRoom(revision: 1, layout: .standard(theme: .sage)), registration: "a"))
        XCTAssertEqual(phone.acknowledgement(registration: "a", offered: true, earlierTheme: nil).applied, 0)
        XCTAssertEqual(phone.layout(for: "a", earlierTheme: .terracotta), .standard(theme: .terracotta))
    }

    func testThePhoneOffersItsRoomOnlyWhenTheMacHasNone() throws {
        var phone = PhoneLoungeKeeper(file: file("Phone.json"))
        XCTAssertEqual(phone.acknowledgement(registration: "a", offered: false, earlierTheme: .sage),
                       LoungeAcknowledgement(applied: 0, candidate: .standard(theme: .sage)))
        XCTAssertEqual(phone.acknowledgement(registration: "a", offered: false, earlierTheme: nil),
                       LoungeAcknowledgement(applied: 0))
        XCTAssertEqual(phone.acknowledgement(registration: "a", offered: true, earlierTheme: .sage),
                       LoungeAcknowledgement(applied: 0))
        let room = LoungeRoom(revision: 3, layout: .standard(theme: .terracotta))
        phone.receive(room, registration: "a")
        XCTAssertEqual(phone.acknowledgement(registration: "a", offered: false, earlierTheme: .sage),
                       LoungeAcknowledgement(applied: 3, candidate: room.layout))
        XCTAssertTrue(phone.forget())
        XCTAssertNil(PhoneLoungeKeeper(file: file("Phone.json")).room(for: "a"))
    }

    func testOnlyTheLastOfQuickSavesIsAppliedAndConfirmed() throws {
        var mac = MacLoungeKeeper(file: file("Mac.json"))
        var phone = PhoneLoungeKeeper(file: file("Phone.json"))
        var layout = LoungeLayout.standard()
        // Three saves while the connection is down: the next poll carries only the latest room.
        for item in [LoungeItem.box, .toy, .cushion] {
            layout.move(item, to: .middle)
            try mac.save(layout)
        }
        XCTAssertEqual(mac.room?.revision, 3)
        let applied = phone.receive(mac.room, registration: "a")
        XCTAssertEqual(applied?.layout, layout)
        mac.receive(phone.acknowledgement(registration: "a", offered: true, earlierTheme: nil), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .appliedOnPhone(revision: 3))
    }

    func testOnlyTheExactRevisionFromTheSameRegistrationIsApplied() throws {
        var mac = MacLoungeKeeper(file: file("Mac.json"))
        try mac.save(.standard())
        // A higher revision from a phone that kept a room this Mac no longer has is not this room.
        mac.receive(LoungeAcknowledgement(applied: 5), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 1))
        // It only moves the next save past it.
        XCTAssertEqual(try mac.save(.standard(theme: .sage)).revision, 6)
        mac.receive(LoungeAcknowledgement(applied: 6), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .appliedOnPhone(revision: 6))
        XCTAssertEqual(mac.sync(registration: nil), .waitingForPhone(revision: 6))
        // Removing the Mac forgets the confirmation, also after a relaunch.
        mac.forgetPhone()
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 6))
        XCTAssertEqual(MacLoungeKeeper(file: file("Mac.json")).sync(registration: "a"), .waitingForPhone(revision: 6))
        XCTAssertEqual(MacLoungeKeeper(file: file("Mac.json")).room?.layout.theme, .sage)
    }

    func testOutOfRangeRevisionsAreIgnoredAndTheLastOneCannotOverflow() throws {
        var mac = MacLoungeKeeper(file: file("Mac.json"))
        try mac.save(.standard())
        XCTAssertFalse(mac.receive(LoungeAcknowledgement(applied: -3), registration: "a"))
        XCTAssertFalse(mac.receive(LoungeAcknowledgement(applied: .max), registration: "a"))
        XCTAssertEqual(try mac.save(.standard()).revision, 2)
        for json in [#"{"applied":-1}"#, #"{"applied":9223372036854775807}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(LoungeAcknowledgement.self, from: Data(json.utf8)), json)
        }
        let layout = #"{"theme":"sage","items":["toy","box","cushion"]}"#
        for revision in ["0", "-2", "9223372036854775807"] {
            let json = #"{"revision":"# + revision + #","layout":"# + layout + "}"
            XCTAssertThrowsError(try JSONDecoder().decode(LoungeRoom.self, from: Data(json.utf8)), json)
        }
        // The last allowed revision is reachable, and the save after it fails instead of trapping.
        let last = LoungeRoom.revisions.upperBound
        var full = MacLoungeKeeper(file: file("Full.json"))
        full.receive(LoungeAcknowledgement(applied: last - 1, candidate: .standard()), registration: "a")
        XCTAssertEqual(try full.save(.standard(theme: .sage)).revision, last)
        XCTAssertThrowsError(try full.save(.standard()))
        XCTAssertEqual(full.room?.revision, last)
    }
}
