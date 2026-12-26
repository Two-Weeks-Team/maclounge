import Foundation
import XCTest
@testable import MacFreeSpace

final class CacheSystemMeasureTests: XCTestCase {
    private typealias Action = PhoneCacheSecondChoice.Action
    private typealias IO = CacheSystemMeasure.IO
    private let volume = UUID(), offer = UUID(), operation = UUID()
    private var root: URL!
    private var source: String { root.appendingPathComponent("source", isDirectory: true).path }
    private var destination: String { root.appendingPathComponent("renamed", isDirectory: true).path }

    override func setUpWithError() throws {
        let tmp = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
        let base = try XCTUnwrap(BuildCaches.realRoot(URL(fileURLWithPath: tmp, isDirectory: true)))
        root = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        for path in [source, destination] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
    }

    private func action(_ index: Int = 0, id: UUID? = nil, proposal: UUID? = nil,
                        fingerprint: String = "item", uuid: UUID? = nil) -> Action {
        Action(operation: id ?? operation, offer: proposal ?? offer, index: index,
               item: .init(original: source, trashed: destination, fingerprint: fingerprint),
               volume: (uuid ?? volume).uuidString)
    }

    private func fixed(_ before: Int64? = 10, _ after: Int64? = 16) -> IO {
        var io = IO()
        io.volume = { [volume] _ in volume }
        io.fingerprint = { _ in "item" }
        io.free = { _ in before }
        io.remaining = { _ in after }
        io.absent = { _, _ in true }
        return io
    }

    func testStandardDirectoryReading() throws {
        let reader = CacheSystemMeasure()
        var tools = PhoneCacheDesk.Tools(ledger: CacheLedger(url: root.appendingPathComponent("unused")),
                                         spent: SpentApprovals(url: root.appendingPathComponent("unused-spent")),
                                         confirm: { _ in false })
        tools.second = .init(readVolume: reader.readVolume, measure: reader.measure,
                             perform: { _ in XCTFail("Read only"); return nil })
        let a = try XCTUnwrap(tools.second?.readVolume(source))
        let b = try XCTUnwrap(tools.second?.readVolume(destination))
        XCTAssertEqual(a.volume, b.volume)
        XCTAssertNotEqual(a.fingerprint, b.fingerprint)
        for reading in [a, b] {
            let url = URL(fileURLWithPath: reading.path, isDirectory: true)
            let uuid = try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            XCTAssertEqual(reading.volume, uuid.flatMap(UUID.init(uuidString:)))
            XCTAssertEqual(reading.fingerprint, ResultBundles.describe(url).fingerprint)
            XCTAssertGreaterThanOrEqual(reading.freeBytes, 0)
        }
        let row = action(fingerprint: b.fingerprint, uuid: b.volume)
        let sample = try XCTUnwrap(reader.measure(row, .before))
        XCTAssertEqual(sample.volume, b.volume.uuidString)
        XCTAssertNil(reader.measure(row, .after), "The child still exists")
        XCTAssertNil(reader.readVolume(destination + "/missing"))
        print("real synthetic directories, bytes", a.freeBytes, b.freeBytes, sample.bytes)
    }

    func testRealPinnedCapacityWithOnlyAbsenceSimulated() throws {
        var io = IO()
        let lookup = io.absent
        io.absent = { fd, name in
            XCTAssertEqual(name, "renamed")
            XCTAssertFalse(lookup(fd, name))
            return lookup(fd, "never-created")
        }
        let reader = CacheSystemMeasure(io: io)
        let b = try XCTUnwrap(reader.readVolume(destination))
        let row = action(fingerprint: b.fingerprint, uuid: b.volume)
        let before = try XCTUnwrap(reader.measure(row, .before))
        let after = try XCTUnwrap(reader.measure(row, .after))
        XCTAssertEqual(before.volume, after.volume)
        XCTAssertGreaterThanOrEqual(after.bytes, 0)
        print("real descriptor, simulated absence, bytes", before.bytes, after.bytes)
    }

    func testMovePairsAreBoundToBothLocationsAndVolume() {
        let row = action().item
        let receipt = CacheReceipt(cache: "fixture", planned: [source], moved: [row], allocated: 700,
                                   regenerated: false, freeBefore: nil, freeAfter: nil, at: Date())
        func pair(_ io: IO) -> CacheReceipt.MoveVolume? {
            let reader = CacheSystemMeasure(io: io)
            return receipt.recordingVolumes(offer: offer, pairs: [(reader.readVolume(source),
                reader.readVolume(destination))]).measurement(offer: offer, index: 0)
        }
        var io = fixed()
        io.free = { $0.lastPathComponent == "source" ? 10 : 0 }
        XCTAssertEqual(pair(io)?.change, -10)
        io.free = { $0.lastPathComponent == "source" ? nil : 10 }
        XCTAssertNil(pair(io))
        io.free = { $0.lastPathComponent == "source" ? 10 : nil }
        XCTAssertNil(pair(io))
        io = fixed()
        let other = UUID()
        io.volume = { [volume] in $0.lastPathComponent == "source" ? volume : other }
        XCTAssertNil(pair(io))
        io = fixed()
        io.fingerprint = { $0.lastPathComponent }
        XCTAssertNil(pair(io))
    }

    func testUnknownOrChangingVolumeNeverFallsBack() {
        var io = fixed()
        io.volume = { _ in nil }
        XCTAssertNil(CacheSystemMeasure(io: io).readVolume(destination))
        io.volume = { _ in UUID() }
        XCTAssertNil(CacheSystemMeasure(io: io).readVolume(destination))
        XCTAssertNil(CacheSystemMeasure(io: fixed(-1)).readVolume(source))
        XCTAssertNil(CacheSystemMeasure(io: fixed(nil)).measure(action(), .before))
        XCTAssertNil(CacheSystemMeasure(io: fixed()).measure(action(uuid: UUID()), .before))
        XCTAssertNil(CacheSystemMeasure(io: fixed()).measure(action(fingerprint: "other"), .before))
    }

    func testAfterRequiresOriginalOperationOfferRowAndObject() throws {
        let reader = CacheSystemMeasure(io: fixed())
        XCTAssertNil(reader.measure(action(), .after))
        _ = try XCTUnwrap(reader.measure(action(), .before))
        for wrong in [action(1), action(id: UUID()), action(proposal: UUID()),
                      action(fingerprint: "old"), action(uuid: UUID())] {
            XCTAssertNil(reader.measure(wrong, .after))
        }
        XCTAssertNil(CacheSystemMeasure(io: fixed()).measure(action(), .after))
        let after = try XCTUnwrap(reader.measure(action(), .after))
        XCTAssertEqual(after.operation, operation)
        XCTAssertEqual(after.offer, offer)
        XCTAssertEqual(after.index, 0)
        XCTAssertEqual(after.phase, .after)
        XCTAssertEqual(after.bytes, 16)
        XCTAssertNil(reader.measure(action(), .after))
    }

    func testAfterNeverReadsNewChildOrHomeAndPreservesZero() throws {
        var io = fixed(0, 0)
        var paths = [String]()
        io.free = { paths.append($0.path); return 0 }
        let reader = CacheSystemMeasure(io: io)
        let before = try XCTUnwrap(reader.measure(action(), .before))
        let after = try XCTUnwrap(reader.measure(action(), .after))
        XCTAssertEqual(before.bytes, 0)
        XCTAssertEqual(after.bytes, 0)
        XCTAssertEqual(paths, [destination])
    }

    func testMissingOrInvalidPostReadingIsNotZeroOrRetryable() throws {
        for bytes: Int64? in [nil, -1] {
            let reader = CacheSystemMeasure(io: fixed(10, bytes))
            _ = try XCTUnwrap(reader.measure(action(), .before))
            XCTAssertNil(reader.measure(action(), .after))
            XCTAssertNil(reader.measure(action(), .after))
        }
    }

    func testParentOnDifferentVolumeCannotAnchor() {
        var io = fixed()
        let other = UUID()
        io.volume = { [volume] in $0.lastPathComponent == "renamed" ? volume : other }
        XCTAssertNil(CacheSystemMeasure(io: io).measure(action(), .before))
    }

    func testReplacementBeforeOrDuringPostReadDropsSample() throws {
        for during in [false, true] {
            var io = fixed()
            var absent = true
            io.absent = { _, _ in absent }
            io.remaining = { _ in absent = false; return 40 }
            let reader = CacheSystemMeasure(io: io)
            _ = try XCTUnwrap(reader.measure(action(), .before))
            absent = during
            XCTAssertNil(reader.measure(action(), .after))
        }
    }

    func testSameDeskCallbacksAreReadOnlyAndKeepTheSign() throws {
        for (start, end, delta): (Int64, Int64, Int64) in [(17, 3, -14), (0, 0, 0), (0, 7, 7)] {
            let reader = CacheSystemMeasure(io: fixed(start, end))
            let io = PhoneCacheDesk.SecondIO(readVolume: reader.readVolume, measure: reader.measure,
                                              perform: { _ in XCTFail("Measurement must not act"); return nil })
            XCTAssertEqual(io.readVolume(destination)?.freeBytes, start)
            let before = try XCTUnwrap(io.measure(action(), .before))
            let after = try XCTUnwrap(io.measure(action(), .after))
            XCTAssertEqual(after.bytes - before.bytes, delta)
            XCTAssertEqual(before.phase, .before)
            XCTAssertEqual(before.operation, after.operation)
            XCTAssertEqual(after.volume, volume.uuidString)
        }
    }

    func testPostVolumeLossOrChangeDiscardsThePin() throws {
        for newVolume: UUID? in [nil, UUID()] {
            var io = fixed()
            var current: UUID? = volume
            io.volume = { _ in current }
            let reader = CacheSystemMeasure(io: io)
            _ = try XCTUnwrap(reader.measure(action(), .before))
            current = newVolume
            XCTAssertNil(reader.measure(action(), .after))
            current = volume
            XCTAssertNil(reader.measure(action(), .after))
        }
    }

    func testAbandonedPinDoesNotCrossIntoNextOperation() throws {
        let reader = CacheSystemMeasure(io: fixed())
        _ = try XCTUnwrap(reader.measure(action(), .before))
        XCTAssertNil(reader.measure(action(1), .before))
        let next = action(1, id: UUID())
        _ = try XCTUnwrap(reader.measure(next, .before))
        XCTAssertNil(reader.measure(action(), .after))
        XCTAssertEqual(reader.measure(next, .after)?.operation, next.operation)
    }

    func testRejectsAmbiguousPathsBeforeReadingMetadata() {
        var io = fixed()
        io.fingerprint = { _ in XCTFail("Must not inspect an ambiguous path"); return "item" }
        let reader = CacheSystemMeasure(io: io)
        XCTAssertNil(reader.readVolume(root.path + "/source/../renamed"))
        XCTAssertNil(reader.readVolume(destination + "\0suffix"))
        XCTAssertNil(reader.readVolume(destination + "/"))
        XCTAssertNil(reader.readVolume(root.path + "//renamed"))
    }
}
