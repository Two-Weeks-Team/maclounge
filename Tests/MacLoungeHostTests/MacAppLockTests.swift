#if os(macOS)
import Foundation
import XCTest
@testable import MacLoungeHost

final class MacAppLockTests: XCTestCase {
    func testSecondOwnerBlockedUntilFirstExitsEvenWithAStaleFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("stale".utf8).write(to: url)
        let first = try XCTUnwrap(MacAppLock.acquire(at: url))
        try withExtendedLifetime(first) {
            XCTAssertNil(try MacAppLock.acquire(at: url))
        }
    }

    func testReleaseMakesSamePathAvailableAgain() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNotNil(try MacAppLock.acquire(at: url))
        XCTAssertNotNil(try MacAppLock.acquire(at: url))
    }

    func testInvalidLockPathDoesNotAllowStartup() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try MacAppLock.acquire(at: missing.appendingPathComponent("lock")))
    }
}
#endif
