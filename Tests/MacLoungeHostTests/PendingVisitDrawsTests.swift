import XCTest
@testable import MacLoungeHost

@MainActor
final class PendingVisitDrawsTests: XCTestCase {
    func testDisconnectionCancelsThePendingVisitAndEndsItsLedgerEntry() async {
        let draws = PendingVisitDraws()
        let id = UUID()
        draws.begin(id)
        var ended = [UUID]()
        draws.disconnect { ended.append($0) }
        XCTAssertEqual(ended, [id])
        XCTAssertFalse(draws.isPending(id))
        draws.disconnect { ended.append($0) }
        XCTAssertEqual(ended, [id])
    }

    func testAVisitEndedDuringASlowLookupIsNotDrawn() async {
        let draws = PendingVisitDraws()
        let id = UUID()
        draws.begin(id)
        var release: CheckedContinuation<Void, Never>?
        let started = expectation(description: "lookup started")
        let drawing = Task { @MainActor in
            await draws.resolve(id) {
                await withCheckedContinuation { continuation in
                    release = continuation
                    started.fulfill()
                }
                XCTAssertTrue(Task.isCancelled)
                return "row"
            }
        }
        await fulfillment(of: [started], timeout: 2)
        // Call Home or a lost connection arrives while Finder is still being asked.
        draws.cancel(id)
        release?.resume()
        let answer = await drawing.value
        XCTAssertNil(answer, "a visit ended during the lookup is not drawn")
        XCTAssertFalse(draws.isPending(id))
    }

    func testADisconnectEndsEveryPendingVisit() async {
        let draws = PendingVisitDraws()
        let id = UUID()
        draws.begin(id)
        draws.cancel(nil)
        let answer = await draws.resolve(id) {
            XCTFail("A cancelled visit must not start looking in Finder")
            return "row"
        }
        XCTAssertNil(answer)
    }

    func testAVisitStillPendingGetsItsAnswerOnce() async {
        let draws = PendingVisitDraws()
        let id = UUID()
        draws.begin(id)
        let first = await draws.resolve(id) { "row" }
        XCTAssertEqual(first, "row")
        let again = await draws.resolve(id) { "row" }
        XCTAssertNil(again, "the visit is drawn at most once")
    }
}
