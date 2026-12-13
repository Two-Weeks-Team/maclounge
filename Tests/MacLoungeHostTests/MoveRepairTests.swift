import Darwin
import Foundation
import MacLoungeKit
import XCTest
@testable import MacLoungeHost

/// Moves and checks that changed files around them, all in a temporary folder with test files only.
final class MoveRepairTests: XCTestCase {
    let files = FileManager.default
    var root: URL!

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent("MacLoungeRepair-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? files.removeItem(at: root)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testOriginalStaysIfTheMovedFolderIsReplacedWhileTheMoveIsRecorded() throws {
        let disk = try folder("approved")
        let source = root.appendingPathComponent("note.bin")
        let original = Data([11, 22, 33])
        try original.write(to: source)
        let moved = disk.appendingPathComponent(StorageDestination.folderName)
        let earlier = disk.appendingPathComponent("Earlier")
        let result = FileMove.move(source, identity: try XCTUnwrap(FileIdentity(source)), into: disk, volume: nil,
                                   draft: ".note.bin.repair1.maclounge-partial", tag: "repair1") { phase, _ in
            if phase == .named {
                // Another app renames the folder and makes a new one with the same name.
                do {
                    try self.files.moveItem(at: moved, to: earlier)
                    try self.files.createDirectory(at: moved, withIntermediateDirectories: false)
                } catch {
                    XCTFail("Could not replace the folder in the temporary directory: \(error)")
                }
            }
            return true
        }
        XCTAssertNotEqual(result.outcome, .moved)
        XCTAssertEqual(try? Data(contentsOf: source), original, "the original stays")
        XCTAssertEqual(try? Data(contentsOf: earlier.appendingPathComponent("note.bin")), original, "the checked copy stays")
    }

    func testRecoveryKeepsASetAsideOriginalWhenAnotherFileTookItsName() throws {
        let disk = try folder("approved")
        let moved = try folder("approved/\(StorageDestination.folderName)")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("note.bin")
        let original = Data(repeating: 5, count: 64)
        try original.write(to: source)
        let identity = try XCTUnwrap(FileIdentity(source))
        try files.copyItem(at: source, to: moved.appendingPathComponent("note.bin"))
        let digest = try XCTUnwrap(FileMove.fileDigest(source).map(FileMove.hex))
        // The run stopped after setting the original aside, and another file then took its name.
        let aside = downloads.appendingPathComponent(".note.bin.repair2.maclounge-removing")
        try files.moveItem(at: source, to: aside)
        let newer = Data([9, 9])
        try newer.write(to: source)
        let entry = MoveJournal.Entry(request: UUID(), registration: "test", source: source.path, identity: identity,
                                      volumeUUID: nil, volumePath: disk.path, volumeName: "Test disk",
                                      draft: ".note.bin.repair2.maclounge-partial", tag: "repair2",
                                      file: StorageFile(id: "f", name: "note.bin", bytes: 64), folder: "Downloads",
                                      freeBefore: nil, phase: .named, digest: digest)
        let result = FileMove.reconcile(entry)
        XCTAssertNotEqual(result.outcome, .moved, "the original is still on this Mac")
        XCTAssertEqual(try? Data(contentsOf: aside), original, "the set-aside original stays")
        XCTAssertEqual(try? Data(contentsOf: source), newer, "the other file stays")
        XCTAssertTrue(result.detail?.contains(".note.bin.repair2.maclounge-removing") == true,
                      "the person learns where the original is: \(result.detail ?? "nil")")
    }

    @MainActor
    func testUnfinishedMoveOnADisconnectedDiskIsNotSettled() async throws {
        let disk = try folder("approved")
        try folder("approved/\(StorageDestination.folderName)")
        let downloads = try folder("Downloads")
        let source = downloads.appendingPathComponent("note.bin")
        try Data(repeating: 6, count: 64).write(to: source)
        let journal = MoveJournal(file: DurableFile(url: root.appendingPathComponent("Moves.json")))
        let request = UUID()
        let entry = MoveJournal.Entry(request: request, registration: "test", source: source.path,
                                      identity: try XCTUnwrap(FileIdentity(source)), volumeUUID: nil,
                                      volumePath: disk.path, volumeName: "Test disk",
                                      draft: ".note.bin.repair3.maclounge-partial", tag: "repair3",
                                      file: StorageFile(id: "f", name: "note.bin", bytes: 64), folder: "Downloads",
                                      freeBefore: nil)
        XCTAssertTrue(journal.begin(entry))
        // The disk is no longer connected at its path.
        try files.moveItem(at: disk, to: root.appendingPathComponent("unplugged"))
        let assistant = StorageAssistant(folder: { downloads }, volumes: { [] }, freeSpace: { _ in nil },
                                         journal: journal, registration: "test")
        var found = assistant.lookup(request)
        for _ in 0..<200 where found == .running {
            try await Task.sleep(for: .milliseconds(20))
            found = assistant.lookup(request)
        }
        guard case let .reply(reply) = found else { return XCTFail("no answer: \(found)") }
        XCTAssertNotEqual(reply.outcome, .interrupted, "a disk that is not connected cannot settle the move")
        guard case let .entry(saved) = journal.find(request) else { return XCTFail("the record is gone") }
        XCTAssertNil(saved.reply, "the move is checked again once the disk is back")
    }

    @MainActor
    func testMoveIsRefusedWhenSharingStopsBeforeItStarts() async throws {
        var performed: [StorageRequest] = []
        let session = StorageSession(perform: { request in
            performed.append(request)
            return StorageReply(request: request.id, outcome: .moved)
        }, lookup: { _ in .unknown })
        session.sharing = true
        let move = StorageRequest(kind: .move(file: "f", destination: "d"))
        session.receive(PhoneStorage(request: move, acknowledged: nil))
        // The person turns sharing off before the move starts.
        session.sharing = false
        for _ in 0..<5 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(performed.isEmpty, "nothing starts once sharing is off")
        XCTAssertEqual(session.pendingReply?.outcome, .notShared)
    }

    @MainActor
    func testPointingNeedsTheSameFileNotOnlyTheSameName() async throws {
        let downloads = try folder("Downloads")
        let movie = downloads.appendingPathComponent("movie.mov")
        try Data(repeating: 1, count: 4000).write(to: movie)
        let assistant = StorageAssistant(folder: { downloads }, finder: PathFinder(movie), volumes: { [] },
                                         freeSpace: { _ in nil }, settle: .milliseconds(1),
                                         journal: MoveJournal(file: DurableFile(url: root.appendingPathComponent("M.json"))),
                                         registration: "test")
        let scan = await assistant.perform(StorageRequest(kind: .scan))
        let file = try XCTUnwrap(scan.files?.first)
        let reveal = StorageRequest(kind: .reveal(file: file.id))
        let revealed = await assistant.perform(reveal)
        XCTAssertEqual(revealed.outcome, .revealed)
        let url = try XCTUnwrap(assistant.fileToPointAt(reveal: reveal.id))
        // Another file takes the name between Finder's answer and drawing.
        try files.removeItem(at: movie)
        try Data(repeating: 2, count: 4000).write(to: movie)
        let stillSelected = await assistant.finderStillSelects(url)
        XCTAssertFalse(stillSelected, "a file with the same name is not the file Finder confirmed")
    }

    @MainActor
    func testAVisitKeepsCheckingForTheSameFileNotAnotherWithItsName() async throws {
        let downloads = try folder("Downloads")
        let other = try folder("Other")
        let movie = downloads.appendingPathComponent("movie.mov")
        let twin = other.appendingPathComponent("movie.mov")
        try Data(repeating: 1, count: 4000).write(to: movie)
        try Data(repeating: 1, count: 4000).write(to: twin)
        let finder = SwitchingFinder(movie)
        let assistant = StorageAssistant(folder: { downloads }, finder: finder, volumes: { [] },
                                         freeSpace: { _ in nil }, settle: .milliseconds(1),
                                         journal: MoveJournal(file: DurableFile(url: root.appendingPathComponent("M.json"))),
                                         registration: "test")
        let scan = await assistant.perform(StorageRequest(kind: .scan))
        let reveal = StorageRequest(kind: .reveal(file: try XCTUnwrap(scan.files?.first).id))
        _ = await assistant.perform(reveal)
        let url = try XCTUnwrap(assistant.fileToPointAt(reveal: reveal.id))
        let confirmed = await assistant.confirmSelection(url)
        let identity = try XCTUnwrap(confirmed)
        XCTAssertTrue(assistant.isCurrentPointingFile(url, identity: identity))
        XCTAssertFalse(assistant.isCurrentPointingFile(twin, identity: identity))
        let otherLink = other.appendingPathComponent("same-inode.mov")
        try files.linkItem(at: url, to: otherLink)
        XCTAssertFalse(assistant.isCurrentPointingFile(otherLink, identity: identity))
        let stillShown = await assistant.finderStillShows(url, identity: identity)
        XCTAssertTrue(stillShown, "the same file is asked for again while the visit is shown")

        // Another tab selects a file with the same name, as could happen in the same row.
        finder.file = twin
        let twinShown = await assistant.finderStillShows(url, identity: identity)
        XCTAssertFalse(twinShown, "a file with the same name elsewhere is not the file")

        // The same path back, but another file took the name.
        finder.file = movie
        try files.removeItem(at: movie)
        try Data(repeating: 2, count: 4000).write(to: movie)
        XCTAssertFalse(assistant.isCurrentPointingFile(url, identity: identity))
        let replaced = await assistant.finderStillShows(url, identity: identity)
        XCTAssertFalse(replaced, "a file that took the name is not the file")
    }
}

/// Finder whose selection can change, as when another tab shows a file with the same name.
final class SwitchingFinder: FinderSelection, @unchecked Sendable {
    private let lock = NSLock()
    private var _file: URL
    init(_ file: URL) { _file = file }
    var file: URL {
        get { lock.withLock { _file } }
        set { lock.withLock { _file = newValue } }
    }
    @MainActor func select(_ url: URL) {}
    func selectedFile() async throws -> URL? { file }
}

/// Finder showing one path selected.
final class PathFinder: FinderSelection, @unchecked Sendable {
    let file: URL
    init(_ file: URL) { self.file = file }
    @MainActor func select(_ url: URL) {}
    func selectedFile() async throws -> URL? { file }
}
