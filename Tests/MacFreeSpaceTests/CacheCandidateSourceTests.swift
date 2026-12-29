import XCTest
import Foundation
import MacLoungeKit
@testable import MacFreeSpace

final class CacheCandidateSourceTests: XCTestCase {
    private typealias Source = CacheCandidateSource
    private let root = URL(fileURLWithPath: "/synthetic/p", isDirectory: true)
    private let date = Date(timeIntervalSince1970: 1_700_000_000)
    private let volume = UUID(), epoch = UUID()
    private let file: DurableFile = {
        let folder = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        return DurableFile(url: folder.appendingPathComponent(UUID().uuidString))
    }()

    private func stamp(sequence: UInt64 = 42, mac: String = "M", registration: String = "P",
                       revision: Int = 3, rule: String = "r1", disk: UUID? = nil,
                       consent: UUID? = nil, time: Date? = nil) -> Source.Stamp {
        let scope = PhoneCacheOffer.Scope(registration: registration, root: root, revision: revision)
        let reading = CacheAccumulation.Reading(deviceID: mac, sequence: sequence,
                                                measuredAt: time ?? date, scope: scope)
        return .init(reading: reading, volume: disk ?? volume, consentEpoch: consent ?? epoch, ruleRevision: rule)
    }

    private func candidate(_ name: String, bytes: Int64 = 8192,
                           status: CacheCandidate.Status = .ready, project: String = "/synthetic/p") -> CacheCandidate {
        let item = ResultFile(name: name, kind: .other, allocated: bytes, fingerprint: "fp-" + name,
                              modified: date.addingTimeInterval(-3600), shared: false, wellFormed: false)
        let home = root.path + "/.build"
        let cache = BuildCache(home: home, project: project, tool: .swiftPM, part: .intermediates,
                               items: [item], folders: [home + "/" + name])
        return CacheCandidate(cache: cache, status: status, regenerated: false)
    }

    private func proof(_ sample: Source.Stamp, _ rows: [CacheCandidate],
                       ref: String? = nil, disk: UUID? = nil, capacity: UInt64? = 819200,
                       complete: Bool = true, project: String = "P") -> Source.Survey {
        .init(stamp: sample, reference: ref ?? String(sample.reading.sequence), project: project, projectPath: root.path,
              capacity: capacity, complete: complete, rows: rows.map {
            let id = $0.cache.items[0].name
            return (disk ?? sample.volume, CacheAccumulation.Observation(reading: sample.reading, id: id,
                    candidate: $0, evidenceRef: "e" + id, idle: true, reproducible: true))
        })
    }

    private func source(_ live: Source.Stamp?, _ confirmation: Source.Survey?,
                        store: DurableFile? = nil) -> Source {
        Source(file: store ?? file, current: { _, _ in live }, survey: { _, _ in confirmation })
    }

    func testF01PersistsOnlyOnceAcrossRepeatedAndReopenedSource() throws {
        let sample = stamp()
        let rows = [candidate("a"), candidate("b", bytes: 4096), candidate("a")]
        let confirmation = proof(sample, rows)
        try prime(rows)
        let initial = source(sample, confirmation)
        let result = try XCTUnwrap(initial.record(rows, for: sample, selected: { true }))
        XCTAssertEqual(result.items.map(\.id), ["a", "b"])
        XCTAssertEqual(result.items.map(\.evidenceRef), ["ea", "eb"])
        XCTAssertEqual(result.allocatedBytes, 12288)
        let data = try XCTUnwrap(file.read())
        XCTAssertNil(try initial.record(rows, for: sample, selected: { true }))
        XCTAssertNil(try source(sample, confirmation).record(rows, for: sample, selected: { true }))
        XCTAssertEqual(try file.read(), data)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("synthetic"))
    }

    func testRuleProofRevisionVolumeAndTimestampAreRequired() throws {
        let rows = [candidate("a")]
        let absent = stamp(rule: "")
        let invalid = stamp(time: Date(timeIntervalSince1970: .infinity))
        for sample in [absent, invalid] {
            let s = source(sample, proof(sample, rows))
            XCTAssertNil(try s.record(rows, for: sample, selected: { true }))
        }
        let sample = stamp()
        let s = source(sample, nil)
        XCTAssertNil(s.start(sample.reading.scope, at: date.addingTimeInterval(1)))
        XCTAssertNil(s.start(stamp(revision: 9).reading.scope, at: date))
        let noVolume = Source.Survey(stamp: sample, reference: "ref", project: "P", projectPath: root.path,
                                        capacity: 819200, complete: true,
                                            rows: [(nil, proof(sample, rows).rows[0].observation)])
        for invalid in [nil, noVolume, proof(sample, rows, ref: " "), proof(sample, rows, disk: UUID()),
                        proof(stamp(sequence: 43), rows), proof(sample, [candidate("a", bytes: 91)]),
                        proof(sample, []), proof(stamp(rule: "r2"), rows)] {
            XCTAssertNil(try source(sample, invalid).record(rows, for: sample, selected: { true }))
        }
        XCTAssertNil(try file.read())
    }

    func testSelectionRegistrationAndConsentAreCheckedEvenAcrossAnOffOnCycle() throws {
        let rows = [candidate("a")], s = stamp()
        let valid = proof(s, rows)
        let changed: [Source.Stamp?] = [nil, stamp(registration: "other"), stamp(revision: 4), stamp(disk: UUID()),
                                       stamp(consent: UUID()), stamp(mac: "other"), stamp(sequence: 43),
                                       stamp(time: date.addingTimeInterval(1)), stamp(rule: "next")]
        for live in changed {
            XCTAssertNil(try source(live, valid).record(rows, for: s, selected: { true }))
        }
        let src = source(s, valid)
        var checks = 0
        XCTAssertNil(try src.record(rows, for: s) {
            checks += 1
            return checks == 1
        })
        XCTAssertNil(try file.read())
        try prime(rows)
        XCTAssertNotNil(try src.record(rows, for: s, selected: { true }))
    }

    func testKeepAndProtectionOverrideEvidenceAndConflictsAreNotCounted() throws {
        let s = stamp()
        for reason in [CacheCandidate.Reason.activeWork, .confirmedActivity, .openFiles, .unchecked,
                       .recentlyChanged, .uniqueSource, .holdsResults, .shared] {
            let rows = [candidate("a"), candidate("a", status: .keep([reason]))]
            XCTAssertNil(try source(s, proof(s, rows)).record(rows, for: s, selected: { true }))
        }
        for name in ["maclounge", "AgentCottage", "_work", "actions-runner"] {
            let rows = [candidate("x", project: "/synthetic/" + name)]
            XCTAssertNil(try source(s, proof(s, rows)).record(rows, for: s, selected: { true }))
        }
        let held = [candidate("a", status: .keep([.confirmedActivity]))]
        XCTAssertNil(try source(s, proof(s, [candidate("a")])).record(held, for: s, selected: { true }))
        XCTAssertNil(try file.read())
    }

    func testDamagedCursorAndFailedSaveAreNeverPublished() throws {
        let rows = [candidate("a")], s = stamp()
        let bad = Data("broken".utf8)
        try file.write(bad)
        XCTAssertThrowsError(try source(s, proof(s, rows)).record(rows, for: s, selected: { true }))
        XCTAssertEqual(try file.read(), bad)
        let long = UUID().uuidString + String(repeating: "x", count: 189)
        let failed = DurableFile(url: file.url.deletingLastPathComponent().appendingPathComponent(long))
        XCTAssertThrowsError(try source(s, proof(s, rows), store: failed).record(rows, for: s, selected: { true }))
        XCTAssertNil(try failed.read())
    }

    func testWithdrawalAtSaveBoundarySuppressesDeliveryAndReplay() throws {
        let rows = [candidate("x")], s = stamp()
        try prime(rows)
        let before = try file.read()
        let input = source(s, proof(s, rows))
        XCTAssertNil(try input.record(rows, for: s) {
            // The live selection is withdrawn as soon as this record becomes durable.
            (try? self.file.read()) == before
        })
        let saved = try XCTUnwrap(file.read())
        XCTAssertNil(try source(s, proof(s, rows)).record(rows, for: s, selected: { true }))
        XCTAssertEqual(try file.read(), saved)
    }

    func testDeviceCursorRejectsOldAndReboundSequence() throws {
        let rows = [candidate("a")]
        func record(_ s: Source.Stamp) throws -> CacheAccumulation.Proposal? {
            try source(s, proof(s, rows)).record(rows, for: s, selected: { true })
        }
        try prime(rows)
        XCTAssertNotNil(try record(stamp()))
        XCTAssertNil(try record(stamp(sequence: 41)))
        XCTAssertNil(try record(stamp(disk: UUID())))
        XCTAssertNil(try record(stamp(revision: 7)))
        try prime(rows, mac: "N")
        XCTAssertNotNil(try record(stamp(mac: "N")))
        XCTAssertNil(try record(stamp()))
        XCTAssertNil(try record(stamp(sequence: 43, time: date.addingTimeInterval(1))))
    }

    func testTwoCompleteReviewsAndTwoLowReviewsToRearm() throws {
        var shown = [UInt64]()
        for n: UInt64 in [1, 2, 2, 3, 4, 5, 6, 7, 8, 9] {
            let s = stamp(sequence: n, time: date.addingTimeInterval(900 * Double(n)))
            let rows = [candidate("a", bytes: [4, 6, 7].contains(n) ? 8191 : 8192)]
            let result = try source(s, proof(s, rows)).record(rows, for: s, selected: { true })
            if let result { shown.append(result.sequence) }
        }
        XCTAssertEqual(shown, [2, 9])
    }

    private func prime(_ rows: [CacheCandidate], mac: String = "M") throws {
        let a = stamp(sequence: 41, mac: mac, time: date.addingTimeInterval(-900))
        XCTAssertNil(try source(a, proof(a, rows)).record(rows, for: a, selected: { true }))
    }

    func testSpacingAndOnePercentUseExactBoundaries() throws {
        for seconds in [899, 900, 901] {
            for bytes: Int64 in [8191, 8192, 8193] {
                let rows = [candidate("a", bytes: bytes)]
                let id = "M\(seconds)-\(bytes)"
                let first = stamp(sequence: 1, mac: id)
                let last = stamp(sequence: 2, mac: id, time: date.addingTimeInterval(Double(seconds)))
                XCTAssertNil(try source(first, proof(first, rows)).record(rows, for: first, selected: { true }))
                let p = try source(last, proof(last, rows)).record(rows, for: last, selected: { true })
                XCTAssertEqual(p != nil, seconds >= 900 && bytes >= 8192)
            }
        }
    }

    func testGapMissingCapacityReboundClockAndIncompleteDoNotJoin() throws {
        let rows = [candidate("a")]
        for i in 0...10 {
            let m = "M\(i)"
            try prime(rows, mac: m)
            let b = stamp(sequence: i == 0 ? 43 : 42, mac: m, registration: i == 1 ? "Q" : "P",
                          revision: i == 2 ? 4 : 3, rule: i == 3 ? "r2" : "r1",
                          disk: i == 4 ? UUID() : volume, consent: i == 5 ? UUID() : epoch,
                          time: i == 6 ? date.addingTimeInterval(-950) : date)
            let p = proof(b, rows, ref: i == 7 ? "41" : nil, capacity: i == 8 ? nil : 819200,
                          complete: i != 9, project: i == 10 ? "Q" : "P")
            XCTAssertNil(try source(b, p).record(rows, for: b, selected: { true }))
        }
    }

    func testC4QuestionConsumesOnlyTheOverlappingEvent() throws {
        let rows = [candidate("a")]
        for name in ["a", "b"] {
            try prime(rows, mac: name)
            let b = stamp(mac: name)
            let p = try source(b, proof(b, rows)).record(rows, for: b, asked: candidate(name).cache, selected: { true })
            XCTAssertEqual(p != nil, name == "b")
            let c = stamp(sequence: 43, mac: name, time: date.addingTimeInterval(900))
            XCTAssertNil(try source(c, proof(c, rows)).record(rows, for: c, selected: { true }))
        }
    }

    func testIncompleteOrUnknownReviewCannotCountAsEmpty() throws {
        for i in 0...2 {
            let id = "M\(i)"
            var shown = [Int]()
            for n in 1...6 {
                let s = stamp(sequence: UInt64(n), mac: id, time: date.addingTimeInterval(Double(n * 900)))
                let rows = n == 3 || n == 4 ? (n == 4 && i == 1 ? [candidate("a", status: .keep([.unchecked]))] : [])
                    : [candidate("a")]
                let p = proof(s, rows, complete: n != 4 || i != 0)
                if try source(s, p).record(rows, for: s, selected: { true }) != nil { shown.append(n) }
            }
            XCTAssertEqual(shown, i == 2 ? [2, 6] : [2])
        }
    }

    func testProjectAndRoundedCapacityAndMissingActivity() throws {
        for i in 0...2 {
            let mac = "device-\(i)"
            let a = [candidate("a")]
            try prime(a, mac: mac)
            let b = stamp(mac: mac)
            let rows = i == 0 ? a + [candidate("b", project: "/synthetic/q")] : a
            let response = proof(b, rows, capacity: i == 1 ? 819201 : 819200)
            let answer = try source(b, response).record(rows, for: b, selected: { true })
            XCTAssertEqual(answer != nil, i >= 2)
            guard i >= 2 else { continue }
            for j in 1...4 {
                let sample = stamp(sequence: 42 + UInt64(j), mac: mac, time: date.addingTimeInterval(Double(j * 900)))
                let items = j < 3 ? [candidate("held", status: .keep([.activeWork]))] : a
                let result = try source(sample, proof(sample, items)).record(items, for: sample, selected: { true })
                XCTAssertNil(result)
            }
        }
    }
}
