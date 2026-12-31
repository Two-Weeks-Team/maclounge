import Foundation
import XCTest
@testable import MacFreeSpace

final class CacheMetricReceiptTests: XCTestCase {
    let offer = UUID(uuidString: "11111111-2222-4333-8444-5555555555AB")!
    let volume = UUID(uuidString: "21111111-2222-4333-8444-5555555555AB")!
    let other = UUID(uuidString: "31111111-2222-4333-8444-5555555555AB")!
    let decision = UUID(uuidString: "41111111-2222-4333-8444-5555555555AB")!
    let operation = UUID(uuidString: "51111111-2222-4333-8444-5555555555AB")!
    let scope = PhoneCacheOffer.Scope(registration: "private-key", root: URL(fileURLWithPath: "/synthetic", isDirectory: true),
                                      revision: 9, projectBinding: "private-binding")
    struct Saved: Encodable {
        let id: UUID
        let scope: PhoneCacheOffer.Scope
        let approve = true
        let target = "private-target"
        struct Root: Encodable { let path = "/synthetic"; let device = 1; let inode = 2 }
        let root = Root()
        let outcome: [String: [String: CacheReceipt]]
    }

    func record(_ mode: String) throws -> CacheRecord {
        let paths = mode == "two" ? ["/synthetic/a/build", "/synthetic/b/build"] : ["/synthetic/build"]
        let items = paths.map { ResultReceipt.Moved(original: $0, trashed: "/virtual" + $0, fingerprint: "private-print") }
        let r = CacheReceipt(cache: "private-cache", planned: paths, moved: items, allocated: 800, regenerated: true,
                             freeBefore: 70, freeAfter: 90, at: Date(timeIntervalSince1970: 101))
        let receipt = r.recordingVolumes(offer: offer, pairs: items.map { item in
            (.init(path: item.original, fingerprint: item.fingerprint, volume: volume, freeBytes: 70),
             .init(path: item.trashed, fingerprint: item.fingerprint, volume: mode == "changed" ? other : volume, freeBytes: 90))
        })
        let saved = Saved(id: offer, scope: scope, outcome: ["moved": ["_0": receipt]])
        let data = try CacheMoveBridge.encode(saved, plan: nil)
        let json: [String: Any] = ["version": 1, "cleaned": [], "phoneResults": [offer.uuidString: data.base64EncodedString()]]
        var book = try JSONDecoder().decode(CacheRecord.self, from: JSONSerialization.data(withJSONObject: json))
        book.hostSequence = 9
        let start = CacheHostStamp(at: Date(timeIntervalSince1970: 100), sequence: 9)
        book.recordMoveTime(offer: offer, proposed: mode == "noProposal" ? nil : start, finished: Date(timeIntervalSince1970: 110))
        if mode == "legacy" { book.hostStamps = nil }
        if ["move", "legacy", "noProposal"].contains(mode) { return book }
        var progress = CacheRecord.ReturnProgress(generation: 1, finished: [0])
        if ["restored", "overlap"].contains(mode) {
            let stamp = book.nextStamp(at: Date(timeIntervalSince1970: 115))
            book.hostStamps?[offer.uuidString]?.restored = [0: try XCTUnwrap(stamp)]
        }
        if mode != "restored" {
            func reading(_ phase: String, _ at: Double, _ bytes: Int) -> [String: Any] {
                ["operation": operation.uuidString, "offer": offer.uuidString, "index": 0,
                 "volume": (mode == "wrongVolume" && phase == "after" ? other : volume).uuidString,
                 "phase": phase, "at": at, "bytes": bytes]
            }
            var value: [String: Any] = ["decision": decision.uuidString, "operation": operation.uuidString,
                "offer": offer.uuidString, "index": mode == "wrongItem" ? 1 : 0, "volume": volume.uuidString,
                "decidedAt": 120.25, "state": "completed", "completedAt": 130.5,
                "before": reading("before", 121, 100), "after": reading("after", 131, mode == "zero" ? 100 : 110)]
            if mode == "missing" { value["after"] = nil }
            if ["cancelled", "unknown"].contains(mode) {
                value["state"] = mode
                value["completedAt"] = nil
                value["after"] = nil
                if mode == "cancelled" { progress.finished = [] }
            }
            if mode == "pending" { progress.inFlight = [0] }
            let result = try JSONDecoder().decode(PhoneCacheSecondChoice.Outcome.self,
                                                  from: JSONSerialization.data(withJSONObject: value))
            progress.secondChoices = [decision: result]
        }
        book.phoneReturns = [offer.uuidString: progress]
        return book
    }

    func testRejectsFractionalAndUnorderableLedgerStamps() throws {
        for name in ["proposed", "moved", "restored", "saturated"] {
            var book = try record("restored")
            let time = Date(timeIntervalSince1970: 115.25)
            switch name {
            case "proposed":
                book.hostStamps?[offer.uuidString]?.proposed = .init(at: time - 15, sequence: 9)
            case "moved":
                book.hostStamps?[offer.uuidString]?.moved = .init(at: time - 5, sequence: 10)
            case "restored":
                book.hostStamps?[offer.uuidString]?.restored = [0: .init(at: time, sequence: 11)]
            default:
                book.hostSequence = Int.max
            }
            XCTAssertNil(book.metricReceipt(offer: offer, target: "private-target", current: { scope }), name)
        }
    }

    func testStoredFacts() throws {
        let book = try record("done")
        let times = book.hostTimes(offer: offer, target: "private-target", revision: 9, registration: scope.registration)
        let sample = try XCTUnwrap(book.sample(offer: offer, target: "private-target", current: scope))
        let d3 = try XCTUnwrap(book.phoneReturns?[offer.uuidString]?.secondChoices?[decision])
        XCTAssertEqual(times?.moved?.sequence, 10)
        XCTAssertEqual(times?.moved?.at.timeIntervalSince1970, 110)
        XCTAssertEqual(d3.deltaBytes, 10)
        XCTAssertEqual(sample.allocatedBytes, 800)
        print("C4 sample", String(decoding: try JSONEncoder().encode(sample), as: UTF8.self),
              "C4 host", times!.moved!.sequence, "D3 saved delta", d3.deltaBytes!)
    }

    func testScope() throws {
        let book = try record("done")
        var calls = 0
        XCTAssertNil(book.metricReceipt(offer: offer, target: "private-target", current: {
            calls += 1
            return calls == 1 ? scope : nil
        }))
        for other in [PhoneCacheOffer.Scope(registration: "different", root: scope.root, revision: 9, projectBinding: "private-binding"),
                      .init(registration: scope.registration, root: scope.root, revision: 9, projectBinding: "different")] {
            XCTAssertNil(book.metricReceipt(offer: offer, target: "private-target", current: { other }))
        }
        XCTAssertNil(book.metricReceipt(offer: offer, target: "different", current: { scope }))
    }

    func testReloadAndTransfer() throws {
        for mode in ["move","noProposal","legacy","restored","overlap","two","done","changed","wrongItem",
                     "wrongVolume","pending","missing","unknown","cancelled","zero"] {
            let book = try record(mode)
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            let reopened = try dec.decode(CacheRecord.self, from: enc.encode(book))
            func export(_ b: CacheRecord) throws -> Data {
                try enc.encode(XCTUnwrap(b.metricReceipt(offer: offer, target: "private-target", current: { scope })))
            }
            let data = try export(reopened)
            XCTAssertEqual(data, try export(book), mode)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["empty"] != nil, ["done", "zero"].contains(mode), mode)
            XCTAssertEqual(json["restored"] != nil, mode == "restored", mode)
            if mode == "missing" { XCTAssertEqual(json["secondState"] as? String, "completed") }
            if mode == "cancelled" { XCTAssertEqual(json["secondState"] as? String, "cancelled") }
            if mode == "pending" { XCTAssertEqual(json["secondState"] as? String, "unknown") }
            XCTAssertFalse(["private", "synthetic", "virtual"].contains(where: String(decoding: data, as: UTF8.self).contains))
            if let out = ProcessInfo.processInfo.environment["C8_OUT"] {
                try data.write(to: URL(fileURLWithPath: out).appendingPathComponent(mode + ".json"))
            }
        }
    }
}
