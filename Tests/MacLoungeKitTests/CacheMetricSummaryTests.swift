import Foundation
import XCTest
@testable import MacLoungeKit

final class CacheMetricSummaryTests: XCTestCase {
    private let snapshot = #"{"asOfUTC":604800,"earned":{"emptyDeltaBytes":0},"fromUTC":0,"observed":{"emptyings":1,"mature24h":1,"movedBytes":90,"moves":2,"unknown24h":1},"spent":{"modelRequests":2,"regeneratedProposals":0},"untilUTC":604800,"version":1}"#

    private func read(_ text: String) -> CacheMetricSummary? {
        CacheMetricSummary.read(Data(text.utf8), fromUTC: 0, asOfUTC: 604800, current: { true })
    }

    func testObservedZeroAndUnknownSizeAreDifferent() throws {
        let valid = try XCTUnwrap(read(snapshot))
        XCTAssertEqual(valid.earned?.emptyDeltaBytes, 0)
        XCTAssertEqual(valid.observed?.movedBytes, 90)
        XCTAssertEqual(valid.observed?.unknown24h, 1)
        XCTAssertEqual(valid.spent?.regeneratedProposals, 0)
        XCTAssertEqual(valid.spent?.modelRequests, 2)
        XCTAssertNil(valid.spent?.modelInputBytes)
        XCTAssertNil(valid.earned?.citingProposals)
    }

    func testOnlyThisPeriodAndThisSharedScope() {
        let data = Data(snapshot.utf8)
        XCTAssertNil(CacheMetricSummary.read(data, fromUTC: 1, asOfUTC: 604800, current: { true }))
        XCTAssertNil(CacheMetricSummary.read(data, fromUTC: 0, asOfUTC: 604801, current: { true }))
        var checks = 0
        XCTAssertNil(CacheMetricSummary.read(data, fromUTC: 0, asOfUTC: 604800) {
            checks += 1
            return checks == 1
        })
        XCTAssertNil(read(snapshot + String(repeating: " ", count: CacheMetricSummary.maximumBytes)))
    }

    func testRejectUnknownRepeatedInconsistentAndOutOfRangeMeasurements() {
        for (old, replacement) in [
            (#""version":1"#, #""version":2"#),
            (#""version":1"#, #""device":"private","version":1"#),
            (#""version":1"#, #""version":1,"version":1"#),
            (#""emptyings":1,"#, ""),
            (#""mature24h":1"#, #""mature24h":0"#),
            (#""movedBytes":90"#, #""movedBytes":-90"#),
            (#""moves":2"#, #""moves":9223372036854775808"#),
            (#""unknown24h":1"#, #""unknown24h":9223372036854775807"#),
            (#""modelRequests":2"#, #""modelInputBytes":0"#),
            (#""modelRequests":2"#, #""modelRequests":true"#),
            (#""regeneratedProposals":0"#, #""regeneratedProposals":2"#),
            (#""untilUTC":604800"#, #""untilUTC":60"#)
        ] {
            XCTAssertNil(read(snapshot.replacingOccurrences(of: old, with: replacement)))
        }
    }
}
