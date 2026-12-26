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
    private var tick: TimeInterval = 1
    private var volume: String? = "vol"
    private var effects: [Int] = []
    private var samples: [D3.Phase] = []
    private var beforeBytes: Int64? = 100
    private var afterBytes: Int64? = 137
    private var wrongVolume: D3.Phase?
    private var wrongOperation: D3.Phase?
    private var wrongIndex: D3.Phase?
    private var wrongOffer: D3.Phase?
    private var duringRead: (D3.Phase) -> Void = { _ in }
    private var duringEffect: () -> Void = {}
    private var acknowledge = true
    private var leaveInPlace = false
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

extension PhoneCacheReturnTests {
    private typealias D3 = PhoneCacheSecondChoice

    private func prepare(_ index: Int = 0, generation: Int = 0, target: String? = nil,
                         registration: String = "P") -> D3? {
        D3(offer: card.id, target: target ?? card.target, revision: card.scope.revision,
           generation: generation, index: index, registration: registration, expires: now + 60,
           ledger: ledger, current: { self.live }, now: { self.now + self.tick }, io: io,
           verifiedVolume: { move, position, item in
               guard move == self.card.id, position == index, item.original == self.card.cache.folders[index],
                     item.fingerprint == self.card.cache.items[index].fingerprint else { return nil }
               return self.volume
           })
    }

    private func reply(_ choice: D3, approve: Bool = true, registration: String = "P",
                       id: UUID? = nil) -> D3.Outcome? {
        choice.decide(id: id ?? choice.id, registration: registration, approve: approve, measure: { action, phase in
            self.samples.append(phase)
            self.duringRead(phase)
            guard let bytes = phase == .before ? self.beforeBytes : self.afterBytes else { return nil }
            return D3.Sample(operation: self.wrongOperation == phase ? UUID() : action.operation,
                             offer: self.wrongOffer == phase ? UUID() : action.offer,
                             index: self.wrongIndex == phase ? action.index + 1 : action.index,
                             volume: self.wrongVolume == phase ? "other" : "vol",
                             phase: phase, at: self.now + self.tick, bytes: bytes)
        }, perform: { action in
            self.effects.append(action.index)
            self.duringEffect()
            if !self.leaveInPlace { self.locations[action.item.trashed] = nil }
            return self.acknowledge ? action.operation : nil
        })
    }

    func testMoveAndPresentationGrantNoSecondEffect() throws {
        let moved = try XCTUnwrap(answer().get())
        let history = try ledger.read().cleaned
        XCTAssertNil(prepare(-1))
        XCTAssertNil(prepare(2))
        XCTAssertNil(prepare(target: "other"))
        XCTAssertNil(prepare(registration: "other"))
        XCTAssertNil(prepare(generation: 1))
        let choice = try XCTUnwrap(prepare(1))
        XCTAssertNotEqual(choice.id, card.id)
        XCTAssertNil(reply(choice, id: card.id))
        XCTAssertNil(reply(choice, registration: "other"))
        XCTAssertTrue(try XCTUnwrap(request()).secondChoices.isEmpty)
        XCTAssertTrue(effects.isEmpty && samples.isEmpty)
        let result = try XCTUnwrap(reply(choice))
        XCTAssertEqual(result.state, .completed)
        XCTAssertEqual(result.index, 1)
        XCTAssertEqual(result.offer, card.id)
        XCTAssertEqual(result.decision, choice.id)
        XCTAssertNotEqual(result.operation, result.decision)
        XCTAssertEqual(result.volume, "vol")
        XCTAssertEqual(result.before?.bytes, 100)
        XCTAssertEqual(result.after?.bytes, 137)
        XCTAssertEqual(result.deltaBytes, 37)
        XCTAssertNotNil(locations[u + ".away"])
        XCTAssertNil(locations[v + ".away"])
        XCTAssertEqual(reply(choice), result)
        XCTAssertEqual(request()?.secondChoices[choice.id], result)
        XCTAssertEqual(try answer().get(), moved)
        XCTAssertEqual(try ledger.read().cleaned, history)
        XCTAssertEqual(effects, [1])
        XCTAssertEqual(samples, [.before, .after])
    }

    func testKeptAndMissingReceiptsAreIneligible() throws {
        XCTAssertNil(prepare())
        XCTAssertNil(try answer(approve: false).get())
        XCTAssertNil(prepare())
    }

    func testCannotPresentOnUnknownChangedOrOccupiedLocations() throws {
        _ = try answer().get()
        volume = nil
        XCTAssertNil(prepare())
        volume = "vol"
        unreadable = u + ".away"
        XCTAssertNil(prepare())
        unreadable = nil
        locations[u] = "G"
        XCTAssertNil(prepare())
        locations[u] = nil
        locations[u + ".away"] = "other"
        XCTAssertNil(prepare())
        locations[u + ".away"] = nil
        XCTAssertNil(prepare())
    }

    func testDeclineAndExactExpiryAreTerminalButAllowFreshD2() throws {
        _ = try answer().get()
        let no = try XCTUnwrap(prepare())
        XCTAssertEqual(reply(no, approve: false)?.state, .cancelled)
        XCTAssertEqual(reply(no)?.state, .cancelled)
        let late = try XCTUnwrap(prepare(generation: 1))
        tick = 60
        XCTAssertEqual(reply(late)?.state, .expired)
        tick = 10
        XCTAssertEqual(reply(late)?.state, .expired)
        XCTAssertTrue(effects.isEmpty && samples.isEmpty)
        XCTAssertEqual(request([0], generation: 2)?.folders.first?.state, .putBack)
        XCTAssertEqual(calls, [u])
    }

    func testLostShareOrChangedFoldersInvalidateOutstandingDecision() throws {
        _ = try answer().get()
        let original = live
        let noShare = try XCTUnwrap(prepare())
        live = nil
        XCTAssertNil(reply(noShare))
        live = original
        XCTAssertNil(reply(noShare))
        let other = try XCTUnwrap(prepare())
        live = .init(registration: "P", folders: ["different": root.path])
        XCTAssertNil(reply(other))
        live = original
        XCTAssertNil(reply(other))
        let newPhone = try XCTUnwrap(prepare())
        live = .init(registration: "P2", folders: ["project": root.path])
        XCTAssertNil(reply(newPhone))
        XCTAssertTrue(effects.isEmpty && samples.isEmpty)
    }

    func testRestoredAndProcessingCannotBeSelectedOrRun() throws {
        _ = try answer().get()
        let pending = try XCTUnwrap(prepare())
        beforeWrite = { [unowned self] _ in
            XCTAssertNil(self.prepare(generation: 1))
            XCTAssertNil(self.reply(pending))
            return true
        }
        XCTAssertEqual(request([0])?.folders.first?.state, .putBack)
        XCTAssertNil(prepare(generation: 1))
        XCTAssertNil(reply(pending))
        XCTAssertTrue(effects.isEmpty)
    }

    func testSecondDecisionWinsOnceAndExcludesD2AndPeerDecision() throws {
        _ = try answer().get()
        let choice = try XCTUnwrap(prepare())
        let peer = try XCTUnwrap(prepare())
        duringEffect = { [unowned self] in
            let inProgress = self.request([0], generation: 1)
            XCTAssertEqual(inProgress?.inFlight, true)
            XCTAssertEqual(inProgress?.secondChoices[choice.id]?.state, .unknown)
            XCTAssertNil(self.prepare(generation: 1))
            XCTAssertNil(self.reply(peer))
            XCTAssertEqual(self.reply(choice)?.state, .unknown)
        }
        _ = reply(choice)
        duringEffect = {}
        let saved = try XCTUnwrap(request([0])?.secondChoices[choice.id])
        XCTAssertEqual(saved.state, .completed)
        locations[u + ".away"] = card.cache.items[0].fingerprint
        XCTAssertNil(prepare(generation: 1))
        _ = request([0], generation: 1)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(request([1], generation: 1)?.folders.last?.state, .putBack)
        XCTAssertEqual(calls, [v])
        XCTAssertEqual(request()?.secondChoices[choice.id], saved)
        XCTAssertEqual(effects, [0])
    }

    func testSwappedOrMissingTargetAfterPresentationConsumesOnlyDecision() throws {
        _ = try answer().get()
        let first = try XCTUnwrap(prepare())
        let original = locations[u + ".away"]
        locations[u + ".away"] = "different"
        XCTAssertEqual(reply(first)?.state, .blocked)
        locations[u + ".away"] = original
        XCTAssertEqual(reply(first)?.state, .blocked)
        let second = try XCTUnwrap(prepare(generation: 1))
        locations[u + ".away"] = nil
        XCTAssertEqual(reply(second)?.state, .blocked)
        XCTAssertTrue(effects.isEmpty && samples.isEmpty)
    }

    func testRecheckAfterMeasurementRejectsDriftAndRevocation() throws {
        _ = try answer().get()
        for n in 0..<5 {
            let selected = try XCTUnwrap(prepare(generation: n))
            duringRead = { [unowned self] _ in
                switch n {
                case 0: self.volume = "other"
                case 1: self.tick = 60
                case 2: self.locations[self.u] = "G"
                case 3: self.unreadable = self.u + ".away"
                default: self.live = nil
                }
            }
            let result = reply(selected)
            if n == 4 { XCTAssertNil(result) }
            else { XCTAssertEqual(result?.state, n == 1 ? .expired : .blocked) }
            tick = 1
            volume = "vol"
            locations[u] = nil
            unreadable = nil
        }
        XCTAssertTrue(effects.isEmpty)
    }

    func testCancelWhileMeasuringDoesNotRun() throws {
        _ = try answer().get()
        let selected = try XCTUnwrap(prepare())
        duringRead = { [unowned self] _ in _ = self.reply(selected, approve: false) }
        XCTAssertEqual(reply(selected)?.state, .cancelled)
        duringRead = { _ in }
        XCTAssertEqual(reply(selected)?.state, .cancelled)
        XCTAssertTrue(effects.isEmpty)
    }

    func testNoUsableBeforeMeasurementNoEffect() throws {
        _ = try answer().get()
        for n in 0..<4 {
            beforeBytes = n == 0 ? nil : (n == 1 ? -1 : 100)
            wrongOperation = n == 2 ? .before : nil
            wrongVolume = n == 3 ? .before : nil
            let result = reply(try XCTUnwrap(prepare(generation: n)))
            XCTAssertEqual(result?.state, .blocked)
            XCTAssertNil(result?.deltaBytes)
        }
        XCTAssertTrue(effects.isEmpty)
    }

    func testAfterMeasurementCannotBorrowAnotherVolumeOrItem() throws {
        _ = try answer().get()
        wrongVolume = .after
        let a = reply(try XCTUnwrap(prepare()))
        XCTAssertEqual(a?.state, .completed)
        XCTAssertNil(a?.deltaBytes)
        wrongVolume = nil
        wrongOperation = .after
        let b = reply(try XCTUnwrap(prepare(1, generation: 1)))
        XCTAssertEqual(b?.state, .completed)
        XCTAssertNil(b?.deltaBytes)
        XCTAssertEqual(effects, [0, 1])
    }

    func testMeasuredZeroIsNotMissing() throws {
        _ = try answer().get()
        afterBytes = 100
        XCTAssertEqual(reply(try XCTUnwrap(prepare()))?.deltaBytes, 0)
        afterBytes = nil
        let missing = reply(try XCTUnwrap(prepare(1, generation: 1)))
        XCTAssertEqual(missing?.state, .completed)
        XCTAssertNil(missing?.deltaBytes)
    }

    func testNegativeFreeChangeIsPreserved() throws {
        _ = try answer().get()
        afterBytes = 95
        XCTAssertEqual(reply(try XCTUnwrap(prepare()))?.deltaBytes, -5)
    }

    func testLostEffectConfirmationStaysUnknownDespiteAbsence() throws {
        _ = try answer().get()
        acknowledge = false
        let decision = try XCTUnwrap(prepare())
        let unknown = try XCTUnwrap(reply(decision))
        XCTAssertEqual(unknown.state, .unknown)
        XCTAssertNil(unknown.deltaBytes)
        XCTAssertNil(locations[u + ".away"])
        XCTAssertEqual(request()?.secondChoices[decision.id], unknown)
        XCTAssertEqual(reply(decision), unknown)
        XCTAssertEqual(samples, [.before])
        XCTAssertEqual(effects, [0])
    }

    func testPositiveResponseWithoutAbsenceIsNotSuccess() throws {
        _ = try answer().get()
        leaveInPlace = true
        let decision = try XCTUnwrap(prepare())
        XCTAssertEqual(reply(decision)?.state, .unknown)
        XCTAssertNil(prepare(generation: 1))
        _ = request([0], generation: 1)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(effects, [0])
    }
}

extension PhoneCacheReturnTests {
    func testClaimMustStillBeReadableAfterMeasurement() throws {
        _ = try answer().get()
        let decision = try XCTUnwrap(prepare())
        duringRead = { [unowned self] phase in
            if phase == .before {
                do { try self.ledger.update { $0.version = 2 } }
                catch { XCTFail("synthetic record unavailable: \(error)") }
            }
        }
        XCTAssertNil(reply(decision))
        XCTAssertEqual(effects, [])
        XCTAssertEqual(samples, [.before])
    }

    func testClockRollbackAfterConfirmationCannotProduceACompletionTimeBeforeDecision() throws {
        _ = try answer().get()
        let decision = try XCTUnwrap(prepare())
        tick = 5
        duringEffect = { [unowned self] in self.tick = 2 }
        let result = try XCTUnwrap(reply(decision))
        XCTAssertEqual(result.state, .unknown)
        XCTAssertNil(result.completedAt)
        XCTAssertNil(result.deltaBytes)
        XCTAssertEqual(effects, [0])
    }

    func testResultStorageInterruptionDoesNotExposeSuccessOrPermitEitherOperation() throws {
        _ = try answer().get()
        let decision = try XCTUnwrap(prepare())
        var snapshot: Data?
        duringEffect = { [unowned self] in
            do {
                snapshot = try Data(contentsOf: self.ledger.url)
                try self.ledger.update { $0.version = 2 }
            } catch { XCTFail("synthetic storage failure injection: \(error)") }
        }
        XCTAssertNil(reply(decision))
        try XCTUnwrap(snapshot).write(to: ledger.url)
        let replay = try XCTUnwrap(request([0], generation: 1))
        XCTAssertTrue(replay.inFlight)
        XCTAssertEqual(replay.secondChoices[decision.id]?.state, .unknown)
        XCTAssertNil(replay.secondChoices[decision.id]?.deltaBytes)
        XCTAssertEqual(reply(decision)?.state, .unknown)
        XCTAssertNil(prepare(generation: 1))
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(effects, [0])
    }

    func testRevocationDuringEffectSuppressesAfterReadAndHidesHistory() throws {
        _ = try answer().get()
        let active = live
        let decision = try XCTUnwrap(prepare())
        duringEffect = { [unowned self] in self.live = nil }
        XCTAssertNil(reply(decision))
        XCTAssertNil(request())
        live = active
        XCTAssertEqual(request()?.secondChoices[decision.id]?.state, .unknown)
        XCTAssertNil(prepare(generation: 1))
        XCTAssertEqual(effects, [0])
        XCTAssertEqual(samples, [.before])
    }
}

extension PhoneCacheReturnTests {
    func testUnidentifiedVolumeIsNotEvidence() throws {
        _ = try answer().get()
        for bad in ["", " ", "vol\n"] {
            volume = bad
            XCTAssertNil(prepare())
        }
        XCTAssertTrue(effects.isEmpty && samples.isEmpty)
    }

    func testUnknownAndReplacedBeforeFinalCheckDoNotGrantRetry() throws {
        _ = try answer().get()
        let first = try XCTUnwrap(prepare())
        let fingerprint = locations[u + ".away"]
        duringRead = { [unowned self] _ in self.locations[self.u + ".away"] = "other" }
        XCTAssertEqual(reply(first)?.state, .blocked)
        XCTAssertEqual(locations[u + ".away"], "other")
        locations[u + ".away"] = fingerprint
        XCTAssertEqual(reply(first)?.state, .blocked)
        XCTAssertTrue(effects.isEmpty)
    }
}

extension PhoneCacheReturnTests {
    func testSameOperationAndVolumeCannotSubstituteAnotherReceiptOrItem() throws {
        _ = try answer().get()
        wrongIndex = .before
        XCTAssertEqual(reply(try XCTUnwrap(prepare()))?.state, .blocked)
        wrongIndex = nil
        wrongOffer = .before
        XCTAssertEqual(reply(try XCTUnwrap(prepare(generation: 1)))?.state, .blocked)
        XCTAssertTrue(effects.isEmpty)
        wrongOffer = nil
        wrongIndex = .after
        let uResult = reply(try XCTUnwrap(prepare(generation: 2)))
        XCTAssertEqual(uResult?.state, .completed)
        XCTAssertNil(uResult?.deltaBytes)
        wrongIndex = nil
        wrongOffer = .after
        let vResult = reply(try XCTUnwrap(prepare(1, generation: 3)))
        XCTAssertEqual(vResult?.state, .completed)
        XCTAssertNil(vResult?.deltaBytes)
        XCTAssertEqual(effects, [0, 1])
    }
}
