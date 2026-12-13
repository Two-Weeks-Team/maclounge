import CryptoKit
import Foundation
import MacLoungeKit
import XCTest
@testable import MacLoungeHost

@MainActor
final class StorageAssistantTests: XCTestCase {
    private var root: URL!
    private var folder: URL!
    private var disk: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MacLoungeStorageTests-\(UUID().uuidString)")
        folder = root.appendingPathComponent("Downloads", isDirectory: true)
        disk = root.appendingPathComponent("Backup", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeFile(_ name: String, bytes: Int, in place: URL? = nil) throws -> URL {
        let url = (place ?? folder).appendingPathComponent(name)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: url)
        return url
    }

    private func assistant(finder: FakeFinder = FakeFinder(), free: FreeSpace = FreeSpace(),
                           journal: MoveJournal? = nil) -> StorageAssistant {
        StorageAssistant(folder: { [folder] in folder! }, finder: finder,
                         volumes: { [disk] in [StorageVolume(id: "backup", name: "Backup", url: disk!)] },
                         freeSpace: { url in free.value(for: url) }, settle: .milliseconds(1),
                         journal: journal ?? MoveJournal(file: DurableFile(url: root.appendingPathComponent("Moves.json"))),
                         registration: "test")
    }

    func testListsVisibleRegularFilesLargestFirstAndOffersOtherDisks() async throws {
        _ = try makeFile("small.txt", bytes: 10)
        _ = try makeFile("big.mov", bytes: 3000)
        _ = try makeFile(".hidden", bytes: 9000)
        _ = try makeFile("empty.txt", bytes: 0)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Folder.app"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: disk)
        for index in 0..<10 { _ = try makeFile("file-\(index).bin", bytes: 100 + index) }
        let reply = await assistant().perform(StorageRequest(kind: .scan))
        XCTAssertEqual(reply.outcome, .listed)
        XCTAssertEqual(reply.folder, "Downloads")
        XCTAssertEqual(reply.files?.map(\.name), ["big.mov", "file-9.bin", "file-8.bin", "file-7.bin",
                                                   "file-6.bin", "file-5.bin", "file-4.bin", "file-3.bin"])
        XCTAssertEqual(reply.files?.first?.bytes, 3000)
        XCTAssertEqual(reply.destinations?.map(\.name), ["Backup"])
    }

    func testRevealConfirmsFinderSelectionAndReportsAnotherSelectionOrNoPermission() async throws {
        let movie = try makeFile("movie.mov", bytes: 100)
        let finder = FakeFinder()
        let helper = assistant(finder: finder)
        let scan1 = await helper.perform(StorageRequest(kind: .scan))
        let file = try XCTUnwrap(scan1.files?.first)

        finder.answer = .success([movie])
        let reveal = StorageRequest(kind: .reveal(file: file.id))
        let shown = await helper.perform(reveal)
        XCTAssertEqual(shown.outcome, .revealed)
        XCTAssertEqual(finder.selected.count, 1)
        XCTAssertTrue(StorageAssistant.sameFile(try XCTUnwrap(finder.selected.first), movie))
        XCTAssertNil(helper.fileToPointAt(reveal: UUID()), "another visit does not take the file")
        XCTAssertTrue(StorageAssistant.sameFile(try XCTUnwrap(helper.fileToPointAt(reveal: reveal.id)), movie))
        XCTAssertNil(helper.fileToPointAt(reveal: reveal.id), "the file is pointed at once")

        finder.answer = .success([folder.appendingPathComponent("other.mov")])
        let outcome17 = await helper.perform(StorageRequest(kind: .reveal(file: file.id))).outcome
        XCTAssertEqual(outcome17, .selectionDiffers)
        finder.answer = .success([movie, folder])
        let outcome18 = await helper.perform(StorageRequest(kind: .reveal(file: file.id))).outcome
        XCTAssertEqual(outcome18, .selectionDiffers)
        finder.answer = .failure(StorageAssistant.FinderError.notAllowed)
        let outcome19 = await helper.perform(StorageRequest(kind: .reveal(file: file.id))).outcome
        XCTAssertEqual(outcome19, .finderNotAllowed)
        let outcome20 = await helper.perform(StorageRequest(kind: .reveal(file: "unknown"))).outcome
        XCTAssertEqual(outcome20, .sourceChanged)
    }

    func testMoveCopiesVerifiesAndRemovesTheOriginalAndReportsMeasuredSpace() async throws {
        let movie = try makeFile("movie.mov", bytes: 9_000_000)
        let original = try Data(contentsOf: movie)
        let free = FreeSpace()
        free.source = [1_000, 9_001_000]
        let finder = FakeFinder()
        let helper = assistant(finder: finder, free: free)
        let scan2 = await helper.perform(StorageRequest(kind: .scan))
        let file = try XCTUnwrap(scan2.files?.first)
        let outcome21 = await helper.perform(StorageRequest(kind: .move(file: file.id, destination: "backup"))).outcome
        XCTAssertEqual(outcome21,
                       .failed, "a file Finder has not confirmed is never moved")
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))

        finder.answer = .success([movie])
        let outcome22 = await helper.perform(StorageRequest(kind: .reveal(file: file.id))).outcome
        XCTAssertEqual(outcome22, .revealed)
        let reply = await helper.perform(StorageRequest(kind: .move(file: file.id, destination: "backup")))
        XCTAssertEqual(reply.outcome, .moved)
        XCTAssertEqual(reply.destination, "Backup")
        XCTAssertEqual(reply.freedBytes, 9_000_000)
        let moved = disk.appendingPathComponent("MacLounge Moved/movie.mov")
        XCTAssertEqual(try Data(contentsOf: moved), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertEqual(try leftovers(), [], "no draft is left behind")
        let outcome23 = await helper.perform(StorageRequest(kind: .move(file: file.id, destination: "backup"))).outcome
        XCTAssertEqual(outcome23,
                       .failed, "the same file is not moved twice")
    }

    func testMoveStopsOnANameConflictOrAChangedFileAndLeavesBothUntouched() async throws {
        let movie = try makeFile("movie.mov", bytes: 1000)
        let finder = FakeFinder()
        finder.answer = .success([movie])
        let helper = assistant(finder: finder)
        let scan3 = await helper.perform(StorageRequest(kind: .scan))
        var file = try XCTUnwrap(scan3.files?.first)
        _ = await helper.perform(StorageRequest(kind: .reveal(file: file.id)))
        let existing = disk.appendingPathComponent("MacLounge Moved", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        let clash = try makeFile("movie.mov", bytes: 5, in: existing)
        let outcome24 = await helper.perform(StorageRequest(kind: .move(file: file.id, destination: "backup"))).outcome
        XCTAssertEqual(outcome24, .conflict)
        XCTAssertEqual(try Data(contentsOf: clash).count, 5, "the existing file is not overwritten")
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
        try FileManager.default.removeItem(at: clash)

        let scan4 = await helper.perform(StorageRequest(kind: .scan))

        file = try XCTUnwrap(scan4.files?.first)
        _ = await helper.perform(StorageRequest(kind: .reveal(file: file.id)))
        try Data(repeating: 7, count: 1001).write(to: movie)
        let outcome25 = await helper.perform(StorageRequest(kind: .move(file: file.id, destination: "backup"))).outcome
        XCTAssertEqual(outcome25, .sourceChanged)
        XCTAssertEqual(try Data(contentsOf: movie).count, 1001)
        XCTAssertFalse(FileManager.default.fileExists(atPath: existing.appendingPathComponent("movie.mov").path))
        XCTAssertEqual(try leftovers(), [])
    }

    func testMoveRefusesADestinationWithoutRoom() async throws {
        let movie = try makeFile("movie.mov", bytes: 1000)
        let free = FreeSpace()
        free.destination = 10
        let finder = FakeFinder()
        finder.answer = .success([movie])
        let helper = assistant(finder: finder, free: free)
        let scan5 = await helper.perform(StorageRequest(kind: .scan))
        let file = try XCTUnwrap(scan5.files?.first)
        _ = await helper.perform(StorageRequest(kind: .reveal(file: file.id)))
        let outcome26 = await helper.perform(StorageRequest(kind: .move(file: file.id, destination: "backup"))).outcome
        XCTAssertEqual(outcome26, .noRoom)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
    }

    func testOriginalThatCannotBeRemovedIsReportedOnBothDisks() async throws {
        let locked = folder.appendingPathComponent("Locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let movie = try makeFile("movie.mov", bytes: 1000, in: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let identity = try XCTUnwrap(FileIdentity(movie))
        XCTAssertEqual(StorageAssistant.moveFile(movie, identity: identity, to: disk, freeOnDestination: nil), .needsAttention)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertEqual(try Data(contentsOf: disk.appendingPathComponent("MacLounge Moved/movie.mov")), try Data(contentsOf: movie))
    }

    func testFreeSpaceThatDoesNotGrowIsNotReportedAsFreed() async throws {
        let movie = try makeFile("movie.mov", bytes: 1000)
        let free = FreeSpace()
        free.source = [5_000]
        let finder = FakeFinder()
        finder.answer = .success([movie])
        let helper = assistant(finder: finder, free: free)
        let scan6 = await helper.perform(StorageRequest(kind: .scan))
        let file = try XCTUnwrap(scan6.files?.first)
        _ = await helper.perform(StorageRequest(kind: .reveal(file: file.id)))
        let reply = await helper.perform(StorageRequest(kind: .move(file: file.id, destination: "backup")))
        XCTAssertEqual(reply.outcome, .moved)
        XCTAssertEqual(reply.freeBefore, 5_000)
        XCTAssertEqual(reply.freeAfter, 5_000)
        XCTAssertNil(reply.freedBytes)
    }

    func testChangingFavoriteFolderRejectsOldFinderAndMoveIDs() async throws {
        let original = try makeFile("first.bin", bytes: 128)
        let other = root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        _ = try makeFile("second.bin", bytes: 32, in: other)
        let finder = FakeFinder()
        finder.answer = .success([original])
        let helper = StorageAssistant(folder: { self.folder }, finder: finder,
                                      volumes: { [disk] in [StorageVolume(id: "backup", name: "Backup", url: disk!)] },
                                      freeSpace: { _ in UInt64.max }, settle: .milliseconds(1),
                                      journal: MoveJournal(file: DurableFile(url: root.appendingPathComponent("moves"))),
                                      registration: "test")
        let first = await helper.perform(StorageRequest(kind: .scan))
        let file = try XCTUnwrap(first.files?.first)
        let request = StorageRequest(kind: .reveal(file: file.id))
        let shown = await helper.perform(request)
        XCTAssertEqual(shown.outcome, .revealed)
        folder = other
        XCTAssertNil(helper.fileToPointAt(reveal: request.id))
        let move = await helper.perform(StorageRequest(kind: .move(file: file.id, destination: "backup")))
        XCTAssertEqual(move.outcome, .failed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        let again = await helper.perform(StorageRequest(kind: .reveal(file: file.id)))
        XCTAssertEqual(again.outcome, .sourceChanged)
        let second = await helper.perform(StorageRequest(kind: .scan))
        XCTAssertEqual(second.files?.map(\.name), ["second.bin"])
    }

    func testNewReviewDropsQueuedNamesAndRejectsOldPollsButKeepsMoveReceipts() async throws {
        let file = StorageFile(id: "old", name: "private.bin", bytes: 10)
        let moved = StorageReply(request: UUID(), outcome: .moved, file: file)
        let session = StorageSession(perform: { request in
            StorageReply(request: request.id, outcome: .listed, folder: "Downloads", files: [file])
        }, lookup: { _ in .reply(moved) })
        let old = session.outbound(notice: nil, noticeAge: nil)
        let id = try XCTUnwrap(old.reviewID)
        let scan = StorageRequest(kind: .scan)
        session.receive(PhoneStorage(request: scan, acknowledged: nil), respondingTo: id)
        for _ in 0..<100 where session.pendingReply == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(session.pendingReply?.files, [file])
        session.receive(PhoneStorage(request: nil, acknowledged: nil, lookup: moved.request))
        session.invalidateReview()
        XCTAssertEqual(session.pendingReply, moved)
        let current = session.outbound(notice: nil, noticeAge: nil)
        XCTAssertNotEqual(current.reviewID, id)
        session.receive(PhoneStorage(request: StorageRequest(kind: .scan), acknowledged: moved.request), respondingTo: id)
        XCTAssertNil(session.active)
        XCTAssertEqual(session.pendingReply?.outcome, .failed)
        XCTAssertTrue(session.pendingReply?.detail?.contains("file list") == true)
        session.sharing = false
        XCTAssertNil(session.outbound(notice: nil, noticeAge: nil).reviewID)
        session.sharing = true
        XCTAssertNotEqual(session.outbound(notice: nil, noticeAge: nil).reviewID, current.reviewID)
    }

    func testReviewChangeWhileWorkRunsSuppressesListingButDeliversStartedMove() async throws {
        for kind in [StorageRequest.Kind.scan, .move(file: "f", destination: "d")] {
            let gate = AsyncStream<Void>.makeStream()
            let started = expectation(description: "Storage operation started")
            let session = StorageSession(perform: { request in
                started.fulfill()
                for await _ in gate.stream { break }
                return StorageReply(request: request.id, outcome: kind == .scan ? .listed : .moved)
            })
            let request = StorageRequest(kind: kind)
            session.receive(PhoneStorage(request: request, acknowledged: nil))
            await fulfillment(of: [started], timeout: 2)
            session.invalidateReview()
            gate.continuation.finish()
            for _ in 0..<100 where session.active != nil { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertNil(session.active)
            XCTAssertEqual(session.pendingReply?.outcome, kind == .scan ? nil : .moved)
        }
    }

    func testSharingRevocationImmediatelyForgetsTheFilePointer() {
        let session = StorageSession(perform: { _ in fatalError() })
        let pointer = StoragePointer(visit: UUID(), reveal: UUID())
        session.receive(PhoneStorage(request: nil, acknowledged: nil, pointAt: pointer))
        XCTAssertEqual(session.pointer, pointer)
        session.sharing = false
        XCTAssertNil(session.pointer)
        session.sharing = true
        XCTAssertNil(session.pointer)
        XCTAssertTrue(session.pointsAtFile(visit: pointer.visit))
    }

    func testSessionRunsOneRequestAtATimeIgnoresRepeatsAndKeepsRepliesUntilAcknowledged() async throws {
        let gate = AsyncStream<Void>.makeStream()
        var runs = 0
        let session = StorageSession(perform: { request in
            runs += 1
            for await _ in gate.stream { break }
            return StorageReply(request: request.id, outcome: .listed, files: [])
        })
        let first = StorageRequest(kind: .scan)
        let second = StorageRequest(kind: .scan)
        session.receive(PhoneStorage(request: first, acknowledged: nil))
        session.receive(PhoneStorage(request: first, acknowledged: nil))
        session.receive(PhoneStorage(request: second, acknowledged: nil))
        XCTAssertEqual(session.pendingReply, StorageReply(request: second.id, outcome: .busy))
        session.receive(PhoneStorage(request: nil, acknowledged: second.id))
        XCTAssertNil(session.pendingReply)
        gate.continuation.yield(())
        for _ in 0..<100 where session.pendingReply == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(session.pendingReply?.request, first.id)
        XCTAssertEqual(runs, 1)
        session.receive(PhoneStorage(request: first, acknowledged: nil))
        XCTAssertEqual(runs, 1, "a repeated request does not run again")
        session.receive(PhoneStorage(request: nil, acknowledged: first.id))
        XCTAssertNil(session.pendingReply)
    }

    private func leftovers() throws -> [String] {
        let moved = disk.appendingPathComponent("MacLounge Moved")
        guard FileManager.default.fileExists(atPath: moved.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: moved.path).filter { $0.hasSuffix("maclounge-partial") }
    }
}

private final class FakeFinder: FinderSelection, @unchecked Sendable {
    private let lock = NSLock()
    private var _answer: Result<[URL], Error> = .success([])
    private var _selected: [URL] = []

    var answer: Result<[URL], Error> {
        get { lock.withLock { _answer } }
        set { lock.withLock { _answer = newValue } }
    }

    var selected: [URL] { lock.withLock { _selected } }

    @MainActor func select(_ url: URL) { lock.withLock { _selected = [url] } }

    func selectedFile() async throws -> URL? {
        let picked = try answer.get()
        return picked.count == 1 ? picked[0] : nil
    }
}

/// Free space for the source folder steps through `source`; the destination has plenty unless set.
private final class FreeSpace: @unchecked Sendable {
    private let lock = NSLock()
    var source: [UInt64] = [1_000_000]
    var destination: UInt64 = .max
    private var reads = 0

    func value(for url: URL) -> UInt64? {
        lock.withLock {
            if url.path.contains("/Backup") { return destination }
            defer { reads += 1 }
            return source[min(reads, source.count - 1)]
        }
    }
}
