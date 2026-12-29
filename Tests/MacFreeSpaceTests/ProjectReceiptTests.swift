import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

final class ProjectReceiptTests: XCTestCase {
    private typealias Live = PhoneCacheDesk.Live
    private final class Fixture: @unchecked Sendable {
        let root: URL
        let store: ProjectReadingStore
        var keeper: ProjectReadingKeeper
        var rows: [ProjectCatalog.Entry] = []
        let now = Date(timeIntervalSince1970: 4_102_444_800)
        let volume = UUID()
        var phone = CacheDecision()
        var entries = [String: String]()
        var moves = 0, restores = 0, actions = 0
        var ledger: CacheLedger { CacheLedger(url: root.appendingPathComponent("history.json")) }

        init() throws {
            let tmp = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
            // Orca names a project folder by its standard path; under /private/var that is the /var form.
            let parent = try XCTUnwrap(BuildCaches.realRoot(URL(fileURLWithPath: tmp))).standardizedFileURL
                .appendingPathComponent(UUID().uuidString)
            root = parent.appendingPathComponent("Example", isDirectory: true)
            store = ProjectReadingStore(folder: parent)
            keeper = ProjectReadingKeeper(store: store)
            keeper.use(registration: "phone")
            let home = root.appendingPathComponent(".build")
            let config = home.appendingPathComponent("fixture/debug")
            let item = config.appendingPathComponent("part.build")
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
            try Data([1]).write(to: item.appendingPathComponent("part"))
            try Data("{}".utf8).write(to: home.appendingPathComponent("workspace-state.json"))
            try Data("{}".utf8).write(to: config.appendingPathComponent("description.json"))
            // The Mac finds and moves folders by their real path.
            entries[try XCTUnwrap(BuildCaches.realRoot(item)).path] = ResultBundles.describe(item).fingerprint
            try register()
        }

        func catalog(remote: String = "alpha", name: String = "Demo") throws -> [ProjectCatalog.Entry] {
            let repo: [String: Any] = ["id": "repo-7", "kind": "git", "displayName": name,
                "path": root.path, "gitRemoteIdentity": ["canonicalKey": "github.com/fixture/" + remote]]
            return ProjectCatalog.parse(try JSONSerialization.data(withJSONObject: ["ok": true, "repos": [repo]]))
        }

        func register(remote: String = "alpha", setup: String = "local-1", name: String = "Demo") throws {
            rows = try catalog(remote: remote, name: name)
            keeper.update(catalog: rows)
            let id = try XCTUnwrap(rows.first?.project.id)
            let binding = OrcaWorkspaces.Binding(repoId: "repo-7", projectId: "github:fixture/" + remote,
                                                 setupId: setup).registrationKey
            if keeper.reading.contains(id), keeper.confirm(project: id, registration: binding) { return }
            XCTAssertTrue(keeper.asking.contains(id))
            let question = try XCTUnwrap(keeper.question)
            XCTAssertEqual(keeper.receive(ProjectAnswer(question: question.id, reading: [id])), .saved)
            XCTAssertTrue(keeper.confirm(project: id, registration: binding))
        }

        func live(_ tag: String = "phone") -> Live {
            Live(registration: tag, folders: keeper.cacheFolders(in: rows))
        }

        func desk(_ value: Live) -> PhoneCacheDesk {
            let io = ResultCleanup.RestoreIO(probe: { [self] path, expected in
                guard let actual = entries[path] else { return .absent }
                return actual == expected ? .matching : .different
            }, putBack: { [self] _ in restores += 1; return true })
            var tools = PhoneCacheDesk.Tools(now: { self.now }, activity: .init(openFiles: { _ in false },
                working: { _ in false }, reproducible: { _ in true }), ledger: ledger,
                spent: SpentApprovals(url: root.appendingPathComponent("spent.json")),
                free: { _ in 98 }, restoreIO: io, mover: { [self] url in
                    moves += 1
                    let out = root.appendingPathComponent("virtual")
                    entries[out.path] = entries.removeValue(forKey: url.path)
                    return out
                }, confirm: { [self] in $0.path == root.path })
            tools.second = .init(readVolume: { [self] path in
                guard let value = entries[path] else { return nil }
                return .init(path: path, fingerprint: value, volume: volume, freeBytes: 0)
            }, measure: { _, _ in nil }, perform: { [self] _ in actions += 1; return nil })
            let desk = PhoneCacheDesk(tools: tools, eligible: { _ in true })
            desk.update(value)
            return desk
        }

        func move(_ value: Live) throws -> CacheAnswer {
            let d = desk(value)
            d.searchIfNeeded()
            d.settle()
            let offer = try XCTUnwrap(d.cacheOffer)
            phone.receive(offer: offer, outcome: nil, now: 0, shared: true)
            let answer = try XCTUnwrap(phone.choose(offer, approve: true, now: 1))
            d.receive(answer, registration: "phone")
            d.settle()
            XCTAssertEqual(d.cacheOutcome?.state, .moved)
            phone.receive(offer: nil, outcome: d.cacheOutcome, now: 2, shared: true)
            XCTAssertEqual(phone.outcome?.state, .moved)
            XCTAssertEqual(moves, 1)
            return answer
        }

        func check(_ answer: CacheAnswer, on live: Live, visible: Bool, label: String) throws {
            let original = try ledger.read()
            let d = desk(live)
            let query = CacheReturnRequest(offer: answer.offer, target: answer.target, revision: answer.revision)
            d.receive(answer, registration: "phone")
            d.settle()
            d.receive(query, registration: "phone")
            d.settle()
            let view = try XCTUnwrap(d.cacheReturn)
            let replay = d.cacheOutcome?.state == .moved
            let shown = view.folders?.first?.state == .moved
            d.askSecond(for: query, on: view, index: 0, expires: now.addingTimeInterval(60), registration: "phone")
            d.settle()
            let question = d.cacheReturn?.question != nil
            if !visible {
                let back = CacheReturnRequest(offer: answer.offer, target: answer.target, revision: answer.revision,
                                             choice: .init(look: view.look, generation: view.generation, indices: [0]))
                d.receive(back, registration: "phone")
                d.settle()
            }
            print(label, "replay", replay, "folders", shown, "question", question, "restore", restores)
            XCTAssertEqual(replay, visible, label)
            XCTAssertEqual(shown, visible, label)
            XCTAssertEqual(question, visible, label)
            XCTAssertEqual(restores, 0)
            XCTAssertEqual(actions, 0)
            XCTAssertEqual(moves, 1)
            XCTAssertTrue(try ledger.read() == original, "preserve receipt and progress")
        }
    }

    func testDiskReadingConsentAfterRemovingTheLastVerifiedFolder() throws {
        let f = try Fixture()
        let tag = "phone"
        let disk = f.volume
        let source = ReadGapHost.Live(registration: tag, diskShared: true, sharing: .receive,
            grant: .init(phone: .init(mac: "mac", registration: tag, generation: "first"),
                         epoch: "grant", volume: disk, agent: "reader", agentMac: "mac",
                         canRead: true, canPropose: true, alreadyListed: false, validFrom: 0, validUntil: 600))
        var time = ReadGapHost.Time(now: 0, uptime: 1)
        let host = ReadGapHost(folder: f.root, clock: { time })
        var phone = ReadGapPhone(registration: tag)
        let desk = f.desk(f.live())
        var bells = 0
        func current() -> Live? {
            Live.current(registration: tag, folders: f.keeper.cacheFolders(in: f.rows),
                         diskShared: true, sharing: .receive)
        }
        func sample(_ second: Int) throws -> ReadGapHost.Frame? {
            time = .init(now: Double(second), uptime: Double(second + 1))
            let failure = DiskReading.read(volume: { disk.uuidString }, capacity: { throw CocoaError(.fileReadUnknown) })
            return try host.observe(failure, at: time, connected: true) { source }
        }
        func exchange(_ second: Int, expecting phase: ReadGapConsent.Phase) throws -> ReadGapHost.Frame {
            let live = current()
            desk.update(live)
            let frame = try XCTUnwrap(sample(second))
            let poll = MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                               receipt: nil, storage: .init(notice: nil, reply: nil), phoneSharing: .receive,
                               projectQuestion: f.keeper.question, cacheOffer: desk.cacheOffer,
                               cacheShared: live != nil, cacheReturn: desk.cacheReturn)
                .withReadGap(frame).fittingRoom()
            XCTAssertTrue(try host.maySend(frame) { source })
            let sent = try Wire.decode(MacPoll.self, body: Wire.encode(poll).dropFirst(4))
            XCTAssertEqual(sent.cacheShared, live != nil)
            XCTAssertNil(sent.cacheOffer)
            XCTAssertNil(sent.cacheReturn)
            XCTAssertEqual(sent.readGap?.phase, phase)
            XCTAssertEqual(sent.readGapReceipt, frame.receipt)
            if phone.receive(sent, registration: tag, now: time.now, markNew: { _ in true }) == .bell { bells += 1 }
            return frame
        }
        func decide(_ choice: ReadGapConsent.Choice, on frame: ReadGapHost.Frame) throws {
            XCTAssertTrue(phone.choose(choice, for: try XCTUnwrap(phone.card), now: time.now))
            let answer = try XCTUnwrap(phone.outbound(registration: tag, now: time.now))
            let status = PhoneStatus(action: nil, readGapAnswer: answer)
            let saved = try XCTUnwrap(host.receive(status, from: tag, for: frame) { source })
            XCTAssertTrue(saved.saved)
            XCTAssertEqual(saved.id, answer.id)
            desk.receive(status.cacheAnswer, status.cacheReturn, live: current(), registration: tag)
        }
        XCTAssertNotNil(current())
        for t in stride(from: 0, to: 120, by: 5) { XCTAssertNil(try sample(t)) }
        try decide(.accept, on: exchange(120, expecting: .pending))
        _ = try exchange(121, expecting: .accepted)
        XCTAssertTrue(f.keeper.choose(reading: []))
        XCTAssertNil(current())
        try decide(.revoke, on: exchange(122, expecting: .accepted))
        _ = try exchange(123, expecting: .revoked)
        XCTAssertEqual(bells, 1)
        XCTAssertEqual(f.moves + f.restores + f.actions, 0)
    }

    func testRemoteOnly() throws { try replacement(remote: "beta", setup: "local-1", label: "remote") }
    func testSetupOnly() throws { try replacement(remote: "alpha", setup: "local-2", label: "setup") }

    private func replacement(remote: String, setup: String, label: String) throws {
        let f = try Fixture()
        let a = f.live()
        let answer = try f.move(a)
        let identity = PhoneCacheOffer.Root(f.root)
        try f.register(remote: remote, setup: setup)
        let b = f.live()
        XCTAssertEqual(a.folders, b.folders)
        XCTAssertEqual(a.registration, b.registration)
        XCTAssertEqual(a.revision, b.revision)
        XCTAssertNotNil(identity)
        XCTAssertEqual(identity, PhoneCacheOffer.Root(f.root))
        try f.check(answer, on: b, visible: false, label: label)
    }

    func testSettingsInThisReplyCannotAuthorizeAnEarlierCacheAnswer() throws {
        for change in ["unchanged", "stop receiving", "stop reading", "choose again"] {
            let f = try Fixture()
            var sharing = PhoneSharingKeeper(startingMacWith: .init(folder: f.root))
            sharing.use(registration: "phone")
            XCTAssertTrue(sharing.choose(.receive))
            let d = f.desk(f.live())
            d.searchIfNeeded()
            d.settle()
            let card = try XCTUnwrap(d.cacheOffer)
            let answer = CacheAnswer(offer: card.id, target: card.target, revision: card.revision, approve: true)
            let question = try XCTUnwrap(f.keeper.question)
            let revision = sharing.revision
            let status = PhoneStatus(action: nil,
                sharingAnswer: change == "stop receiving" ? .init(choice: .decline, revision: revision) : nil,
                projectAnswer: change == "stop reading" || change == "choose again"
                    ? .init(question: question.id, reading: change == "stop reading" ? [] : question.reading) : nil,
                cacheAnswer: answer)
            if let setting = status.sharingAnswer { sharing.receive(setting, respondingTo: revision) }
            if let selection = status.projectAnswer { XCTAssertEqual(f.keeper.receive(selection), .saved) }
            let live = Live.current(registration: "phone", folders: f.keeper.cacheFolders(in: f.rows),
                                    diskShared: true, sharing: sharing.value, reply: status)
            d.receive(status.cacheAnswer, status.cacheReturn, live: live, registration: "phone")
            d.settle()
            let expected = change == "unchanged" ? 1 : 0
            XCTAssertEqual(f.moves, expected, change)
            XCTAssertEqual(try f.ledger.read().cleaned.count, expected, change)
            if expected == 0 {
                XCTAssertNil(d.cacheOffer)
                XCTAssertTrue(sharing.choose(.receive))
                XCTAssertTrue(f.keeper.choose(reading: question.reading))
                try f.register()
                d.receive(answer, nil, live: f.live(), registration: "phone")
                d.settle()
                XCTAssertEqual(f.moves, 0, change)
            }
            XCTAssertEqual(f.restores + f.actions, 0)
        }
    }

    func testRestartAndRename() throws {
        let f = try Fixture()
        let answer = try f.move(f.live())
        f.keeper.finish()
        f.keeper = ProjectReadingKeeper(store: f.store)
        f.keeper.use(registration: "phone")
        try f.register(name: "Renamed")
        try f.check(answer, on: f.live(), visible: true, label: "same")
    }

    func testUnverifiedRestartAndWithdrawal() throws {
        let f = try Fixture()
        let original = f.live()
        let answer = try f.move(original)
        f.keeper = ProjectReadingKeeper(store: f.store)
        f.keeper.use(registration: "phone")
        f.keeper.update(catalog: f.rows)
        XCTAssertTrue(f.live().folders.isEmpty)
        try f.check(answer, on: f.live(), visible: false, label: "unverified")
        XCTAssertEqual(f.keeper.question?.paused, true)
        XCTAssertTrue(f.keeper.choose(reading: Array(original.folders.keys)))
        XCTAssertTrue(f.live().folders.isEmpty, "A new selection alone cannot verify the setup.")
        try f.register()
        XCTAssertEqual(f.live(), original)
        XCTAssertTrue(f.live("different").folders.isEmpty)
        XCTAssertTrue(f.keeper.choose(reading: []))
        try f.check(answer, on: f.live(), visible: false, label: "withdrawn")
    }

    func testDuplicateOrMissingCatalogRow() throws {
        let f = try Fixture()
        let answer = try f.move(f.live())
        f.rows += try f.catalog(remote: "beta")
        XCTAssertTrue(f.live().folders.isEmpty)
        try f.check(answer, on: f.live(), visible: false, label: "ambiguous")
        f.rows = []
        try f.check(answer, on: f.live(), visible: false, label: "missing")
    }

    func testOldUnboundReceiptRemainsIntact() throws {
        let f = try Fixture()
        let legacy = Live(registration: "phone", folders: f.keeper.chosenFolders(in: f.rows))
        let answer = try f.move(legacy)
        let bytes = try Data(contentsOf: f.ledger.url)
        let old = try XCTUnwrap(PhoneCacheOffer.returnSource(in: f.ledger.read(), id: answer.offer,
            target: answer.target, revision: answer.revision, registration: "phone"))
        XCTAssertNil(old.scope.projectBinding)
        try f.check(answer, on: f.live(), visible: false, label: "legacy")
        XCTAssertEqual(try Data(contentsOf: f.ledger.url), bytes)
    }

    func testSameDeskRetiresVisibleQuestionAndStaleChoice() throws {
        let f = try Fixture()
        let a = f.live()
        let answer = try f.move(a)
        let d = f.desk(a)
        let query = try XCTUnwrap(f.phone.returnRequest)
        d.receive(query, registration: "phone")
        d.settle()
        let view = try XCTUnwrap(d.cacheReturn)
        d.askSecond(for: query, on: view, index: 0, expires: f.now.addingTimeInterval(60), registration: "phone")
        d.settle()
        f.phone.receive(offer: nil, outcome: nil, now: 3, shared: true, returned: d.cacheReturn)
        let key = try XCTUnwrap(f.phone.secondQuestion(now: 4))
        XCTAssertTrue(f.phone.chooseSecond(key, choice: .approvePermanently, now: 4))
        let late = try XCTUnwrap(f.phone.takeReturnRequest(now: 5))
        let before = try f.ledger.read()
        try f.register(setup: "local-2")
        d.receive(nil, late, live: f.live(), registration: "phone")
        d.settle()
        XCTAssertNil(d.cacheReturn?.question)
        XCTAssertNil(d.cacheReturn?.folders)
        XCTAssertEqual(f.actions, 0)
        XCTAssertEqual(f.restores, 0)
        XCTAssertTrue(try f.ledger.read() == before)
        try f.register()
        try f.check(answer, on: f.live(), visible: true, label: "A-again")
    }

    func testPhoneKeepsRecordButOnlyShowsCurrentProject() throws {
        let f = try Fixture()
        let a = f.live()
        let answer = try f.move(a)
        let saved = f.phone.saved
        let query = try XCTUnwrap(f.phone.returnRequest)
        let d = f.desk(a)
        d.receive(query, registration: "phone")
        d.settle()
        f.phone.receive(offer: nil, outcome: nil, now: 3, shared: true, returned: d.cacheReturn)
        XCTAssertEqual(f.phone.outcome?.state, .moved)
        XCTAssertTrue(f.phone.canPutBack(0))
        try f.register(remote: "beta")
        d.receive(nil, query, live: f.live(), registration: "phone")
        d.settle()
        let denied = try XCTUnwrap(d.cacheReturn)
        XCTAssertNil(denied.folders)
        f.phone.receive(offer: nil, outcome: nil, now: 4, shared: true, returned: denied)
        XCTAssertFalse(f.phone.canPutBack(0))
        XCTAssertNil(f.phone.outcome?.folders)
        XCTAssertEqual(f.phone.saved, saved)
        f.phone = CacheDecision(restoring: try JSONDecoder().decode(CacheDecision.Saved.self,
            from: JSONEncoder().encode(f.phone.saved)))
        XCTAssertNil(f.phone.outcome?.folders)
        XCTAssertEqual(f.phone.returnRequest, query)
        // A duplicate of the original move is not a fresh lookup of its current project.
        f.phone.receive(offer: nil, outcome: saved.outcome, now: 4.5, shared: true)
        XCTAssertNil(f.phone.outcome)
        XCTAssertEqual(f.phone.saved, saved)
        try f.register()
        d.receive(nil, query, live: f.live(), registration: "phone")
        d.settle()
        f.phone.receive(offer: nil, outcome: nil, now: 5, shared: true, returned: d.cacheReturn)
        XCTAssertEqual(f.phone.outcome?.offer, answer.offer)
        XCTAssertEqual(f.phone.outcome?.folders, saved.outcome?.folders)
        XCTAssertTrue(f.phone.canPutBack(0))
        XCTAssertEqual(f.restores, 0)
        XCTAssertEqual(f.moves, 1)
    }

    func testProofIsLocalOnly() throws {
        let f = try Fixture()
        let live = f.live()
        let answer = try f.move(live)
        let source = try XCTUnwrap(PhoneCacheOffer.returnSource(in: f.ledger.read(), id: answer.offer,
            target: answer.target, revision: answer.revision, registration: "phone"))
        let binding = try XCTUnwrap(source.scope.projectBinding)
        let d = f.desk(live)
        d.receive(f.phone.returnRequest, registration: "phone")
        d.settle()
        let encoder = JSONEncoder()
        let parts = try [encoder.encode(f.keeper.question), encoder.encode(f.phone.saved),
                         encoder.encode(answer), encoder.encode(d.cacheReturn)]
        for value in parts {
            let json = String(decoding: value, as: UTF8.self)
            for secret in [binding, "projectBinding", "local-1", "repo-7", "fixture/alpha",
                           "github.com", "github:", f.root.deletingLastPathComponent().lastPathComponent] {
                XCTAssertFalse(json.contains(secret))
            }
        }
    }

    func testFreshMoveCanUseMacRowsWithoutLocalRowNames() throws {
        let f = try Fixture()
        let answer = try f.move(f.live())
        let d = f.desk(f.live())
        let query = try XCTUnwrap(f.phone.returnRequest)
        d.receive(query, registration: "phone")
        d.settle()
        let view = try XCTUnwrap(d.cacheReturn)
        d.askSecond(for: query, on: view, index: 0, expires: f.now.addingTimeInterval(60), registration: "phone")
        d.settle()
        var phone = CacheDecision(restoring: .init(answer: answer))
        phone.receive(offer: nil, outcome: .init(offer: answer.offer, state: .moved),
                      now: 3, shared: true, returned: d.cacheReturn)
        XCTAssertNotNil(phone.secondQuestion(now: 4))
        XCTAssertTrue(phone.canPutBack(0))
    }

    func testReopenedPhoneDoesNotRevealReceiptOnMismatchedRows() throws {
        let f = try Fixture()
        let answer = try f.move(f.live())
        let saved = f.phone.saved
        var phone = CacheDecision(restoring: saved)
        let foreign = CacheReturnView(offer: answer.offer, look: UUID(), generation: 0, inFlight: false,
                                      folders: [.init(name: "different", state: .moved)])
        phone.receive(offer: nil, outcome: nil, now: 3, shared: true, returned: foreign)
        XCTAssertNil(phone.outcome)
        XCTAssertFalse(phone.canPutBack(0))
        XCTAssertEqual(phone.saved, saved)
    }
}
