import Foundation
import XCTest
@testable import MacLoungeKit

final class SavedRoomLookTests: XCTestCase {
    private var defaults: UserDefaults!
    private let first = Data(repeating: 1, count: 32)
    private let second = Data(repeating: 2, count: 32)

    override func setUp() {
        defaults = UserDefaults(suiteName: "SavedRoomLookTests-\(UUID().uuidString)")
    }

    func testTheLookStaysWithTheRegistrationThatSentIt() {
        let look = SavedRoomLook(defaults: defaults)
        XCTAssertNil(look.look(for: first))
        look.keep(true, for: first)
        XCTAssertEqual(SavedRoomLook(defaults: defaults).look(for: first), true, "kept across launches")
        XCTAssertNil(look.look(for: second), "another Mac's registration starts from the iPhone's own look")
        XCTAssertNil(look.look(for: nil), "no registration, no Mac look")
        look.keep(false, for: second)
        XCTAssertEqual(look.look(for: second), false)
        XCTAssertNil(look.look(for: first), "the earlier Mac's look is gone once another Mac sends one")
        look.forget()
        XCTAssertNil(look.look(for: second))
    }

    func testALookKeptWithoutItsRegistrationIsNotUsed() {
        // A look saved before it was tied to a registration, or whose owner was removed, is not trusted.
        defaults.set(true, forKey: "loungeDarkAppearance")
        XCTAssertNil(SavedRoomLook(defaults: defaults).look(for: first))
    }

    func testTheSavedOwnerIsNotTheRegistration() {
        SavedRoomLook(defaults: defaults).keep(true, for: first)
        let stored = defaults.dictionaryRepresentation().values.compactMap { $0 as? String }
        XCTAssertFalse(stored.contains { $0.contains(first.base64EncodedString()) || $0.contains(first.map { String(format: "%02x", $0) }.joined()) })
    }
}
