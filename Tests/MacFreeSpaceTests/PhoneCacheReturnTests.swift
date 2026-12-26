import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

final class PhoneCacheReturnTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_894_665_600)
    private let idle = CacheActivity(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true })
    private var root: URL!
    private var live: PhoneCacheDesk.Live?
    private var card: PhoneCacheOffer!
    private var ledger: CacheLedger { .init(url: root.appendingPathComponent("history.json")) }
    private var u: String { card.cache.folders[0] }
    private var v: String { card.cache.folders[1] }
    private var locations: [String: String] = [:]
    private var calls: [String] = []
    private var beforeWrite: (String) -> Bool = { _ in true }
    private var onProbe: (String) -> Void = { _ in }
    private var unreadable: String?
    private var reportOnly = false
    private var afterProbe: (String) -> Void = { _ in }

    // Only the synthetic SwiftPM signature and the ledger are on disk. Both effects are dictionary operations.
    private var io: ResultCleanup.RestoreIO {
        .init(probe: { path, expected in
            self.onProbe(path)
            if self.locations[path] == "G", expected != nil {
                XCTFail("Do not fingerprint an occupant while the moved item is still away")
            }
            defer { self.afterProbe(path) }
            if self.unreadable == path { return .unknown }
            guard let actual = self.locations[path] else { return .absent }
            return actual == expected ? .matching : .different
        }, putBack: { item in
            self.calls.append(item.original)
            guard self.beforeWrite(item.original), self.locations[item.original] == nil,
                  self.locations[item.trashed] == item.fingerprint else { return false }
            if self.reportOnly { return true }
            self.locations[item.original] = self.locations.removeValue(forKey: item.trashed)
            return true
        })
    }

    override func setUpWithError() throws {
        let temp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        root = try XCTUnwrap(BuildCaches.realRoot(temp)).appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("S/.build")
        let config = home.appendingPathComponent("arm64/debug")
        for part in ["U.build", "V.build"] {
            let folder = config.appendingPathComponent(part)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("part.bin")
            try Data(repeating: 65, count: 65536).write(to: file)
            for url in [file, folder] {
                try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3600)],
                                                      ofItemAtPath: url.path)
            }
        }
        try Data("{}".utf8).write(to: home.appendingPathComponent("workspace-state.json"))
        try Data("{}".utf8).write(to: config.appendingPathComponent("description.json"))
        live = .init(registration: "P", folders: ["project": root.path])
        let scope = try XCTUnwrap(live?.scope(root))
        card = try XCTUnwrap(PhoneCacheOffer(scope: scope, now: now, activity: idle, ledger: ledger, eligible: { _ in true }))
        XCTAssertEqual(card.cache.folders.count, 2)
        locations = Dictionary(uniqueKeysWithValues: zip(card.cache.folders, card.cache.items.map(\.fingerprint)))
    }

    @discardableResult
    private func answer(approve: Bool = true, failSecond: Bool = false) -> Result<CacheReceipt?, ResultCleanup.Held> {
        card.respond(id: card.id, target: card.target, registration: "P", revision: card.scope.revision,
                     approve: approve, current: { self.live?.scope(self.root) }, now: { self.now }, activity: idle,
                     ledger: ledger, spent: .init(url: root.appendingPathComponent("spent.json")),
                     free: { _ in nil }, restoreIO: io, mover: { url in
            if failSecond && url.path == self.v { throw ResultCleanup.Held.moveFailed }
            self.locations[url.path + ".away"] = self.locations.removeValue(forKey: url.path)
            return URL(fileURLWithPath: url.path + ".away")
        })
    }

    private typealias Snapshot = PhoneCacheReturn.Snapshot

    // Each call reopens the ledger. A retry carries the generation displayed at selection, never a newer one.
    private func request(_ indices: [Int]? = nil, generation: Int = 0, registration: String = "P",
                         id: UUID? = nil, target: String? = nil, revision: Int? = nil) -> Snapshot? {
        let key = PhoneCacheReturn(offer: id ?? card.id, target: target ?? card.target, revision: revision ?? card.scope.revision)
        return key.resolve(registration: registration, current: { self.live }, ledger: ledger, io: io,
                           choice: indices.map { .init(generation: generation, indices: $0) })
    }

    func testExplicitSubsetAndImmutableHistoryAfterLostReply() throws {
        let receipt = try XCTUnwrap(answer().get())
        let history = try ledger.read().cleaned
        XCTAssertEqual(request()?.folders.map(\.state), [.moved, .moved])
        _ = request([0]) // reply lost
        let lookup = try XCTUnwrap(request())
        XCTAssertEqual(lookup.folders.map(\.state), [.putBack, .moved])
        XCTAssertEqual(lookup.generation, 1)
        XCTAssertEqual(lookup.folders.map(\.name), receipt.planned.map { String($0.dropFirst(root.path.count + 1)) })
        XCTAssertEqual(request([0]), lookup)
        XCTAssertEqual(request([1]), lookup) // same generation cannot expand the selection
        XCTAssertEqual(calls, [u])
        XCTAssertEqual(try answer().get(), receipt)
        XCTAssertEqual(try ledger.read().cleaned, history)
        XCTAssertEqual(request(), lookup)
    }

    func testOccupiedThenFreeNeedsNewSelectionEvenAfterRestart() throws {
        _ = try answer().get()
        locations[v] = "G"
        let first = try XCTUnwrap(request([0, 1]))
        XCTAssertEqual(first.folders.map(\.state), [.putBack, .held])
        XCTAssertEqual(first.folders[1].why, PhoneCacheDesk.why(.occupied))
        XCTAssertEqual(locations[v], "G")
        XCTAssertNotNil(locations[v + ".away"])
        XCTAssertEqual(request([0, 1]), first)
        locations[v] = nil
        XCTAssertEqual(request()?.folders.map(\.state), [.putBack, .moved])
        XCTAssertEqual(request([0, 1])?.folders.map(\.state), [.putBack, .moved])
        XCTAssertEqual(calls, [u])
        let last = try XCTUnwrap(request([1], generation: 1))
        XCTAssertEqual(last.folders.map(\.state), [.putBack, .putBack])
        XCTAssertEqual(request([1], generation: 1), last)
        XCTAssertEqual(request([0, 1]), last)
        XCTAssertEqual(calls, [u, v])
    }

    func testDifferentOrMissingSourceIsNotConfirmedRemaining() throws {
        _ = try answer().get()
        locations[u + ".away"] = "different"
        locations[v + ".away"] = nil
        let result = try XCTUnwrap(request([0, 1]))
        XCTAssertEqual(result.folders.map(\.state), [.unknown, .unknown])
        XCTAssertEqual(result.folders.map(\.why), [PhoneCacheDesk.why(.replaced), PhoneCacheDesk.why(.missing)])
        XCTAssertEqual(locations[u + ".away"], "different")
        XCTAssertEqual(calls, [])
    }

    func testUnknownProbeAndOccupiedOriginalCannotClaimKnownRemaining() throws {
        _ = try answer().get()
        locations[u] = "G"
        unreadable = u + ".away"
        XCTAssertEqual(request([0])?.folders.map(\.state), [.unknown, .moved])
        XCTAssertEqual(locations[u], "G")
        XCTAssertEqual(calls, [])
    }

    func testFailedWriteOnlyHeldWithMatchingSource() throws {
        _ = try answer().get()
        beforeWrite = { [unowned self] path in
            if path == self.v { self.locations[path + ".away"] = nil }
            return false
        }
        let result = try XCTUnwrap(request([0, 1]))
        XCTAssertEqual(result.folders.map(\.state), [.held, .unknown])
        XCTAssertEqual(result.folders[0].why, PhoneCacheDesk.why(.failed))
        _ = request([0, 1])
        XCTAssertEqual(calls, [u, v])
    }

    func testReplyReportsOnlyVerifiedLocationsAfterBothWrites() throws {
        _ = try answer().get()
        let result = try XCTUnwrap(request([1, 0]))
        XCTAssertEqual(result.folders.map(\.state), [.putBack, .putBack])
        XCTAssertEqual(request([0, 1]), result)
        XCTAssertEqual(calls, [u, v])
        XCTAssertNil(locations[u + ".away"])
        XCTAssertNil(locations[v + ".away"])
        XCTAssertEqual(locations[u], card.cache.items[0].fingerprint)
        XCTAssertEqual(locations[v], card.cache.items[1].fingerprint)
    }

    func testExclusiveWriteRacePreservesOccupant() throws {
        _ = try answer().get()
        beforeWrite = { [unowned self] path in self.locations[path] = "G"; return true }
        XCTAssertEqual(request([1])?.folders.map(\.state), [.moved, .held])
        XCTAssertEqual(locations[v], "G")
        XCTAssertNotNil(locations[v + ".away"])
        _ = request([1])
        XCTAssertEqual(calls, [v])
    }

    func testAlreadyHomeAndLaterDisplacedNeverReturnsAgain() throws {
        _ = try answer().get()
        locations[u] = locations.removeValue(forKey: u + ".away")
        XCTAssertEqual(request([0])?.folders.map(\.state), [.putBack, .moved])
        locations[u + ".away"] = locations.removeValue(forKey: u)
        XCTAssertEqual(request([0], generation: 1)?.folders.first?.state, .unknown)
        XCTAssertEqual(calls, [])
    }

    func testMissingAndKeptReceiptsCannotBeReturned() throws {
        XCTAssertNil(request([0]))
        XCTAssertNil(try answer(approve: false).get())
        XCTAssertNil(request([0]))
        XCTAssertEqual(calls, [])
    }

    func testR8FailureIsNotASecondReturnAuthority() throws {
        if case .success = answer(failSecond: true) { XCTFail("expected interrupted move") }
        XCTAssertEqual(calls, [u])
        XCTAssertNil(request([0]))
        XCTAssertEqual(calls, [u])
    }

    func testRegistrationSharingChoiceAndReceiptMustMatch() throws {
        _ = try answer().get()
        XCTAssertNil(request([0], registration: "other"))
        XCTAssertNil(request([0], id: UUID()))
        XCTAssertNil(request([0], target: "other"))
        XCTAssertNil(request([0], revision: card.scope.revision + 1))
        live = nil
        XCTAssertNil(request([0]))
        live = .init(registration: "other", folders: ["project": root.path])
        XCTAssertNil(request([0], registration: "other"))
        live = .init(registration: "P", folders: ["project": root.appendingPathComponent("S").path])
        XCTAssertNil(request([0], revision: live!.revision))
        XCTAssertNil(request())
        XCTAssertEqual(calls, [])
    }

    func testRevocationAfterSourceProbeStopsBeforeWriteAndHidesRows() throws {
        _ = try answer().get()
        onProbe = { [unowned self] path in
            if path == self.u + ".away" { self.live = nil }
        }
        XCTAssertNil(request([0, 1]))
        XCTAssertEqual(calls, [])
    }

    func testMalformedOrFutureSelectionCannotRestoreValidPrefix() throws {
        _ = try answer().get()
        for indices in [[], [0, 0], [0, 2], [-1]] { XCTAssertNil(request(indices)) }
        XCTAssertNil(request([1], generation: 1))
        XCTAssertEqual(request()?.generation, 0)
        XCTAssertEqual(calls, [])
    }

    func testReentrantDuplicateCannotExecuteBetweenClaimAndResult() throws {
        _ = try answer().get()
        beforeWrite = { [unowned self] _ in
            self.beforeWrite = { _ in true }
            let pending = self.request([0])
            XCTAssertEqual(pending?.folders.map(\.state), [.unknown, .moved])
            XCTAssertEqual(pending?.inFlight, true)
            _ = self.request([0], generation: 1)
            return true
        }
        XCTAssertEqual(request([0])?.folders.first?.state, .putBack)
        XCTAssertEqual(calls, [u])
    }

    func testSourceSwappedAfterFirstPositiveProbeNeverReachesWriter() throws {
        _ = try answer().get()
        afterProbe = { [unowned self] path in
            if path == self.u + ".away" { self.locations[path] = "substitute" }
        }
        XCTAssertEqual(request([0])?.folders.first?.state, .unknown)
        XCTAssertEqual(locations[u + ".away"], "substitute")
        XCTAssertEqual(calls, [])
    }

    func testSuccessfulWriteReportWithoutReadbackCannotAuthorizeAnotherWrite() throws {
        _ = try answer().get()
        reportOnly = true
        XCTAssertEqual(request([0])?.folders.first?.state, .unknown)
        reportOnly = false
        XCTAssertEqual(request([0], generation: 1)?.folders.first?.state, .unknown)
        XCTAssertEqual(calls, [u])
    }

    func testAlreadyFinishedChoiceDoesNotChangeGeneration() throws {
        _ = try answer().get()
        let first = try XCTUnwrap(request([1]))
        XCTAssertEqual(request([1], generation: first.generation), first)
        XCTAssertEqual(calls, [v])
    }

    func testRevocationDuringFirstEffectStopsSecondAndHidesResult() throws {
        _ = try answer().get()
        let old = live
        beforeWrite = { [unowned self] _ in self.live = nil; return true }
        XCTAssertNil(request([0, 1]))
        live = old
        XCTAssertEqual(request([0, 1])?.folders.map(\.state), [.putBack, .moved])
        XCTAssertEqual(calls, [u])
    }

    func testUnavailableLedgerAtCommitLeavesDurableClaimAndNoReplay() throws {
        _ = try answer().get()
        // Make the synthetic record unreadable to the final update; retain the pre-effect bytes.
        var claim: Data?
        beforeWrite = { [unowned self] _ in
            do {
                claim = try Data(contentsOf: self.ledger.url)
                try self.ledger.update { $0.version = 2 }
            } catch { XCTFail("fixture failed: \(error)") }
            return true
        }
        XCTAssertNil(request([0]))
        XCTAssertNil(request())
        try XCTUnwrap(claim).write(to: ledger.url)
        let saved = try XCTUnwrap(request([0]))
        XCTAssertTrue(saved.inFlight)
        XCTAssertEqual(saved.folders.map(\.state), [.unknown, .moved])
        XCTAssertEqual(request([0], generation: 1), saved)
        XCTAssertEqual(calls, [u])
    }
}
