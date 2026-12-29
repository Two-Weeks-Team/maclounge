import Foundation
import XCTest
@testable import MacFreeSpace

final class CacheAccumulationTests: XCTestCase {
    private typealias Sample = CacheAccumulation.Reading
    private typealias Row = CacheAccumulation.Observation
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private var policy = CacheAccumulation()

    private func sample(_ mac: String = "M", seq: UInt64 = 42, registration: String = "P",
                        revision: Int = 3, time: Date? = nil) -> Sample {
        let scope = PhoneCacheOffer.Scope(registration: registration,
                                         root: URL(fileURLWithPath: "/synthetic", isDirectory: true), revision: revision)
        return Sample(deviceID: mac, sequence: seq, measuredAt: time ?? now, scope: scope)
    }

    private func row(_ id: String = "a", _ ref: String? = "ea", bytes: Int64 = 8192,
                     part: BuildCache.Part = .moduleCache, folder: String? = nil, fingerprint: String? = nil,
                     status: CacheCandidate.Status = .ready, kind: ResultFile.Kind = .other,
                     shared: Bool = false, idle: Bool? = true, reproducible: Bool? = true,
                     reading: Sample? = nil, modified: Date? = nil) -> Row {
        let home = "/synthetic/.build"
        let file = ResultFile(name: id, kind: kind, allocated: bytes, fingerprint: fingerprint ?? "fp-" + id,
                              modified: modified ?? now.addingTimeInterval(-3600), shared: shared, wellFormed: false)
        let cache = BuildCache(home: home, project: "/synthetic", tool: .swiftPM, part: part, items: [file],
                               folders: [folder ?? home + "/" + id])
        return Row(reading: reading ?? sample(), id: id,
                   candidate: CacheCandidate(cache: cache, status: status, regenerated: false),
                   evidenceRef: ref, idle: idle, reproducible: reproducible)
    }

    private func proposal(_ rows: [Row], at stamp: Sample? = nil) -> CacheAccumulation.Proposal? {
        let live = stamp ?? sample()
        return policy.propose(rows, confirmed: live, current: { live })
    }

    func testF01OneQuestionWithTwoDistinctAllocationsAndEvidence() throws {
        let a = row(), b = row("b", "eb", bytes: 4096, part: .intermediates)
        let result = try XCTUnwrap(proposal([a, b, a, row("c", "ec", bytes: 32768, status: .keep([.openFiles]))]))
        XCTAssertEqual(result.items.map(\.id), ["a", "b"])
        XCTAssertEqual(result.items.map(\.evidenceRef), ["ea", "eb"])
        XCTAssertEqual(result.items.map(\.allocatedBytes), [8192, 4096])
        XCTAssertEqual(result.allocatedBytes, 12288)
        XCTAssertEqual(result.deviceID, "M")
        XCTAssertEqual(result.sequence, 42)
        XCTAssertEqual(result.measuredAt, now)
        XCTAssertNil(proposal([b, a]))
    }

    func testF02MissingProofAndUnknownInputsCannotQualifyEvenWhenReady() {
        let missing = Row(reading: sample(), id: "w", candidate: nil, evidenceRef: "ew", idle: true, reproducible: true)
        let cases = [missing, row("u", nil), row("v", "ev", reproducible: nil), row(idle: nil),
                     row(idle: false), row(reproducible: false), row("a", " "), row("", "ea"), row(fingerprint: "")]
        for value in cases { XCTAssertNil(proposal([value])) }
    }

    func testF03F04QuietOrUnconfirmedIsNotAccumulationRegardlessOfSize() {
        let items = [row(bytes: .max)]
        XCTAssertNil(policy.propose(items, confirmed: nil, current: { self.sample() }))
        XCTAssertNil(policy.propose(items, confirmed: sample(), current: { nil }))
        XCTAssertNotNil(proposal([row(bytes: 1)]))
    }

    func testEveryExistingKeepReasonWinsOverExternalClaims() {
        let reasons: [CacheCandidate.Reason] = [.recentlyChanged, .openFiles, .activeWork, .unchecked, .shared,
                                                .uniqueSource, .holdsResults, .confirmedActivity]
        for reason in reasons {
            XCTAssertNil(proposal([row(status: .keep([reason]))]), "\(reason)")
        }
        for kind in [ResultFile.Kind.log, .result, .video, .recording] {
            XCTAssertNil(proposal([row(kind: kind)]))
        }
        XCTAssertNil(proposal([row(shared: true)]))
    }

    func testConflictingRowsExcludeTheWholeIDBeforeFilteringInEitherOrder() {
        let a = row(), b = row("b", "eb")
        for conflict in [row(bytes: 4096), row("a", nil), row("a", "other"), row(fingerprint: "changed"),
                         row(status: .keep([.activeWork])), row(idle: nil), row(reproducible: false)] {
            for values in [[a, conflict, b], [conflict, b, a]] {
                var fresh = CacheAccumulation()
                let result = fresh.propose(values, confirmed: sample(), current: { self.sample() })
                XCTAssertEqual(result?.items.map(\.id), ["b"])
                XCTAssertEqual(result?.allocatedBytes, 8192)
            }
        }
    }

    func testAliasCannotCountOneFolderOrProofTwice() {
        XCTAssertNil(proposal([row(), row("b", "eb", folder: "/synthetic/.build/a")]))
        XCTAssertNil(proposal([row(), row("b", "eb", folder: "/synthetic/.build/a/child")]))
        XCTAssertNil(proposal([row(), row("b", "ea")]))
        XCTAssertNil(proposal([row(folder: "/synthetic-other/a")]))
        XCTAssertNil(proposal([row(folder: "/synthetic/.build/../a")]))
    }

    func testMissingOrMixedDeviceAndChoiceCannotSupplyEvidence() {
        for stale in [sample("other"), sample(seq: 41), sample(registration: "Q"),
                      sample(revision: 4), sample(time: now.addingTimeInterval(-1))] {
            XCTAssertNil(proposal([row(reading: stale)]))
            XCTAssertNil(policy.propose([row()], confirmed: sample(), current: { stale }))
        }
        let missing = sample("")
        XCTAssertNil(proposal([row(reading: missing)], at: missing))
        XCTAssertNil(proposal([row("a", "/private/file")]))
    }

    func testWithdrawalDuringProjectionDoesNotPublishOrConsume() {
        var calls = 0
        let live = sample()
        XCTAssertNil(policy.propose([row()], confirmed: live) {
            calls += 1
            return calls == 1 ? live : nil
        })
        XCTAssertEqual(calls, 2)
        XCTAssertNotNil(proposal([row()]))
    }

    func testReplayAndOutOfOrderAfterReloadDoNotHideAnotherMac() throws {
        XCTAssertNotNil(proposal([row()]))
        policy = try JSONDecoder().decode(CacheAccumulation.self, from: JSONEncoder().encode(policy))
        XCTAssertNil(proposal([row()]))
        let old = sample(seq: 41), other = sample("other"), next = sample(seq: 43)
        XCTAssertNil(proposal([row(reading: old)], at: old))
        XCTAssertNotNil(proposal([row(reading: other)], at: other))
        XCTAssertNotNil(proposal([row(reading: next)], at: next))
    }

    func testUnrepresentableAllocationNeverWrapsOrMakesAPartialTotal() {
        XCTAssertNil(proposal([row(bytes: -1)]))
        XCTAssertNil(proposal([row(bytes: .max), row("b", "eb")]))
        XCTAssertEqual(proposal([row(bytes: .max)])?.allocatedBytes, .max)
    }

    func testTwoAliasesForTheSameFileIdentityDoNotDoubleCount() {
        XCTAssertNil(proposal([row(), row("b", "eb", fingerprint: "fp-a")]))
    }

    func testMultiFolderAllocationAndIntraCandidateConflicts() throws {
        let a = row(), b = row("b", "eb", bytes: 4096)
        let x = try XCTUnwrap(a.candidate?.cache), y = try XCTUnwrap(b.candidate?.cache)
        func grouped(_ files: [ResultFile]) -> Row {
            let cache = BuildCache(home: x.home, project: x.project, tool: x.tool, part: x.part,
                                   items: files, folders: x.folders + y.folders)
            return Row(reading: sample(), id: "group", candidate: CacheCandidate(cache: cache, status: .ready,
                       regenerated: true), evidenceRef: "eg", idle: true, reproducible: true)
        }
        XCTAssertNil(proposal([grouped(x.items)]))
        XCTAssertNil(proposal([grouped(x.items + x.items)]))
        let huge = try XCTUnwrap(row(bytes: .max).candidate?.cache)
        XCTAssertNil(proposal([grouped(huge.items + y.items)]))
        let result = try XCTUnwrap(proposal([grouped(x.items + y.items)]))
        XCTAssertEqual(result.items.count, 1)
        XCTAssertEqual(result.allocatedBytes, 12288)
    }

    func testUnusableRegistrationAndMissingMetadataAreHeld() {
        let invalid = sample(registration: " ")
        XCTAssertNil(proposal([row(reading: invalid)], at: invalid))
        XCTAssertNil(proposal([row(fingerprint: " ")]))
        XCTAssertNil(proposal([row(modified: .distantPast)]))
        XCTAssertNil(proposal([row(modified: now.addingTimeInterval(1))]))
    }
}
