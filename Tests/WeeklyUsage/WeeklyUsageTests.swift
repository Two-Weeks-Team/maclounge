import Foundation
import MacLoungeKit
import XCTest

// A limited data test target. Include the weekly record and the shared
// synthetic replies without starting the iPhone app or a transport.
@MainActor
final class WeeklyUsageTests: XCTestCase {
    private typealias Sample = WeeklyUsageSamples
    private let feed = UsageFeed()
    private let record = WeeklyRecord()
    private let locale = Locale(identifier: "en_US")

    private func start(_ format: CacheMetricSummary.Format = .v2) {
        feed.accessValue.format = format
        record.connect(feed, paired: true, live: true, active: true)
    }

    private func rows(_ raw: String, _ format: CacheMetricSummary.Format = .v2) throws -> [WeeklyLine] {
        start(format)
        feed.answer(raw)
        return try XCTUnwrap(record.report).rows(locale)
    }

    func testDefaultV1AndNegotiatedV2NeverGuessOrRetry() throws {
        XCTAssertEqual(feed.accessValue.format, .v1)
        XCTAssertEqual(try rows(Sample.v1, .v1).map(\.id), [.regenerated, .moved])
        for (format, data) in [(CacheMetricSummary.Format.v1, Sample.complete), (.v2, Sample.v1)] {
            start(format)
            let count = feed.requests.count
            feed.answer(data)
            XCTAssertNil(record.report)
            XCTAssertEqual(record.phase, .missing)
            XCTAssertEqual(feed.requests.count, count)
        }
        XCTAssertEqual(try rows(Sample.complete).map(\.id.rawValue), ["reviewTime", "outcomes", "moved"])
    }

    func testConflictingSecondReplyForOneQuestionCannotLeaveVisibleDetails() throws {
        let initial = try rows(Sample.v1, .v1)
        let visible = try XCTUnwrap(record.question)
        record.toggle(.moved, for: visible)
        feed.answer(Sample.v1)
        XCTAssertEqual(record.report?.rows(locale), initial)
        feed.answer(Sample.noChoices)
        XCTAssertNil(record.report)
        XCTAssertTrue(record.expanded.isEmpty)
        feed.answer(Sample.v1)
        XCTAssertNil(record.report)
    }
    func testOneCombinedRowShowsTheTwoIndependentCountsAndOverlapOnlyInDetails() throws {
        let all = try rows(Sample.complete)
        XCTAssertEqual(all.map(\.id), [.reviewTime, .outcomes, .moved])
        XCTAssertEqual(all.map(\.value), ["17 s", "4", "1,600 B"])
        XCTAssertEqual(all[0].accessibilityLabel, "Review time, 17 seconds, Across 3 saved answers")
        XCTAssertTrue(all[0].evidence.contains("first"))
        XCTAssertTrue(all[0].evidence.contains("saved"))
        XCTAssertTrue(all[1].evidence.contains("declined 2"))
        XCTAssertTrue(all[1].evidence.contains("24 hours for 2 suggestions"))
        XCTAssertTrue(all[1].evidence.contains("did not overlap"))
        let overlap = try rows(Sample.overlap)
        XCTAssertEqual(overlap.map(\.id), [.outcomes, .moved])
        XCTAssertEqual(overlap.first?.value, "3")
        let note = try XCTUnwrap(overlap.first?.evidence)
        XCTAssertTrue(note.contains("declined 2"))
        XCTAssertTrue(note.contains("24 hours for 2 suggestions"))
        XCTAssertTrue(note.contains("1 suggestion appears in both groups"))
        XCTAssertTrue(note.contains("Review time is unavailable"))
    }

    func testUnlinkedIncompleteOrNoDisplayKeepsOnlyIndependentEvidence() throws {
        let separate = try rows(Sample.unlinked)
        XCTAssertEqual(separate.map(\.id), [.reviewTime, .declined, .regenerated, .moved])
        XCTAssertEqual(separate.map(\.value), ["17 s", "2", "2", "1,600 B"])
        XCTAssertTrue(separate[1].evidence.contains("combined count is unavailable"))
        XCTAssertTrue(separate[2].evidence.contains("24 hours"))
        let missing = try rows(Sample.noInterval)
        XCTAssertEqual(missing.map(\.id), [.declined])
        XCTAssertEqual(missing[0].value, "2")
        XCTAssertTrue(missing[0].evidence.contains("Review time is unavailable"))
        XCTAssertEqual(try rows(Sample.noChoices), try rows(Sample.v1, .v1))
        let model = try rows(Sample.withModel)
        XCTAssertEqual(model.map(\.id), [.requests, .input, .reviewTime, .declined])
        XCTAssertEqual(model.map(\.value), ["1", "250 B", "17 s", "2"])
    }

    func testMeasuredZerosAndSingularSpokenUnit() throws {
        let same = try rows(Sample.zeroTime)
        XCTAssertEqual(same.map(\.id), [.reviewTime, .declined])
        XCTAssertEqual(same.map(\.value), ["0 s", "1"])
        XCTAssertTrue(same[0].accessibilityLabel.contains("0 seconds"))
        XCTAssertTrue(same[0].accessibilityLabel.contains("same second"))
        XCTAssertTrue(same[0].evidence.contains("whole seconds"))
        let changed = Sample.zeroTime.replacingOccurrences(of: #""iphoneSeconds":0"#, with: #""iphoneSeconds":1"#)
        XCTAssertEqual(try rows(changed)[0].spoken, "1 second")
        let counted = try rows(Sample.zeroCount)
        XCTAssertEqual(counted.map(\.id), [.reviewTime, .outcomes, .moved])
        XCTAssertEqual(counted[1].value, "0")
        XCTAssertTrue(counted[1].evidence.contains("declined 0"))
        XCTAssertTrue(counted[1].evidence.contains("24 hours for 0 suggestions"))
    }

    func testNoPlausibleReplacementCanReviveOrReuseAnotherAnswer() throws {
        _ = try rows(Sample.complete)
        let old = try XCTUnwrap(feed.requests.last)
        record.toggle(.outcomes, for: old.question)
        feed.answer(Sample.overlap)
        XCTAssertNil(record.report)
        XCTAssertTrue(record.expanded.isEmpty)
        XCTAssertEqual(record.phase, .missing)
        feed.answer(Sample.complete)
        XCTAssertNil(record.report)
        record.reload()
        feed.answer(Sample.overlap)
        let fresh = try XCTUnwrap(record.report)
        old.reply(nil)
        XCTAssertEqual(record.report, fresh)
        record.reload()
        feed.answer(Sample.complete, question: old.question)
        XCTAssertNil(record.report)
        _ = try rows(Sample.complete)
        feed.accessValue.format = .v1
        XCTAssertNil(record.visibleQuestion(from: feed))
        feed.accessValue.format = .v2
        XCTAssertNil(record.visibleQuestion(from: feed))
        feed.changed?()
        XCTAssertNil(record.report)
        feed.answer(Sample.complete)
        XCTAssertNotEqual(record.question, old.question)
        XCTAssertNotNil(record.report)
    }

    func testWrongEpochScopeExpiryAndRevocationKeepDetailsHidden() throws {
        for field in [\WeeklyAccess.device, \.registration, \.reader, \.sharing, \.selection, \.connection, \.publication] {
            _ = try rows(Sample.complete)
            let question = try XCTUnwrap(record.question)
            record.toggle(.outcomes, for: question)
            feed.accessValue[keyPath: field] = UUID()
            XCTAssertNil(record.visibleQuestion(from: feed))
            feed.changed?()
            XCTAssertNil(record.report)
            XCTAssertTrue(record.expanded.isEmpty)
            feed.answer(Sample.complete, question: question)
            XCTAssertNil(record.report)
        }
        _ = try rows(Sample.complete)
        feed.shared = false
        feed.changed?()
        XCTAssertNil(record.question)
        XCTAssertNil(record.report)
        feed.shared = true
        start()
        feed.accessValue.deadline = .now - .seconds(1)
        feed.answer(Sample.complete)
        XCTAssertNil(record.report)
        XCTAssertNil(record.question)
    }

    func testMalformedV1V2AndDifferentWeekDoNotShowPartialRows() throws {
        let badV1 = Sample.v1.replacingOccurrences(of: #""regeneratedProposals":2"#, with: #""regeneratedProposals":3"#)
        let badV2 = Sample.complete.replacingOccurrences(of: #""badProposalsObserved":4"#, with: #""badProposalsObserved":5"#)
        for (version, value) in [(CacheMetricSummary.Format.v1, badV1), (.v2, badV2), (.v2, Sample.complete + "\n")] {
            start(version)
            feed.answer(value)
            XCTAssertEqual(record.phase, .missing)
            XCTAssertNil(record.report)
        }
        feed.accessValue.fromUTC -= 1
        start()
        feed.answer(Sample.complete)
        XCTAssertNil(record.report)
    }

    func testColumnsReadInOrderAndCountsNeverOverflow() throws {
        let mixed = try rows(Sample.mixed)
        for width: Double in [284, 320, 375, 390, 430, 744] {
            for large in [false, true] {
                let layout = WeeklyComparison(mixed, width: width, largeType: large)
                XCTAssertEqual(layout.sideBySide, width > 390 && !large)
                XCTAssertEqual(layout.results.map(\.id), [.citations])
                XCTAssertEqual(layout.usage.map(\.id), [.reviewTime, .outcomes])
                XCTAssertEqual(layout.moves?.id, .moved)
            }
        }
        let limit = String(Int64.max)
        var raw = Sample.complete
        for (key, n) in [("confirmedChoices", 3), ("answeredProposals", 3), ("rejectedProposals", 2),
                         ("iphoneSeconds", 17), ("badProposalsObserved", 4)] {
            raw = raw.replacingOccurrences(of: "\"\(key)\":\(n)", with: "\"\(key)\":\(limit)")
        }
        let huge = try rows(raw)
        XCTAssertEqual(huge[0].spoken, "9,223,372,036,854,775,807 seconds")
        XCTAssertTrue(huge[0].wrappingValue.hasSuffix("\u{00A0}s"))
        XCTAssertTrue(huge[1].evidence.contains("2 suggestions appear in both groups"))
        XCTAssertFalse(WeeklyComparison([mixed[0]] + huge, width: 744, largeType: false).sideBySide)
    }
}

@MainActor private final class UsageFeed: WeeklySource {
    var accessValue = WeeklyAccess(device: UUID(), registration: UUID(), reader: UUID(), sharing: UUID(),
                                   selection: UUID(), connection: UUID(), publication: UUID(), name: nil,
                                   zone: TimeZone(identifier: "UTC")!, fromUTC: 1_893_456_000,
                                   asOfUTC: 1_894_060_800, deadline: .now + .seconds(60))
    var shared = true
    var changed: (@MainActor () -> Void)?
    var requests = [(question: WeeklyQuestion, reply: @MainActor (WeeklyAnswer?) -> Void)]()
    func access() -> WeeklyAccess? { shared ? accessValue : nil }
    func read(_ question: WeeklyQuestion, completion: @escaping @MainActor (WeeklyAnswer?) -> Void) {
        requests.append((question, completion))
    }
    func answer(_ text: String, question: WeeklyQuestion? = nil) {
        guard let q = requests.last else { return }
        q.reply(WeeklyAnswer(question: question ?? q.question, data: Data(text.utf8), decision: nil))
    }
}

@MainActor
final class WeeklyBoundaryTests: XCTestCase {
    func testCalendarRangeDoesNotIncludeTheNextWeeksMidnight() throws {
        let feed = UsageFeed()
        let locale = Locale(identifier: "en_US")
        let period = try XCTUnwrap(WeeklyPeriod(feed.accessValue, locale: locale))
        XCTAssertTrue(period.complete && period.atEnd)
        XCTAssertTrue(period.start.contains("Jan 1, 2030"), period.start)
        XCTAssertTrue(period.end.contains("Jan 8, 2030"), period.end)
        XCTAssertTrue(period.short.contains("7"), period.short)
        XCTAssertFalse(period.short.contains("8"), period.short)

        // In Seoul the last included second is on the eighth.
        feed.accessValue.zone = try XCTUnwrap(TimeZone(identifier: "Asia/Seoul"))
        let local = try XCTUnwrap(WeeklyPeriod(feed.accessValue, locale: locale))
        XCTAssertTrue(local.short.contains("8"), local.short)
        XCTAssertTrue(local.end.contains("9:00:00"), local.end)
    }

    func testNoReadUntilTheFullIntervalAndNoResultAfterClose() throws {
        let feed = UsageFeed()
        let record = WeeklyRecord()
        feed.accessValue.asOfUTC -= 1
        record.connect(feed, paired: true, live: true, active: true)
        XCTAssertEqual(record.phase, .inProgress)
        XCTAssertTrue(feed.requests.isEmpty)
        feed.accessValue.asOfUTC += 1
        feed.changed?()
        XCTAssertEqual(feed.requests.count, 1)
        let first = try XCTUnwrap(feed.requests.first)
        record.close()
        record.connect(feed, paired: true, live: true, active: true)
        XCTAssertEqual(feed.requests.count, 2)
        first.reply(.init(question: first.question, data: Data(WeeklyUsageSamples.v1.utf8), decision: nil))
        XCTAssertNil(record.report)
        XCTAssertEqual(record.phase, .reading)
        feed.answer(WeeklyUsageSamples.v1)
        XCTAssertEqual(record.phase, .ready)
        XCTAssertNil(record.report?.decision)
    }
}
