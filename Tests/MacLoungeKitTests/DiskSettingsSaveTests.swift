import XCTest
@testable import MacLoungeKit

final class DiskSettingsSaveTests: XCTestCase {
    private let gb: UInt64 = 1_000_000_000

    private func notice(_ status: DiskSettingsSave, goal: UInt64?, threshold: UInt64) -> String? {
        status.notice(goal: goal, threshold: threshold) { "\($0 / gb) GB" }
    }

    func testReadFailureDoesNotInventAFormerChoiceOrPromiseAnAutomaticRetry() throws {
        let state = DiskSettingsSave.unreadable.afterFailure(goal: nil, threshold: 15 * gb)
        XCTAssertEqual(state, .unreadable)
        let message = try XCTUnwrap(notice(state, goal: 70 * gb, threshold: 40 * gb))
        XCTAssertTrue(message.contains("until you quit"))
        XCTAssertTrue(message.contains("reopen MacLounge"))
        XCTAssertTrue(message.contains("Note your choices"))
        XCTAssertFalse(message.contains("GB"))
        XCTAssertFalse(message.contains("next disk check"))
    }

    func testTurningOffAGoalWarnsAboutTheEarlierGoalOnly() throws {
        let old = DiskSettingsSave.current(goal: 32 * gb, threshold: 25 * gb)
        let pending = old.afterFailure(goal: nil, threshold: 25 * gb)
        let message = try XCTUnwrap(notice(pending, goal: nil, threshold: 25 * gb))
        XCTAssertTrue(message.contains("32 GB"))
        XCTAssertFalse(message.contains("25 GB"))
        XCTAssertTrue(message.contains("apply now"))
        XCTAssertTrue(message.contains("next disk check"))
        XCTAssertEqual(pending.afterFailure(goal: nil, threshold: 25 * gb), pending)
    }

    func testAnOffGoalIsKnownAndDifferentFromAnUnreadableGoal() throws {
        let old = DiskSettingsSave.current(goal: nil, threshold: 25 * gb)
        let pending = old.afterFailure(goal: 50 * gb, threshold: 40 * gb)
        let message = try XCTUnwrap(notice(pending, goal: 50 * gb, threshold: 40 * gb))
        XCTAssertTrue(message.contains("turn off"))
        XCTAssertTrue(message.contains("25 GB"))
        XCTAssertFalse(message.contains("40 GB"))
    }

    func testRevertingOnlyOneChoiceKeepsTheOtherWarning() throws {
        let old = DiskSettingsSave.current(goal: 32 * gb, threshold: 25 * gb)
        let changed = old.afterFailure(goal: nil, threshold: 40 * gb)
        let partial = changed.afterFailure(goal: 32 * gb, threshold: 40 * gb)
        let message = try XCTUnwrap(notice(partial, goal: 32 * gb, threshold: 40 * gb))
        XCTAssertTrue(message.contains("25 GB"))
        XCTAssertFalse(message.contains("32 GB"))
        let reverted = partial.afterFailure(goal: 32 * gb, threshold: 25 * gb)
        XCTAssertEqual(reverted, old)
        XCTAssertNil(notice(reverted, goal: 32 * gb, threshold: 25 * gb))
    }

    func testAnObservationFailureAloneNeedsNoSettingsWarning() {
        let old = DiskSettingsSave.current(goal: nil, threshold: 15 * gb)
        let failed = old.afterFailure(goal: nil, threshold: 15 * gb)
        XCTAssertEqual(failed, old)
        XCTAssertNil(notice(failed, goal: nil, threshold: 15 * gb))
    }

    func testSavingTheNewPairClearsTheWarningAndAdvancesTheBaseline() throws {
        let saved = DiskSettingsSave.current(goal: 51 * gb, threshold: 40 * gb)
        XCTAssertNil(notice(saved, goal: 51 * gb, threshold: 40 * gb))
        let pending = saved.afterFailure(goal: nil, threshold: 25 * gb)
        let message = try XCTUnwrap(notice(pending, goal: nil, threshold: 25 * gb))
        XCTAssertTrue(message.contains("51 GB"))
        XCTAssertTrue(message.contains("40 GB"))
        XCTAssertFalse(message.contains("25 GB"))
    }
}
