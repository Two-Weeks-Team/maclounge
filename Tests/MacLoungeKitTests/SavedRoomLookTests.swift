import Foundation
import XCTest
@testable import MacLoungeKit

final class SavedRoomLookTests: XCTestCase {
    private final class Memory: RoomLookStorage {
        var values: [String: Any] = [:]
        var writes: [String] = []
        var skipWrite = false
        var skipRemoval = false

        func object(forKey key: String) -> Any? { values[key] }

        func set(_ value: Any?, forKey key: String) {
            writes.append(key)
            if !skipWrite { values[key] = value }
        }

        func removeObject(forKey key: String) {
            if !skipRemoval { values[key] = nil }
        }
    }

    private let storage = Memory()
    private let first = Data(repeating: 1, count: 32)
    private let second = Data(repeating: 2, count: 32)
    private let key = "loungeDarkAppearance"
    private let ownerKey = "loungeDarkAppearanceRegistration"
    // Captured from the previous writer for the synthetic first registration.
    private let firstTag = "ad1fbfe76fdf855741f8faf3"

    private var saved: SavedRoomLook { SavedRoomLook(storage: storage) }

    func testTheLookStaysWithTheRegistrationThatSentIt() {
        let look = saved
        XCTAssertNil(look.look(for: first))
        look.keep(true, for: first)
        XCTAssertEqual(saved.look(for: first), true, "kept across launches")
        XCTAssertNil(look.look(for: second), "another Mac's registration starts from the iPhone's own look")
        XCTAssertNil(look.look(for: nil), "no registration, no Mac look")
        saved.keep(false, for: second)
        XCTAssertEqual(look.look(for: second), false)
        XCTAssertNil(look.look(for: first), "an earlier reader must see the new registration")
        look.forget()
        XCTAssertNil(saved.look(for: second))
    }

    func testALookKeptWithoutItsRegistrationIsNotUsed() {
        storage.values[key] = true
        XCTAssertNil(saved.look(for: first))
        storage.values = [ownerKey: firstTag]
        XCTAssertNil(saved.look(for: first))
    }

    func testTheSavedOwnerIsNotTheRegistration() {
        saved.keep(true, for: first)
        XCTAssertEqual(storage.writes, [key])
        XCTAssertEqual(storage.values.count, 1)
        XCTAssertEqual(storage.values[key] as? String, "v1:\(firstTag):dark")
    }

    func testBothLegacyValuesSurviveAReadWithoutRewritingTheEvidence() {
        for dark in [false, true] {
            storage.values = [key: NSNumber(value: dark), ownerKey: firstTag]
            XCTAssertEqual(saved.look(for: first), dark)
            XCTAssertNil(saved.look(for: second))
            XCTAssertNil(saved.look(for: nil))
            XCTAssertEqual(storage.values[ownerKey] as? String, firstTag)
        }
        XCTAssertTrue(storage.writes.isEmpty)
    }

    func testOnlyALegacyBooleanWithTheExactOwnerIsAccepted() {
        for invalid: Any in [NSNumber(value: 0), NSNumber(value: 1), "true", "0", Data(), [false]] {
            storage.values = [key: invalid, ownerKey: firstTag]
            XCTAssertNil(saved.look(for: first))
        }
        storage.values = [key: false, ownerKey: firstTag.uppercased()]
        XCTAssertNil(saved.look(for: first))
    }

    func testAChangedAppearanceReplacesThePairInOneWrite() {
        storage.values = [key: true, ownerKey: firstTag]
        saved.keep(false, for: first)
        XCTAssertEqual(storage.writes, [key])
        XCTAssertEqual(storage.values[key] as? String, "v1:\(firstTag):light")
        XCTAssertNil(storage.values[ownerKey])
        XCTAssertEqual(saved.look(for: first), false)
        saved.keep(true, for: first)
        XCTAssertEqual(saved.look(for: first), true)
        XCTAssertEqual(storage.writes, [key, key])
    }

    func testDroppedWriteLeavesThePreviousOwnerAndValueTogether() {
        storage.values = [key: true, ownerKey: firstTag]
        storage.skipWrite = true
        saved.keep(false, for: second)
        XCTAssertEqual(saved.look(for: first), true)
        XCTAssertNil(saved.look(for: second))
        storage.skipWrite = false
        saved.keep(false, for: second)
        storage.skipWrite = true
        saved.keep(true, for: first)
        XCTAssertEqual(saved.look(for: second), false)
        XCTAssertNil(saved.look(for: first))
    }

    func testLeftoverLegacyTagCannotClaimAnotherOwnersRecord() {
        storage.values = [key: true, ownerKey: firstTag]
        storage.skipRemoval = true
        saved.keep(false, for: second)
        XCTAssertEqual(storage.values[ownerKey] as? String, firstTag)
        XCTAssertNil(storage.values[key] as? Bool, "the previous reader requires a Boolean with that tag")
        XCTAssertNil(saved.look(for: first))
        XCTAssertEqual(saved.look(for: second), false)
        storage.skipRemoval = false
        saved.forget()
        XCTAssertTrue(storage.values.isEmpty)
    }

    func testMalformedOrFutureRecordDoesNotUseAStaleLegacyOwner() {
        for value in ["v1:\(firstTag):", "v2:\(firstTag):dark", "v1:\(firstTag):light:dark", "v1::dark"] {
            storage.values = [key: value, ownerKey: firstTag]
            XCTAssertNil(saved.look(for: first))
        }
    }

    func testForgettingLegacyOrCurrentAppearanceLeavesOtherPreferencesAlone() {
        storage.values = [key: true, ownerKey: firstTag, "other": "keep"]
        saved.forget()
        XCTAssertNil(saved.look(for: first))
        saved.keep(false, for: second)
        saved.forget()
        XCTAssertEqual(storage.values.count, 1)
        XCTAssertEqual(storage.values["other"] as? String, "keep")
    }
}
