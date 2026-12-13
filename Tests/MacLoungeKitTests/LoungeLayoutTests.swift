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

    func testStorageDeliveryDefersRoomWriteButRepeatedLookupsDoNot() throws {
        let disk = file("Phone.json")
        var phone = PhoneLoungeKeeper(file: disk)
        let first = LoungeRoom(revision: 1, layout: .standard())
        let next = LoungeRoom(revision: 2, layout: .standard(theme: .sage))
        XCTAssertEqual(phone.receive(first, registration: "a"), first)
        let before = try disk.read()
        let move = StorageRequest(kind: .move(file: "a", destination: "d"))
        let delivery = PhoneStorage(request: move, acknowledged: nil)
        XCTAssertNil(phone.receive(next, registration: "a", deliveringStorage: delivery))
        XCTAssertEqual(try disk.read(), before)
        XCTAssertEqual(phone.acknowledgement(registration: "a", offered: true, earlierTheme: nil).applied, 1)
        let lookup = PhoneStorage(request: nil, acknowledged: nil, lookup: move.id)
        XCTAssertEqual(phone.receive(next, registration: "a", deliveringStorage: lookup), next)
        XCTAssertEqual(PhoneLoungeKeeper(file: disk).room(for: "a"), next)
    }

    func testPartialCleanupClearsTheWarningWhenTheLastFileIsReplaced() throws {
        let suite = "LoungeCleanupTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let disk = file("Phone.json")
        let backup = file("Phone.json.damaged")
        let manager = FileManager.default
        for target in [disk, backup] {
            try target.write(Data("previous".utf8))
            try manager.setAttributes([.immutable: true], ofItemAtPath: target.url.path)
        }
        defer {
            for target in [disk, backup] {
                try? manager.setAttributes([.immutable: false], ofItemAtPath: target.url.path)
            }
        }
        var phone = PhoneLoungeKeeper(file: disk, cleanupDefaults: { UserDefaults(suiteName: suite) })
        phone.retryCleanup(paired: false)
        XCTAssertTrue(phone.cleanupPending)
        try manager.setAttributes([.immutable: false], ofItemAtPath: backup.url.path)
        phone.retryCleanup(paired: false)
        XCTAssertNil(try backup.read())
        XCTAssertTrue(phone.cleanupPending)
        try manager.setAttributes([.immutable: false], ofItemAtPath: disk.url.path)
        let next = LoungeRoom(revision: 1, layout: .standard(theme: .sage))
        XCTAssertEqual(phone.receive(next, registration: "new"), next)
        XCTAssertFalse(phone.cleanupPending)
        XCTAssertNil(try backup.read())
    }

    func testFreshRoomRetiresOnlyItsOwnCleanupAndCanLaterBeRecovered() throws {
        let suite = "LoungeCleanupTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let roomKey = "MacLounge.forgottenRoom"
        let backupKey = "MacLounge.forgottenRoomBackup"
        let container = file("Unavailable")
        try container.write(Data("blocked".utf8))
        let disk = DurableFile(url: container.url.appendingPathComponent("Phone.json"))
        let backup = DurableFile(url: disk.url.appendingPathExtension("damaged"))
        var phone = PhoneLoungeKeeper(file: disk, cleanupDefaults: { UserDefaults(suiteName: suite) })
        let token = try XCTUnwrap(phone.cleanupIdentity(for: .room))
        phone.retryCleanup(paired: false)
        XCTAssertTrue(phone.cleanupPending)
        phone.retryCleanup(paired: true)
        let room = LoungeRoom(revision: 1, layout: .standard())
        XCTAssertNil(phone.receive(room, registration: "new"))
        XCTAssertEqual(defaults.string(forKey: roomKey), token)
        try container.remove()
        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: false)
        XCTAssertEqual(phone.receive(room, registration: "new"), room)
        XCTAssertNil(defaults.string(forKey: roomKey))
        XCTAssertEqual(defaults.string(forKey: backupKey), token)
        XCTAssertTrue(phone.cleanupPending)

        let damaged = Data("damaged after new save".utf8)
        try disk.write(damaged)
        phone = PhoneLoungeKeeper(file: disk, cleanupDefaults: { UserDefaults(suiteName: suite) })
        phone.retryCleanup(paired: true)
        XCTAssertEqual(phone.receive(room, registration: "new"), room)
        XCTAssertEqual(try backup.read(), damaged)
        XCTAssertNil(defaults.string(forKey: backupKey))
        XCTAssertFalse(phone.cleanupPending)
    }

    func testPendingRemovalCannotRecreateDamagedRoomInNextRegistration() throws {
        let disk = file("Phone.json")
        let backup = file("Phone.json.damaged")
        try disk.write(Data("old damaged room".utf8))
        var phone = PhoneLoungeKeeper(file: disk)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: disk.url.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: disk.url.path) }
        let token = try XCTUnwrap(phone.cleanupIdentity(for: .room))
        XCTAssertFalse(phone.forget())
        phone = PhoneLoungeKeeper(file: disk)
        XCTAssertFalse(phone.removeForgotten(.room, matching: token))
        let next = LoungeRoom(revision: 1, layout: .standard(theme: .sage))
        XCTAssertNil(phone.receive(next, registration: "new"))
        XCTAssertNil(try backup.read())
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: disk.url.path)
        XCTAssertTrue(phone.removeForgotten(.room, matching: token))
        XCTAssertEqual(phone.receive(next, registration: "new"), next)
        XCTAssertNil(try backup.read())
    }

    func testInaccessibleRoomLeavesAnUnverifiedRetryThatCannotDeleteAReplacement() throws {
        let container = file("Unavailable")
        try container.write(Data("blocked".utf8))
        let disk = DurableFile(url: container.url.appendingPathComponent("Phone.json"))
        var phone = PhoneLoungeKeeper(file: disk)
        let token = try XCTUnwrap(phone.cleanupIdentity(for: .room))
        XCTAssertFalse(phone.removeForgotten(.room, matching: token))
        try container.remove()
        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: false)
        let next = LoungeRoom(revision: 1, layout: .standard())
        var replacement = PhoneLoungeKeeper(file: disk)
        XCTAssertEqual(replacement.receive(next, registration: "new"), next)
        XCTAssertFalse(replacement.removeForgotten(.room, matching: token))
        XCTAssertEqual(PhoneLoungeKeeper(file: disk).room(for: "new"), next)
        try disk.remove()
        XCTAssertTrue(replacement.removeForgotten(.room, matching: token))
        XCTAssertNil(replacement.cleanupIdentity(for: .room))
    }

    func testCleanupAfterPairingCannotDeleteAReplacementRoom() throws {
        let disk = file("Phone.json")
        let old = LoungeRoom(revision: 7, layout: .standard())
        let new = LoungeRoom(revision: 1, layout: .standard(theme: .sage))
        var phone = PhoneLoungeKeeper(file: disk)
        for replace in [false, true] {
            XCTAssertEqual(phone.receive(old, registration: "old"), old)
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: disk.url.path)
            defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: disk.url.path) }
            let token = try XCTUnwrap(phone.cleanupIdentity(for: .room))
            XCTAssertFalse(phone.forget())
            phone = PhoneLoungeKeeper(file: disk)
            XCTAssertFalse(phone.removeForgotten(.room, matching: token))
            try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: disk.url.path)
            if replace { XCTAssertEqual(phone.receive(new, registration: "new"), new) }
            XCTAssertTrue(phone.removeForgotten(.room, matching: token))
            XCTAssertTrue(phone.removeForgotten(.room, matching: token))
            XCTAssertNil(phone.room(for: "old"))
            XCTAssertEqual(PhoneLoungeKeeper(file: disk).room(for: "new"), replace ? new : nil)
            if !replace { XCTAssertNil(try disk.read()) }
        }
    }

    func testOneShotActionDefersRoomIOAndConfirmsOnlyTheLastDurableRevision() throws {
        let disk = file("Phone.json")
        var phone = PhoneLoungeKeeper(file: disk)
        let first = LoungeRoom(revision: 1, layout: .standard())
        let next = LoungeRoom(revision: 2, layout: .standard(theme: .sage))
        XCTAssertEqual(phone.receive(first, registration: "a"), first)
        let before = try disk.read()
        XCTAssertNil(phone.receive(next, registration: "a", deliveringAction: true))
        XCTAssertEqual(try disk.read(), before)
        XCTAssertEqual(phone.acknowledgement(registration: "a", offered: true, earlierTheme: nil).applied, 1)
        XCTAssertEqual(phone.receive(next, registration: "a"), next)
        XCTAssertEqual(PhoneLoungeKeeper(file: disk).room(for: "a"), next)
    }

    func testThePhoneAppliesOnlyNewerRoomsAndKeepsThemForItsRegistration() throws {
        var phone = PhoneLoungeKeeper(file: file("Phone.json"))
        let second = LoungeRoom(revision: 2, layout: LoungeLayout(theme: .sage, items: [.box, .toy, .cushion])!)
        XCTAssertEqual(phone.receive(second, registration: "a"), second)
        // A delayed earlier room and the same room again change nothing.
        XCTAssertNil(phone.receive(LoungeRoom(revision: 1, layout: .standard()), registration: "a"))
        XCTAssertNil(phone.receive(second, registration: "a"))
        XCTAssertEqual(phone.acknowledgement(registration: "a", offered: true, earlierTheme: nil),
                       LoungeAcknowledgement(applied: 2, layout: second.layout))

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
                       LoungeAcknowledgement(applied: 3, candidate: room.layout, layout: room.layout))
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
        // A higher revision from a phone that kept a room this Mac no longer has is not this room: the Mac offers
        // its own room again after it.
        mac.receive(LoungeAcknowledgement(applied: 5), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 6))
        XCTAssertEqual(mac.room?.layout, .standard())
        XCTAssertEqual(try mac.save(.standard(theme: .sage)).revision, 7)
        mac.receive(LoungeAcknowledgement(applied: 6), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 7))
        mac.receive(LoungeAcknowledgement(applied: 7), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .appliedOnPhone(revision: 7))
        XCTAssertEqual(try mac.save(.standard(theme: .sage)).revision, 8)
        // A confirmation from an app that does not send the room it applied still counts by its revision.
        mac.receive(LoungeAcknowledgement(applied: 8), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .appliedOnPhone(revision: 8))
        XCTAssertEqual(mac.sync(registration: nil), .waitingForPhone(revision: 8))
        // Removing the Mac forgets the confirmation, also after a relaunch.
        mac.forgetPhone()
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 8))
        XCTAssertEqual(MacLoungeKeeper(file: file("Mac.json")).sync(registration: "a"), .waitingForPhone(revision: 8))
        XCTAssertEqual(MacLoungeKeeper(file: file("Mac.json")).room?.layout.theme, .sage)
    }

    func testAnAuthenticatedReplyWithoutRoomSupportClearsEarlierConfirmation() throws {
        let disk = file("Mac.json")
        var mac = MacLoungeKeeper(file: disk)
        try mac.save(.standard())
        XCTAssertTrue(mac.receive(LoungeAcknowledgement(applied: 1), registration: "a"))
        XCTAssertTrue(mac.receive(nil, registration: "a"))
        XCTAssertFalse(mac.receive(nil, registration: "a"))
        XCTAssertEqual(MacLoungeKeeper(file: disk).sync(registration: "a"), .waitingForPhone(revision: 1))
        XCTAssertEqual(try mac.save(.standard()).revision, 2)
    }

    func testAnEmptyRoomIsPreservedUntilTheUserSaves() throws {
        let disk = file("Mac.json")
        try disk.write(Data())
        var mac = MacLoungeKeeper(file: disk)
        XCTAssertEqual(mac.problem, .unreadable)
        mac.receive(LoungeAcknowledgement(applied: 4, candidate: .standard()), registration: "a")
        XCTAssertNil(mac.room)
        XCTAssertEqual(try disk.read(), Data())
        XCTAssertEqual(try mac.save(.standard()).revision, 5)
    }

    func testLostConfirmationIsRetriedWhenStorageRecovers() throws {
        let disk = file("Mac.json")
        var mac = MacLoungeKeeper(file: disk)
        try mac.save(.standard())
        mac.receive(LoungeAcknowledgement(applied: 1), registration: "a")
        let old = try XCTUnwrap(disk.read())
        try disk.remove()
        try FileManager.default.createDirectory(at: disk.url, withIntermediateDirectories: false)
        XCTAssertTrue(mac.receive(nil, registration: "a"))
        XCTAssertTrue(mac.needsWrite)
        try FileManager.default.removeItem(at: disk.url)
        try disk.write(old)
        // Relaunch before the retry. An old file cannot prove that a confirmation is still current.
        var relaunched = MacLoungeKeeper(file: disk)
        XCTAssertEqual(relaunched.room, mac.room)
        XCTAssertEqual(relaunched.sync(registration: "a"), .waitingForPhone(revision: 1))
        XCTAssertTrue(relaunched.receive(LoungeAcknowledgement(applied: 1), registration: "a"))
        XCTAssertEqual(relaunched.sync(registration: "a"), .appliedOnPhone(revision: 1))
        XCTAssertFalse(mac.receive(nil, registration: "a"))
        XCTAssertFalse(mac.needsWrite)
        XCTAssertNotEqual(try disk.read(), old)
        XCTAssertEqual(MacLoungeKeeper(file: disk).sync(registration: "a"), .waitingForPhone(revision: 1))
    }

    func testPhoneRecoversDamagedRoomOnlyWithNewMacRoom() throws {
        let disk = file("Phone.json")
        let damaged = Data("truncated".utf8)
        try disk.write(damaged)
        var phone = PhoneLoungeKeeper(file: disk)
        XCTAssertNil(phone.receive(nil, registration: "a"))
        XCTAssertEqual(try disk.read(), damaged)
        XCTAssertNil(phone.acknowledgement(registration: "a", offered: false, earlierTheme: .sage).candidate)
        let room = LoungeRoom(revision: 12, layout: .standard())
        XCTAssertEqual(phone.receive(room, registration: "a"), room)
        XCTAssertEqual(PhoneLoungeKeeper(file: disk).room(for: "a"), room)
        XCTAssertEqual(try file("Phone.json.damaged").read(), damaged)
        XCTAssertTrue(phone.forget())
        XCTAssertNil(try file("Phone.json.damaged").read())
    }

    func testRecoveryWriteFailureKeepsPhoneArrangementAvailableBeforeNextPoll() throws {
        let disk = file("Mac.json")
        var mac = MacLoungeKeeper(file: disk)
        try FileManager.default.createDirectory(at: disk.url, withIntermediateDirectories: true)
        var layout = LoungeLayout.standard()
        layout.move(.toy, to: .left)
        let answer = LoungeAcknowledgement(applied: 7, candidate: layout, layout: layout)
        XCTAssertTrue(mac.receive(answer, registration: "a"))
        XCTAssertNil(mac.room, "Never send an uncommitted room to the phone.")
        XCTAssertEqual(mac.sync(registration: "a"), .none)
        var retry = mac
        var forgotten = mac
        try FileManager.default.removeItem(at: disk.url)
        var themed = try XCTUnwrap(mac.recoveryDraft?.layout)
        themed.theme = .sage
        XCTAssertEqual(try mac.save(themed).revision, 8)
        XCTAssertEqual(mac.room?.layout.items, layout.items)
        XCTAssertNil(mac.recoveryDraft)
        XCTAssertTrue(retry.receive(answer, registration: "a"))
        XCTAssertNil(retry.recoveryDraft)
        XCTAssertEqual(retry.room?.layout, layout)
        forgotten.forgetPhone()
        XCTAssertNil(forgotten.recoveryDraft)
    }

    func testPhoneForgetsBothFilesIndependentlyAndRetriesFailedRemoval() throws {
        for lockedName in ["Phone.json", "Phone.json.damaged"] {
            let disk = file("Phone.json")
            let backup = file("Phone.json.damaged")
            var phone = PhoneLoungeKeeper(file: disk)
            phone.receive(LoungeRoom(revision: 1, layout: .standard()), registration: "a")
            try backup.write(Data("damaged".utf8))
            let locked = file(lockedName)
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.url.path)
            defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.url.path) }
            XCTAssertFalse(phone.forget())
            XCTAssertNil(phone.room(for: "a"))
            XCTAssertNil(try (lockedName == "Phone.json" ? backup : disk).read())
            try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.url.path)
            XCTAssertTrue(phone.forget())
            XCTAssertNil(try locked.read())
        }
    }

    func testRemovalRetryAfterRegistrationOnlyRemovesTheOriginalBackup() throws {
        let disk = file("Phone.json")
        let backup = file("Phone.json.damaged")
        try backup.write(Data("old".utf8))
        var phone = PhoneLoungeKeeper(file: disk)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: backup.url.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: backup.url.path) }
        XCTAssertFalse(phone.forget())
        let token = try XCTUnwrap(phone.cleanupIdentity(for: .backup))
        let room = LoungeRoom(revision: 1, layout: .standard(theme: .sage))
        XCTAssertEqual(phone.receive(room, registration: "new"), room)
        var reopened = PhoneLoungeKeeper(file: disk)
        XCTAssertFalse(reopened.removeForgotten(.backup, matching: token))
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: backup.url.path)
        XCTAssertTrue(reopened.removeForgotten(.backup, matching: token))
        XCTAssertNil(try backup.read())
        try backup.write(Data("new".utf8))
        XCTAssertTrue(reopened.removeForgotten(.backup, matching: token))
        XCTAssertEqual(try backup.read(), Data("new".utf8))
        XCTAssertEqual(PhoneLoungeKeeper(file: disk).room(for: "new"), room)
    }

    func testWithdrawnOfferLetsPhoneShareItsLastSavedLayoutAfterWriteFailure() throws {
        let disk = file("Phone.json")
        var phone = PhoneLoungeKeeper(file: disk)
        let saved = LoungeRoom(revision: 3, layout: .standard(theme: .sage))
        XCTAssertEqual(phone.receive(saved, registration: "a"), saved)
        let moved = file("Saved.json")
        try FileManager.default.moveItem(at: disk.url, to: moved.url)
        try FileManager.default.createDirectory(at: disk.url, withIntermediateDirectories: false)
        XCTAssertNil(phone.receive(LoungeRoom(revision: 4, layout: .standard()), registration: "a"))
        XCTAssertEqual(phone.storageProblem, .unsaved)
        var unchanged = phone
        unchanged.receive(LoungeRoom(revision: 3, layout: .standard()), registration: "a")
        XCTAssertEqual(unchanged.storageProblem, .unsaved)
        unchanged.receive(saved, registration: "a")
        XCTAssertNil(unchanged.storageProblem)
        try FileManager.default.removeItem(at: disk.url)
        try FileManager.default.moveItem(at: moved.url, to: disk.url)

        // A Mac with no room can adopt the last confirmed layout. The failed revision must not escape.
        XCTAssertNil(phone.receive(nil, registration: "a"))
        XCTAssertNil(phone.storageProblem)
        let reply = phone.acknowledgement(registration: "a", offered: false, earlierTheme: .terracotta)
        XCTAssertEqual(reply.applied, saved.revision)
        XCTAssertEqual(reply.candidate, saved.layout)
        XCTAssertEqual(PhoneLoungeKeeper(file: disk).room(for: "a"), saved)
    }

    func testFailedPhoneWriteKeepsPreviousRoomUntilRetrySucceeds() throws {
        let disk = file("Phone.json")
        var phone = PhoneLoungeKeeper(file: disk)
        let previous = LoungeRoom(revision: 1, layout: .standard())
        let next = LoungeRoom(revision: 2, layout: .standard(theme: .sage))
        phone.receive(previous, registration: "a")
        try disk.remove()
        try FileManager.default.createDirectory(at: disk.url, withIntermediateDirectories: false)
        XCTAssertNil(phone.receive(next, registration: "a"))
        XCTAssertTrue(phone.waitingForStorage)
        XCTAssertEqual(phone.acknowledgement(registration: "a", offered: true, earlierTheme: nil).applied, 1)
        try FileManager.default.removeItem(at: disk.url)
        XCTAssertEqual(phone.receive(next, registration: "a"), next)
        XCTAssertFalse(phone.waitingForStorage)
        XCTAssertEqual(PhoneLoungeKeeper(file: disk).room(for: "a"), next)
    }

    func testPhoneRetriesAnUnreadableRoomBeforeAcceptingAnOlderLayout() throws {
        let disk = file("Phone.json")
        var phone = PhoneLoungeKeeper(file: disk)
        let room = LoungeRoom(revision: 7, layout: .standard(theme: .sage))
        phone.receive(room, registration: "a")
        let original = try XCTUnwrap(disk.read())
        try disk.remove()
        try FileManager.default.createDirectory(at: disk.url, withIntermediateDirectories: false)
        var restarted = PhoneLoungeKeeper(file: disk)
        XCTAssertNil(restarted.acknowledgement(registration: "a", offered: false, earlierTheme: .terracotta).candidate)
        try FileManager.default.removeItem(at: disk.url)
        try disk.write(original)
        restarted.receive(LoungeRoom(revision: 1, layout: .standard()), registration: "a")
        XCTAssertEqual(restarted.room(for: "a"), room)
        XCTAssertEqual(try disk.read(), original)
    }

    func testInvalidLayoutIsNotALegacyAcknowledgement() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(LoungeAcknowledgement.self, from: Data(#"{"applied":1}"#.utf8))
        XCTAssertNil(old.layout)
        for layout in ["null", "{}", #"{"theme":"unknown","items":["toy","box","cushion"]}"#] {
            let data = Data((#"{"applied":1,"layout":"# + layout + "}").utf8)
            XCTAssertThrowsError(try decoder.decode(LoungeAcknowledgement.self, from: data))
        }
    }

    func testInvalidStoredRevisionRequiresExplicitReplacement() throws {
        let disk = file("Mac.json")
        for json in [#"{"phoneApplied":0,"highest":9223372036854775807}"#, #"{"phoneApplied":-1,"highest":0}"#] {
            try disk.write(Data(json.utf8))
            var mac = MacLoungeKeeper(file: disk)
            XCTAssertEqual(mac.problem, .unreadable)
            guard mac.problem == .unreadable else { continue }
            XCTAssertEqual(try mac.save(.standard()).revision, 1)
            XCTAssertNil(mac.problem)
        }
    }

    func testIdenticalAcknowledgementRetriesAfterTemporaryWriteFailure() throws {
        let disk = file("Mac.json")
        var mac = MacLoungeKeeper(file: disk)
        try mac.save(.standard())
        try disk.remove()
        try FileManager.default.createDirectory(at: disk.url, withIntermediateDirectories: false)
        let answer = LoungeAcknowledgement(applied: 1, layout: .standard())
        XCTAssertTrue(mac.receive(answer, registration: "a"))
        XCTAssertEqual(mac.sync(registration: "a"), .appliedOnPhone(revision: 1))
        try FileManager.default.removeItem(at: disk.url)
        XCTAssertFalse(mac.receive(answer, registration: "a"))
        let bytes = try XCTUnwrap(disk.read())
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(saved["phoneApplied"] as? Int, 1)
        var relaunched = MacLoungeKeeper(file: disk)
        XCTAssertEqual(relaunched.sync(registration: "a"), .waitingForPhone(revision: 1))
        XCTAssertTrue(relaunched.receive(answer, registration: "a"))
        XCTAssertEqual(relaunched.sync(registration: "a"), .appliedOnPhone(revision: 1))
        XCTAssertFalse(relaunched.receive(answer, registration: "a"))
    }

    func testANewRegistrationCanSaveAfterThePreviousPhoneExhaustedRevisions() throws {
        for adopted in [false, true] {
            let disk = file("Exhausted-\(adopted).json")
            var mac = MacLoungeKeeper(file: disk)
            let layout = LoungeLayout.standard(theme: .sage)
            if !adopted { try mac.save(layout) }
            mac.receive(LoungeAcknowledgement(applied: LoungeRoom.revisions.upperBound,
                                              candidate: adopted ? layout : nil), registration: "a")
            mac.receive(nil, registration: "a")
            XCTAssertThrowsError(try mac.save(.standard()))
            let beforeReplacement = try XCTUnwrap(disk.read())
            var replacement = mac
            replacement.receive(LoungeAcknowledgement(applied: 0), registration: "b")
            XCTAssertEqual(try replacement.save(.standard()).revision, 2)
            try disk.write(beforeReplacement)
            mac.forgetPhone()
            var restarted = MacLoungeKeeper(file: disk)
            XCTAssertEqual(restarted.room?.layout, layout)
            restarted.receive(LoungeAcknowledgement(applied: 0), registration: "b")
            XCTAssertEqual(try restarted.save(.standard()).revision, 2)
        }
    }

    func testLastSaveBeforeFirstReplyBelongsToTheNewPhoneEvenAfterRestart() throws {
        let disk = file("Mac.json")
        let limit = LoungeRoom.revisions.upperBound
        var mac = MacLoungeKeeper(file: disk)
        mac.receive(LoungeAcknowledgement(applied: limit - 1, candidate: .standard()), registration: "a")
        mac.forgetPhone()
        mac.usePhone(registration: "b")
        let last = try mac.save(.standard(theme: .sage))
        XCTAssertEqual(last.revision, limit)
        var phone = PhoneLoungeKeeper(file: file("Phone.json"))
        XCTAssertEqual(phone.receive(last, registration: "b"), last)
        let reply = phone.acknowledgement(registration: "b", offered: true, earlierTheme: nil)
        var restart = MacLoungeKeeper(file: disk)
        restart.usePhone(registration: "b")
        for var keeper in [mac, restart] {
            XCTAssertTrue(keeper.receive(reply, registration: "b"))
            XCTAssertEqual(keeper.room, last)
            XCTAssertEqual(keeper.sync(registration: "b"), .appliedOnPhone(revision: limit))
            XCTAssertThrowsError(try keeper.save(.standard()))
        }
    }

    func testRestoredRoomIsSafeBeforeTheFirstPollAfterRegistrationChanges() throws {
        let disk = file("Mac.json")
        let layout = LoungeLayout.standard(theme: .sage)
        var mac = MacLoungeKeeper(file: disk)
        mac.receive(LoungeAcknowledgement(applied: LoungeRoom.revisions.upperBound,
                                          candidate: layout, layout: layout), registration: "a")
        let old = try XCTUnwrap(disk.read())
        try disk.remove()
        try FileManager.default.createDirectory(at: disk.url, withIntermediateDirectories: false)
        mac.forgetPhone()
        XCTAssertTrue(mac.needsWrite)
        try FileManager.default.removeItem(at: disk.url)
        try disk.write(old)

        // The registration changed in Keychain, but the old room survived the failed atomic replacement.
        var original = MacLoungeKeeper(file: disk)
        original.usePhone(registration: "a")
        XCTAssertEqual(original.room?.revision, LoungeRoom.revisions.upperBound)
        XCTAssertThrowsError(try original.save(layout))
        var restarted = MacLoungeKeeper(file: disk)
        restarted.usePhone(registration: "b")
        XCTAssertEqual(MacLoungeKeeper(file: disk).room, restarted.room)
        var phone = PhoneLoungeKeeper(file: file("Phone.json"))
        let first = try XCTUnwrap(phone.receive(restarted.room, registration: "b"))
        XCTAssertEqual(first, LoungeRoom(revision: 1, layout: layout))
        restarted.receive(phone.acknowledgement(registration: "b", offered: true, earlierTheme: nil),
                          registration: "b")
        XCTAssertEqual(restarted.sync(registration: "b"), .appliedOnPhone(revision: 1))
        let edit = try restarted.save(.standard(theme: .terracotta))
        XCTAssertEqual(edit.revision, 2)
        XCTAssertEqual(phone.receive(edit, registration: "b"), edit)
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

    func testARoomSavedAfterTheMacLostItsFileIsAppliedNotMistakenForTheOldOne() throws {
        var phone = PhoneLoungeKeeper(file: file("Phone.json"))
        // The phone applied room A as revision 1.
        var first = MacLoungeKeeper(file: file("Mac.json"))
        let roomA = try first.save(LoungeLayout(theme: .sage, items: [.box, .cushion, .toy])!)
        phone.receive(roomA, registration: "a")
        // The Mac loses its saved room, and while apart from the phone saves room B, again as revision 1.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Mac.json"))
        var mac = MacLoungeKeeper(file: file("Mac.json"))
        let layoutB = LoungeLayout(theme: .terracotta, items: [.toy, .box, .cushion])!
        XCTAssertEqual(try mac.save(layoutB).revision, 1)
        // On reconnecting the phone ignores revision 1 and confirms room A's revision 1.
        XCTAssertNil(phone.receive(mac.room, registration: "a"))
        mac.receive(phone.acknowledgement(registration: "a", offered: true, earlierTheme: nil), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .waitingForPhone(revision: 2), "Room A's confirmation is not room B's.")
        XCTAssertEqual(mac.room?.layout, layoutB)
        // The next poll offers B after A, and the phone applies it.
        XCTAssertEqual(phone.receive(mac.room, registration: "a")?.layout, layoutB)
        mac.receive(phone.acknowledgement(registration: "a", offered: true, earlierTheme: nil), registration: "a")
        XCTAssertEqual(mac.sync(registration: "a"), .appliedOnPhone(revision: 2))
        XCTAssertEqual(MacLoungeKeeper(file: file("Mac.json")).room, LoungeRoom(revision: 2, layout: layoutB))
    }

    func testAnUnreadableRoomFileIsReportedAndAMissingOneIsNot() throws {
        XCTAssertNil(MacLoungeKeeper(file: file("Missing.json")).problem)
        try Data("not a room".utf8).write(to: folder.appendingPathComponent("Broken.json"))
        let broken = MacLoungeKeeper(file: file("Broken.json"))
        XCTAssertEqual(broken.problem, .unreadable)
        XCTAssertNil(broken.room)
        var saved = MacLoungeKeeper(file: file("Saved.json"))
        try saved.save(.standard())
        XCTAssertNil(MacLoungeKeeper(file: file("Saved.json")).problem)
    }

    func testAnUnreadableRoomStaysOnDiskUntilAnExplicitSave() throws {
        let url = folder.appendingPathComponent("Broken.json")
        let original = Data("a room this version cannot read".utf8)
        try original.write(to: url)
        var mac = MacLoungeKeeper(file: file("Broken.json"))
        XCTAssertEqual(mac.problem, .unreadable)
        // Polls with the phone's reply, including a room it offers, and removing the phone leave the file alone.
        XCTAssertTrue(mac.receive(LoungeAcknowledgement(applied: 3, candidate: .standard(theme: .sage)), registration: "a"))
        // The phone's earlier room is not adopted in its place, so nothing is offered to the phone.
        XCTAssertNil(mac.room)
        XCTAssertEqual(mac.sync(registration: "a"), .none)
        mac.forgetPhone()
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(mac.problem, .unreadable)
        // Saving replaces it, after the phone's revision.
        XCTAssertEqual(try mac.save(.standard()).revision, 4)
        XCTAssertNil(mac.problem)
        XCTAssertEqual(MacLoungeKeeper(file: file("Broken.json")).room, LoungeRoom(revision: 4, layout: .standard()))
    }

    func testEditingAwayFromMatchingRecoverySurvivesAnAutomaticRetry() {
        let standard = LoungeLayout.standard()
        for theme in [true, false] {
            var proposed = standard
            if theme { proposed.theme = .sage } else { proposed.move(.toy, to: .left) }
            var editing = LoungeEditBase(standard)
            // The proposed layout matches our local edit but is not yet on disk.
            let tentative = proposed.rebased(from: proposed, onto: standard)
            XCTAssertEqual(editing.follow(tentative, draft: proposed), proposed)
            let step = editing.step(from: proposed, to: standard, recovery: proposed)
            XCTAssertNotEqual(editing.base, standard)
            editing.saving(standard)
            editing.saveFailed()
            XCTAssertEqual(editing.follow(proposed, draft: standard), standard)
            XCTAssertEqual(editing.undo(step), proposed)
            editing.saving(standard)
            XCTAssertEqual(editing.follow(standard, draft: standard), standard)
            XCTAssertEqual(editing.base, standard)
            XCTAssertEqual(editing.undo(step), proposed)
        }
    }

    func testUndoAfterSavingReturnsToTheRoomThatArrivedNotTheSavedOne() {
        let standard = LoungeLayout.standard()
        var editing = LoungeEditBase(standard)
        // The cushion is moved, then the phone's earlier Sage room arrives during the first edit.
        let step = editing.step(from: standard)
        var moved = standard
        moved.move(.cushion, to: .right)
        let sage = LoungeLayout.standard(theme: .sage)
        let draft = editing.follow(sage, draft: moved)
        XCTAssertEqual(draft.theme, .sage)
        XCTAssertEqual(draft.spot(of: .cushion), .right)
        XCTAssertEqual(editing.base, sage)
        // Saving here makes the moved Sage room the saved one, and hearing it back is not an arrival.
        editing.saving(draft)
        XCTAssertEqual(editing.follow(draft, draft: draft), draft)
        XCTAssertEqual(editing.base, draft)
        XCTAssertEqual(editing.arrived, sage)
        // Undo takes the cushion back on the Sage room: a change from the saved room, ready to save again.
        let undone = editing.undo(step)
        XCTAssertEqual(undone, sage)
        XCTAssertNotEqual(undone, editing.base)
    }

    func testUndoWithoutAnArrivalReturnsToTheEarlierDraft() {
        let standard = LoungeLayout.standard()
        var editing = LoungeEditBase(standard)
        let step = editing.step(from: standard)
        var moved = standard
        moved.move(.box, to: .left)
        editing.saving(moved)
        _ = editing.follow(moved, draft: moved)
        XCTAssertEqual(editing.undo(step), standard)
        // A failed save is not mistaken for the room when it later arrives from elsewhere.
        var other = LoungeEditBase(standard)
        other.saving(moved)
        other.saveFailed()
        XCTAssertEqual(other.follow(moved, draft: standard), moved)
        XCTAssertEqual(other.arrivals, 1)
    }

    func testEditsInProgressCarryOverOntoARoomThatArrives() {
        let standard = LoungeLayout.standard()
        // The cushion was moved from the standard room while the iPhone's earlier Sage theme arrived.
        var moved = standard
        moved.move(.cushion, to: .right)
        let sage = LoungeLayout.standard(theme: .sage)
        let carried = moved.rebased(from: standard, onto: sage)
        XCTAssertEqual(carried.theme, .sage, "The theme nobody touched follows the arrived room.")
        XCTAssertEqual(carried.spot(of: .cushion), .right)
        // Undoing the move to the standard room leaves exactly the arrived room: nothing unsaved.
        XCTAssertEqual(standard.rebased(from: standard, onto: sage), sage)
        // A changed theme stays when the arrived room has another.
        let terracotta = LoungeLayout(theme: .terracotta, items: [.toy, .box, .cushion])!
        XCTAssertEqual(LoungeLayout.standard(theme: .sage).rebased(from: standard, onto: terracotta),
                       LoungeLayout(theme: .sage, items: [.toy, .box, .cushion])!)
    }
}
