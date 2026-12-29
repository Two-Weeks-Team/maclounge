import Foundation
import XCTest
@testable import MacFreeSpace

final class PhoneCacheVolumeTests: XCTestCase {
  func testMoveReceiptRetainsRowMeasurementsAcrossReopen() throws {
    // Two different volumes. Neither the aggregate nor the moved size identifies either row.
    let data = Data(#"""
    {"cache":"c","planned":["/A","/B"],"allocated":800,"regenerated":false,"at":100,
     "moved":[{"original":"/A","trashed":"/X","fingerprint":"f"},
              {"original":"/B","trashed":"/Y","fingerprint":"g"}],
     "volumeEvidence":{
      "0":{"offer":"AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA","index":0,
        "before":{"path":"/A","fingerprint":"f","volume":"11111111-1111-1111-1111-111111111111","freeBytes":9},
        "after":{"path":"/X","fingerprint":"f","volume":"11111111-1111-1111-1111-111111111111","freeBytes":9}},
      "1":{"offer":"AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA","index":1,
        "before":{"path":"/B","fingerprint":"g","volume":"22222222-2222-2222-2222-222222222222","freeBytes":80},
        "after":{"path":"/Y","fingerprint":"g","volume":"22222222-2222-2222-2222-222222222222","freeBytes":76}}}}
    """#.utf8)
    let reopened = try JSONDecoder().decode(CacheReceipt.self, from: data)
    let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(reopened)) as? NSDictionary
    let input = try JSONSerialization.jsonObject(with: data) as? NSDictionary
    print("moved", reopened.moved.count, "retained", (obj?["volumeEvidence"] as? NSDictionary)?.count ?? 0)
    XCTAssertEqual(obj, input)
  }

  private typealias R = CacheReceipt.Reading
  private typealias Item = ResultReceipt.Moved
  private let offer = UUID()
  private let a = UUID(), b = UUID()
  private let x = Item(original: "/A", trashed: "/X", fingerprint: "f")
  private let y = Item(original: "/B", trashed: "/Y", fingerprint: "g")

  private func sample(_ path: String, _ volume: UUID, _ bytes: Int64, _ fingerprint: String = "f") -> R {
    R(path: path, fingerprint: fingerprint, volume: volume, freeBytes: bytes)
  }

  private func moved(_ items: [Item], read: CacheReceipt.VolumeReader) throws -> CacheReceipt {
    var calls = 0
    let mover: ResultCleanup.Mover = { url in
      let row = items[calls]
      XCTAssertEqual(url.path, row.original)
      calls += 1
      return URL(fileURLWithPath: row.trashed, isDirectory: true)
    }
    var pairs = [(R?, R?)]()
    for row in items {
      let prior = read(row.original)
      let result = try mover(URL(fileURLWithPath: row.original, isDirectory: true))
      pairs.append((prior, read(result.path)))
    }
    XCTAssertEqual(calls, items.count)
    let receipt = CacheReceipt(cache: "c", planned: items.map(\.original), moved: items, allocated: 800,
                               regenerated: false, freeBefore: nil, freeAfter: nil, at: Date(timeIntervalSince1970: 123))
    return receipt.recordingVolumes(offer: offer, pairs: pairs)
  }

  // Real Saved/CacheRecord decoding, including the nested Data field. No disk, registration or Root lookup.
  private func reopen(_ receipt: CacheReceipt) throws -> CacheRecord {
    let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt))
    let saved: [String: Any] = [
      "id": offer.uuidString, "target": "T", "approve": true,
      "scope": ["registration": "P", "root": "file:///synthetic/", "revision": 4] as [String: Any],
      "root": ["path": "/synthetic", "device": 7, "inode": 9] as [String: Any],
      "outcome": ["moved": ["_0": body]]
    ]
    let bytes = try JSONSerialization.data(withJSONObject: saved)
    let data = try JSONSerialization.data(withJSONObject: [
      "version": 1, "cleaned": [], "phoneResults": [offer.uuidString: bytes.base64EncodedString()]
    ] as [String: Any])
    let record = try JSONDecoder().decode(CacheRecord.self, from: data)
    return try JSONDecoder().decode(CacheRecord.self, from: JSONEncoder().encode(record))
  }

  func testSingleMoveChangeIsNotAllocatedOrReclaimed() throws {
    for n: Int64 in [8, 10, 13] {
      let receipt = try moved([x]) { self.sample($0, self.a, $0 == "/A" ? 10 : n) }
      let row = try XCTUnwrap(receipt.measurement(offer: offer, index: 0))
      XCTAssertEqual(row.change, n - 10)
      XCTAssertEqual(receipt.measuredChange, row.change)
      XCTAssertEqual(receipt.allocated, 800)
      XCTAssertNil(receipt.measurement(offer: UUID(), index: 0))
      XCTAssertNil(receipt.measurement(offer: offer, index: -1))
      XCTAssertNil(receipt.measurement(offer: offer, index: 1))
    }
  }

  func testMixedVolumesReopenAndRecheckExactRow() throws {
    let r = try moved([x, y]) { path in
      switch path {
      case "/A", "/X": return self.sample(path, self.a, 12)
      default: return self.sample(path, self.b, path == "/B" ? 41 : 40, "g")
      }
    }
    XCTAssertNil(r.measuredChange)
    XCTAssertNil(r.freeBefore)
    XCTAssertNil(r.freeAfter)
    let record = try reopen(r)
    let saved = try XCTUnwrap(PhoneCacheOffer.returnSource(in: record, id: offer, target: "T", revision: 4, registration: "P"))
    XCTAssertEqual(saved.receipt, r)
    XCTAssertEqual(saved.receipt.measurement(offer: offer, index: 0)?.change, 0)
    XCTAssertEqual(saved.receipt.measurement(offer: offer, index: 1)?.change, -1)
    for (i, item) in [x, y].enumerated() {
      let volume = i == 0 ? a : b
      XCTAssertEqual(record.currentMoveVolume(offer: offer, target: "T", revision: 4, registration: "P",
                                               index: i, item: item) { path in
        XCTAssertEqual(path, item.trashed)
        return self.sample(path, volume, 99, item.fingerprint)
      }, volume)
    }
  }

  func testChangedOrUnavailableSamplesKeepMoveWithoutInventingBytes() throws {
    let prior = sample("/A", a, 7)
    let after = sample("/X", a, 0)
    let cases: [(R?, R?)] = [(nil, after), (prior, nil), (nil, nil), (prior, sample("/X", b, 7)),
      (prior, sample("/Y", a, 7)), (prior, sample("/X", a, -1)), (prior, sample("/X", a, 7, "other")),
      (sample("/A", a, 4, "other"), after), (sample("/B", a, 7), after), (after, prior)]
    for pair in cases {
      let r = try moved([x]) { $0 == "/A" ? pair.0 : pair.1 }
      XCTAssertEqual(r.moved, [x])
      XCTAssertNil(r.measurement(offer: offer, index: 0))
      XCTAssertNil(r.measuredChange)
      XCTAssertNil(r.volumeEvidence)
    }
  }

  func testMissingFirstPairDoesNotShiftSecond() throws {
    var r = try moved([x, y]) { $0 == "/A" ? nil : self.sample($0, self.b, 0, "g") }
    XCTAssertNil(r.measurement(offer: offer, index: 0))
    XCTAssertEqual(r.measurement(offer: offer, index: 1)?.change, 0)
    let row = try XCTUnwrap(r.volumeEvidence?[1])
    r.volumeEvidence = [0: row]
    XCTAssertNil(r.measurement(offer: offer, index: 0))
    r.volumeEvidence = [1: .init(offer: offer, index: 1, before: row.before, after: sample("/Y", a, 50, "g"))]
    XCTAssertNil(r.measurement(offer: offer, index: 1))
  }

  func testOldReceiptNeverUpgradesHomeMeasurements() throws {
    let old = CacheReceipt(cache: "c", planned: [x.original], moved: [x], allocated: 800,
                           regenerated: false, freeBefore: 50, freeAfter: 60, at: Date(timeIntervalSince1970: 123))
    let record = try reopen(old)
    let r = try XCTUnwrap(PhoneCacheOffer.returnSource(in: record, id: offer, target: "T", revision: 4, registration: "P"))
    XCTAssertEqual(r.receipt.measuredChange, 10)
    XCTAssertNil(r.receipt.measurement(offer: offer, index: 0))
    XCTAssertNil(record.currentMoveVolume(offer: offer, target: "T", revision: 4, registration: "P",
                                         index: 0, item: x) { _ in XCTFail("no historical proof"); return nil })
  }

  func testWrongOfferScopeOrRowNeverProbes() throws {
    let record = try reopen(moved([x]) { self.sample($0, self.a, 0) })
    func reject(_ id: UUID, _ target: String, _ registration: String, _ revision: Int, _ item: Item) {
      XCTAssertNil(record.currentMoveVolume(offer: id, target: target, revision: revision, registration: registration,
                                           index: 0, item: item) { _ in XCTFail("wrong source"); return nil })
    }
    reject(UUID(), "T", "P", 4, x)
    reject(offer, "other", "P", 4, x)
    reject(offer, "T", "Q", 4, x)
    reject(offer, "T", "P", 5, x)
    reject(offer, "T", "P", 4, y)
  }

  func testChangedLiveObjectEvenWithSameFreeBytes() throws {
    let record = try reopen(moved([x]) { self.sample($0, self.a, 1) })
    let cases: [R?] = [nil, sample("/X", b, 1), sample("/X", a, 1, "other"), sample("/Y", a, 1)]
    for live in cases {
      XCTAssertNil(record.currentMoveVolume(offer: offer, target: "T", revision: 4, registration: "P",
                                           index: 0, item: x) { _ in live })
    }
  }

  func testReturnClosesOnlyThatRowEvenAfterReopen() throws {
    let r = try moved([x, y]) { self.sample($0, self.a, 8, ["/A", "/X"].contains($0) ? "f" : "g") }
    var record = try reopen(r)
    for finished in [false, true] {
      record.phoneReturns = [offer.uuidString: .init(generation: 1, inFlight: finished ? [] : [0],
                                                    finished: finished ? [0] : [])]
      let saved = try JSONDecoder().decode(CacheRecord.self, from: JSONEncoder().encode(record))
      XCTAssertNil(saved.currentMoveVolume(offer: offer, target: "T", revision: 4, registration: "P",
                                          index: 0, item: x) { path in
        XCTFail("should not re-read restored or claimed item")
        return self.sample(path, self.a, 8)
      })
      XCTAssertEqual(saved.currentMoveVolume(offer: offer, target: "T", revision: 4, registration: "P",
                                            index: 1, item: y) { self.sample($0, self.a, 0, "g") }, a)
      let history = PhoneCacheOffer.returnSource(in: saved, id: offer, target: "T", revision: 4, registration: "P")
      XCTAssertEqual(history?.receipt.measurement(offer: offer, index: 0)?.change, 0)
    }
  }
}
