import Foundation
import XCTest
@testable import MacFreeSpace

final class CacheSurveyFilterTests: XCTestCase {
    private typealias Survey = CacheSurvey
    private let scope = PhoneCacheOffer.Scope(registration: "local", root: URL(fileURLWithPath: "/fixture", isDirectory: true), revision: 9, projectBinding: "project")
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func binding(_ version: Int = 2, seq: Int = 4, device: String = "A",
                         phone: String = "P", epoch: String = "epoch", choice: Int = 9,
                         proposal: String = "p", evidence: String = "basis") -> Survey.Binding {
        .init(device: device, registration: phone, grant: epoch, selection: choice,
              proposal: proposal, evidence: evidence, current: version, sequence: seq)
    }

    private func packet(_ days: Int = 3, version: Int = 2, seq: Int = 4,
                        end: Int = 1700000001, decision: String? = nil) throws -> Data {
        let survey: [String: Any] = ["device":"A", "key":"cache.min_idle_days", "at":1700000000,
                                     "version": days == 3 ? 2 : 1, "days":days]
        let b: [String: Any] = ["device":"A", "registration":"P", "grant":"epoch", "selection":9,
                                "proposal":"p", "evidence":"basis", "current":version, "sequence":seq]
        return try JSONSerialization.data(withJSONObject: ["binding": b, "survey": survey,
            "end":end, "decision":decision as Any] as [String: Any])
    }

    private func row(_ ages: [Double], _ status: CacheCandidate.Status = .ready) -> CacheCandidate {
        let items = ages.enumerated().map { n, age in
            ResultFile(name:"out\(n)", kind:.other, allocated:10, fingerprint:"f\(n)",
                       modified:now.addingTimeInterval(-age), shared:false, wellFormed:false)
        }
        return CacheCandidate(cache: BuildCache(home:"/fixture/.build", project:"/fixture", tool:.swiftPM,
            part:.index, items:items, folders:items.map { "/fixture/.build/" + $0.name }), status:status, regenerated:false)
    }

    private func filter(_ data: Data?, _ rows: [CacheCandidate], _ b: Survey.Binding) -> [CacheCandidate]? {
        Survey.candidates(scope: scope, now: now, current: { (scope, b, now) }, read: { data }) { selected, at in
            XCTAssertEqual(selected, scope)
            XCTAssertEqual(at, now)
            return rows
        }?.rows
    }

    func testBoundariesAndNewestItem() throws {
        for days in [3, 7] {
            let threshold = Double(days * 86400)
            let data = try packet(days, end: days == 3 ? 1700000001 : 1700000000)
            let rows = [row([threshold-1]), row([threshold]), row([threshold+1]),
                        row([threshold+2, threshold-0.25]), row([threshold, threshold+1])]
            XCTAssertEqual(filter(data, rows, binding()), [rows[1], rows[2], rows[4]])
        }
    }

    func testPendingAndFinalRuleAreDistinct() throws {
        let short = row([259200]), long = row([604800]), both = [short, long]
        let wait = try packet(7, end: 1700000000)
        XCTAssertEqual(filter(wait, both, binding()), [long])
        XCTAssertEqual(filter(try packet(3, end: 1700000000, decision: "keep"), both, binding()), both)
        XCTAssertEqual(filter(try packet(7, version: 1, end: 1700000000, decision: "rollback"), both, binding(1)), [long])
        XCTAssertNil(filter(try packet(3, end: 1700000000), both, binding()))
        XCTAssertNil(filter(try packet(3, version: 1), both, binding(1)))
        XCTAssertNil(filter(try packet(3, end: 1700604801), both, binding()))
        XCTAssertNil(filter(try packet(3, decision: "keep"), both, binding()))
        XCTAssertNil(filter(try packet(7, end: 1700000000, decision: "unknown"), both, binding()))
        XCTAssertNil(filter(try packet(3, end: 1700000000, decision: "keep"), both, binding(seq: 5)))
    }

    func testClassifiedKeepsAndUncertainTimesNeverEnter() throws {
        let reasons: [CacheCandidate.Reason] = [.unchecked, .shared, .confirmedActivity, .activeWork,
            .openFiles, .recentlyChanged, .uniqueSource, .holdsResults]
        var rows = reasons.map { row([800000], .keep([$0])) }
        rows += [row([]), row([-1]), row([800000, now.timeIntervalSince(.distantPast)]), row([.nan])]
        XCTAssertEqual(filter(try packet(), rows, binding()), [])
    }

    func testNoReadOrClassificationWithoutLiveScope() throws {
        let data = try packet()
        let other = PhoneCacheOffer.Scope(registration:"new", root:scope.root, revision:scope.revision)
        for live: Survey.Live? in [nil, (other, binding(), now), (scope, binding(choice: 8), now)] {
            XCTAssertNil(Survey.candidates(scope: scope, now: now, current: { live },
                read: { XCTFail(); return data }, classify: { _, _ in XCTFail(); return [] }))
        }
        for stale in [binding(3), binding(seq: 5), binding(device:"B"), binding(phone:"Q"),
                      binding(epoch:"new"), binding(proposal:"q"), binding(evidence:"stale")] {
            XCTAssertNil(Survey.candidates(scope: scope, now: now, current: { (scope, stale, now) },
                read: { data }, classify: { _, _ in XCTFail(); return [] }))
        }
        for missing in [nil, Data("{}".utf8), Data("null".utf8)] {
            XCTAssertNil(filter(missing, [row([700000])], binding()))
        }
    }

    func testRecheckDuringReadAndAfterClassification() throws {
        let data = try packet()
        for changed: Survey.Live? in [nil, (scope,binding(epoch:"off-on"),now), (scope,binding(3),now),
            (scope,binding(seq:5),now), (scope,binding(),now.addingTimeInterval(1)),
            (scope,binding(),now.addingTimeInterval(-1))] {
            for stage in [1, 2] {
                var live: Survey.Live? = (scope,binding(),now)
                var calls = 0
                let result = Survey.candidates(scope: scope, now: now, current: { live }, read: {
                    if stage == 1 { live = changed }
                    return data
                }) { _, _ in
                    calls += 1
                    live = changed
                    return [row([800000])]
                }
                XCTAssertNil(result)
                XCTAssertEqual(calls, stage-1)
            }
        }
    }

    func testOfferedRowKeepsItsOwnSurveyAndRequiresPublicationRecheck() throws {
        let selected = row([259200, 300000])
        let other = row([259199])
        let data = try packet()
        var live: Survey.Live? = (scope, binding(), now)
        let result = try XCTUnwrap(Survey.candidates(scope: scope, now: now,
            current: { live }, read: { data }) { _, _ in [other, selected] })
        XCTAssertEqual(result.rows, [selected])
        let id = UUID()
        func proposal(_ row: CacheCandidate) -> PhoneCacheDesk.Proposal {
            .init(offer: id, scope: scope, target: "local", cache: row.cache,
                  stamp: .init(at: now, sequence: 12))
        }
        let audit = try XCTUnwrap(result.audit(proposal(selected), current: { live }))
        let json = try JSONEncoder().encode(audit)
        let values = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(Set(values.keys), ["offer", "selectionRevision", "proposedAt", "proposalSeq",
                                          "version", "allocatedBytes", "idleSeconds"])
        XCTAssertEqual(values["offer"] as? String, id.uuidString)
        XCTAssertEqual(values["selectionRevision"] as? Int, 9)
        XCTAssertEqual(values["idleSeconds"] as? Int, 259200)
        XCTAssertEqual(values["allocatedBytes"] as? Int, 20)
        XCTAssertEqual(values["proposedAt"] as? Int, 1_700_000_000)
        XCTAssertEqual(values["proposalSeq"] as? Int, 12)
        XCTAssertEqual(values["version"] as? Int, 2)
        XCTAssertNil(result.audit(proposal(other), current: { live }))
        live = (scope, binding(), now.addingTimeInterval(1))
        XCTAssertFalse(result.valid(current: { live }))
        live = (scope, binding(seq: 5), now)
        XCTAssertNil(result.audit(proposal(selected), current: { live }))
        live = nil
        XCTAssertFalse(result.valid(current: { live }))

        let kept = try packet(3, end: 1700000000, decision: "keep")
        live = (scope, binding(), now)
        let late = try XCTUnwrap(Survey.candidates(scope: scope, now: now, current: { live },
            read: { kept }) { _, _ in [selected] })
        live = (scope, binding(), now.addingTimeInterval(PhoneCacheDesk.searchPause))
        XCTAssertNil(late.audit(proposal(selected), current: { live }))
    }

    func testUnboundProjectDoesNotReachTheSource() {
        let old = PhoneCacheOffer.Scope(registration: scope.registration, root: scope.root, revision: 9)
        XCTAssertNil(Survey.candidates(scope: old, now: now, current: { (old, self.binding(), self.now) },
            read: { XCTFail(); return nil }, classify: { _, _ in XCTFail(); return [] }))
    }

    func testRejectOtherSurveyClock() throws {
        let data = try packet()
        for t in [now.addingTimeInterval(-1), now.addingTimeInterval(1), Date(timeIntervalSince1970: .nan)] {
            XCTAssertNil(Survey.candidates(scope: scope, now: t, current: { (scope, binding(), t) },
                read: { data }, classify: { _, _ in XCTFail(); return [] }))
        }
    }
}

final class CacheSurveyRuleTests: XCTestCase {
    private func read(_ text: String) throws -> CacheSurveyRule {
        try JSONDecoder().decode(CacheSurveyRule.self, from: Data(text.utf8))
    }

    func testAgeOnlyNarrowsAlreadyEligibleCandidates() throws {
        let trial = try read(#"{"device":"A","key":"cache.min_idle_days","version":2,"days":3,"at":1}"#)
        let base = try read(#"{"device":"A","key":"cache.min_idle_days","version":1,"days":7,"at":1}"#)
        for (filter, age) in [(trial, 259200), (base, 604800)] {
            XCTAssertTrue(filter.includes(device: "A", now: 1, ready: true, idleSeconds: age))
            XCTAssertFalse(filter.includes(device: "A", now: 1, ready: true, idleSeconds: age - 1))
            XCTAssertFalse(filter.includes(device: "A", now: 1, ready: false, idleSeconds: age))
            XCTAssertFalse(filter.includes(device: "A", now: 1, ready: true, idleSeconds: nil))
            XCTAssertFalse(filter.includes(device: "B", now: 1, ready: true, idleSeconds: age))
            XCTAssertFalse(filter.includes(device: "A", now: 2, ready: true, idleSeconds: age))
        }
    }

    func testOnlyTheTwoSurveyVersionsCanBeRead() {
        XCTAssertEqual(TeamRuleKey.allCases.map(\.rawValue), ["cache.min_idle_days"])
        for raw in [
            #"{"device":"A","key":"budget","version":2,"days":3,"at":1}"#,
            #"{"device":"A","key":"cache.min_idle_days","version":1,"days":3,"at":1}"#,
            #"{"device":"A","key":"cache.min_idle_days","version":2,"days":2,"at":1}"#,
            #"{"device":"A","key":"cache.min_idle_days","version":2,"days":3,"at":1,"access":true}"#,
        ] {
            XCTAssertThrowsError(try read(raw))
        }
    }
}
