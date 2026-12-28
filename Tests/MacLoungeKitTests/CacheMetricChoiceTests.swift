import Foundation
import XCTest
@testable import MacLoungeKit

final class CacheMetricChoiceTests: XCTestCase {
    private let valid = #"{"asOfUTC":604800,"fromUTC":0,"observed":{"answeredProposals":2,"confirmedChoices":3,"mature24h":2,"movedBytes":80,"moves":2},"spent":{"badProposalsObserved":3,"iphoneSeconds":17,"regeneratedProposals":2,"rejectedProposals":2},"untilUTC":604800,"version":2}"#

    private func read(_ text: String) -> CacheMetricSummary? {
        CacheMetricSummary.read(Data(text.utf8), fromUTC: 0, asOfUTC: 604800, format: .v2) { true }
    }

    func testExplicitFormatAndRevocation() throws {
        let data = Data(valid.utf8)
        XCTAssertNil(CacheMetricSummary.read(data, fromUTC: 0, asOfUTC: 604800) { true })
        let result = try XCTUnwrap(read(valid))
        XCTAssertEqual(result.spent?.iphoneSeconds, 17)
        XCTAssertEqual(result.observed?.confirmedChoices, 3)
        XCTAssertEqual(result.observed?.answeredProposals, 2)
        XCTAssertEqual(result.spent?.rejectedProposals, 2)
        XCTAssertEqual(result.spent?.badProposalsObserved, 3)
        var reads = 0
        XCTAssertNil(CacheMetricSummary.read(data, fromUTC: 0, asOfUTC: 604800, format: .v2) {
            reads += 1
            return reads == 1
        })
        XCTAssertEqual(reads, 2)
    }

    func testMissingIntervalAndZeroAreDifferent() throws {
        let text = #"{"asOfUTC":604800,"fromUTC":0,"observed":{"answeredProposals":1,"confirmedChoices":1},"spent":{"iphoneSeconds":0,"rejectedProposals":1},"untilUTC":604800,"version":2}"#
        let zero = try XCTUnwrap(read(text))
        XCTAssertEqual(zero.spent?.iphoneSeconds, 0)
        XCTAssertNil(zero.spent?.badProposalsObserved)
        let gap = try XCTUnwrap(read(text.replacingOccurrences(of: #""iphoneSeconds":0,"#, with: "")))
        XCTAssertEqual(gap.spent?.rejectedProposals, 1)
        XCTAssertNil(gap.spent?.iphoneSeconds)
        let unknown = text.replacingOccurrences(of: #""iphoneSeconds":0"#, with: #""badProposalsObserved":1"#)
        XCTAssertNil(read(unknown))
    }

    func testRejectUnpairedAndInconsistentChoiceGroups() {
        for (key, replacement) in [
            (#""answeredProposals":2,"#, ""), (#""confirmedChoices":3,"#, ""),
            (#""rejectedProposals":2"#, #""rejectedProposals":3"#),
            (#""rejectedProposals":2"#, #""rejectedProposals":-1"#),
            (#""confirmedChoices":3"#, #""confirmedChoices":1"#),
            (#""answeredProposals":2"#, #""answeredProposals":0"#),
            (#""badProposalsObserved":3"#, #""badProposalsObserved":5"#),
            (#""badProposalsObserved":3"#, #""badProposalsObserved":1"#),
            (#""badProposalsObserved":3"#, #""badProposalsObserved":9223372036854775807"#),
            (#""iphoneSeconds":17"#, #""iphoneSeconds":-1"#),
            (#""iphoneSeconds":17"#, #""iphoneSeconds":true"#),
            (#""iphoneSeconds":17"#, #""iphoneSeconds":17.5"#),
            (#""iphoneSeconds":17"#, #""iphoneSeconds":17,"iphoneSeconds":17"#),
            (#""iphoneSeconds":17"#, #""id":"private","iphoneSeconds":17"#),
            (#""version":2"#, #""version":1"#), (#""version":2"#, #""version":3"#)
        ] {
            let changed = valid.replacingOccurrences(of: key, with: replacement)
            XCTAssertNil(read(changed))
            XCTAssertNil(CacheMetricSummary.read(Data(changed.utf8), fromUTC: 0, asOfUTC: 604800) { true })
        }
    }
}
