import Foundation
import MacLoungeKit
import XCTest
@testable import MacFreeSpace

final class CacheTrialWatchTests: XCTestCase {
    func testCompletedReceiptAndFirstCreation() throws { try WatchScenario.receipts() }
    func testOnlyUnbrokenHistoryFromCompletion() throws { try WatchScenario.continuity() }
    func testRegistrationWithdrawalAndRetention() throws { try WatchScenario.authorization() }
    func testSourceAndStorageAcrossRestart() throws { try WatchScenario.persistence() }
}

private final class WatchFixture: @unchecked Sendable {
    struct Failure: Error { let line: Int }
    static let moved = 1_800_000_000
    static let day = 86_400
    static let moveSeq = 5
    let root: URL
    let offer = UUID()
    let volume = UUID()
    let live: PhoneCacheDesk.Live
    let scope: PhoneCacheOffer.Scope
    let project: String
    var survey: CacheSurvey
    let ledger: CacheLedger
    let binding: CacheSurvey.Binding
    var now = moved + day
    var allowed = true
    var alias = "registered-alias"
    var reads = 0
    var onAccess: () -> Void = {}
    var checkpoint: URL { directory.appendingPathComponent("Watch").appendingPathComponent(offer.uuidString + ".json") }
    func reopen() {
        survey = .init(file: .init(url: root.appendingPathComponent("cursor")),
                       windows: .init(url: root.appendingPathComponent("windows")), volume: { _ in nil })
        survey.update(live)
        survey.sample(volume: volume, capacity: 9_000_000)
    }
    var directory: URL { root.appendingPathComponent("observations") }
    var time: Date { Date(timeIntervalSince1970: Double(now)) }
    var link: CacheTrialLink {
        .init(directory: directory, enrollment: { _ in .participating },
              current: { [unowned self] purpose, project in
                  onAccess()
                  guard allowed, purpose == .observe, project == self.project else { return nil }
                  return .init(live: live, project: project, registrationAlias: alias, binding: binding)
              }, project: { _ in nil }, held: { _ in })
    }

    static func isolated(_ body: (WatchFixture) throws -> Void) throws {
        guard let temp = ProcessInfo.processInfo.environment["TMPDIR"], temp.hasPrefix("/") else {
            throw Failure(line: #line)
        }
        let folder = URL(fileURLWithPath: temp, isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let result = Result { try body(WatchFixture(folder)) }
        try FileManager.default.removeItem(at: folder)
        try result.get()
    }

    private init(_ folder: URL) throws {
        root = folder
        let path = folder.appendingPathComponent("Fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        var keeper = ProjectReadingKeeper(store: .init(folder: folder))
        keeper.use(registration: "private-phone")
        let repo: [String: Any] = ["id": "repo-test", "kind": "git", "displayName": "Fixture", "path": path.path,
                                   "gitRemoteIdentity": ["canonicalKey": "github.com/fixture/test"]]
        let catalog = ProjectCatalog.parse(try JSONSerialization.data(withJSONObject: ["ok": true, "repos": [repo]]))
        keeper.update(catalog: catalog)
        guard let id = catalog.first?.project.id, let question = keeper.question else {
            throw Failure(line: #line)
        }
        _ = keeper.receive(ProjectAnswer(question: question.id, reading: [id]))
        let association = OrcaWorkspaces.Binding(repoId: "repo-test", projectId: "github:fixture/test", setupId: "fixture")
        guard keeper.confirm(project: id, registration: association.registrationKey) else { throw Failure(line: #line) }
        live = .init(registration: "private-phone", folders: keeper.cacheFolders(in: catalog))
        project = id
        guard let scope = live.scope(path) else { throw Failure(line: #line) }
        self.scope = scope
        survey = CacheSurvey(file: .init(url: folder.appendingPathComponent("cursor")),
                             windows: .init(url: folder.appendingPathComponent("windows")), volume: { _ in nil })
        survey.update(live)
        survey.sample(volume: volume, capacity: 9_000_000)
        ledger = .init(url: folder.appendingPathComponent("local-record"))
        guard let job = survey.jobScope(project: id) else { throw Failure(line: #line) }
        binding = .init(device: job.deviceID, registration: alias, grant: job.grant, selection: live.revision,
                        proposal: "plan", evidence: "basis", current: 1, sequence: 1)
        let previous = Self.moved - 3
        let rule: [String: Any] = ["device": job.deviceID, "key": "cache.min_idle_days",
                                    "at": previous, "days": 7, "version": 1]
        let terms = try JSONDecoder().decode(CacheTrialLink.Terms.self, from: JSONSerialization.data(
            withJSONObject: ["survey": rule, "decision": NSNull(), "end": NSNull()]))
        let measured = Date(timeIntervalSince1970: Double(previous))
        let proposal = PhoneCacheDesk.Proposal(
            offer: offer, scope: scope, target: "private-target",
            cache: .init(home: path.path, project: path.path, tool: .swiftPM, part: .intermediates, items: [], folders: []),
            stamp: .init(at: measured, sequence: 1))
        let audit = CacheSurvey.Audit(offer: offer, selectionRevision: live.revision, proposedAt: previous,
                                      proposalSeq: 1, version: 1, allocatedBytes: 800, idleSeconds: Self.day * 8)
        let fact = try CacheTrialLink.Fact(audit, proposal: proposal, terms: terms, grant: (scope, binding, measured))
        try link.file(offer).write(JSONEncoder().encode(fact), permissions: 0o600)
        try commit()
    }

    private struct Saved: Encodable {
        let id: UUID
        let scope: PhoneCacheOffer.Scope
        let root: PhoneCacheOffer.Root
        let approve: Bool
        let target = "private-target"
        let outcome: [String: [String: CacheReceipt]]
    }

    // No objects are moved. Only the synthetic C4 receipt, stamps and volume pairs are written.
    func commit(approved: Bool = true, complete: Bool = true, volumes: Bool = true, mixed: Bool = false,
                through: Int = 40, restored: Int? = nil) throws {
        let paths = ["A.build", "B.build"].map { scope.root.appendingPathComponent($0).path }
        let moved = paths.map { ResultReceipt.Moved(original: $0, trashed: $0 + ".virtual", fingerprint: "private-fingerprint") }
        let date = Date(timeIntervalSince1970: Double(Self.moved))
        var receipt = CacheReceipt(cache: "opaque", planned: paths, moved: moved, allocated: 800, regenerated: true,
                                   freeBefore: nil, freeAfter: nil, at: date - 1)
        if volumes {
            let pairs: [(CacheReceipt.Reading?, CacheReceipt.Reading?)] = moved.enumerated().map { i, m in
                let disk = mixed && i == 1 ? UUID() : volume
                return (.init(path: m.original, fingerprint: m.fingerprint, volume: disk, freeBytes: 400),
                        .init(path: m.trashed, fingerprint: m.fingerprint, volume: disk, freeBytes: 401))
            }
            receipt = receipt.recordingVolumes(offer: offer, pairs: pairs)
        }
        guard let root = PhoneCacheOffer.Root(scope.root) else { throw Failure(line: #line) }
        let saved = Saved(id: offer, scope: scope, root: root, approve: approved, outcome: ["moved": ["_0": receipt]])
        let bytes = try CacheMoveBridge.encode(saved, plan: nil)
        let json: [String: Any] = ["version": 1, "cleaned": [], "phoneResults": [offer.uuidString: bytes.base64EncodedString()]]
        var book = try JSONDecoder().decode(CacheRecord.self, from: JSONSerialization.data(withJSONObject: json))
        book.hostSequence = through
        var stamps = CacheHostTimes(proposed: .init(at: date - 3, sequence: 1),
                                    moved: complete ? .init(at: date, sequence: Self.moveSeq) : nil)
        if let restored {
            stamps.restored = [0: .init(at: Date(timeIntervalSince1970: Double(restored)), sequence: 35)]
            book.phoneReturns = [offer.uuidString: .init(generation: 1, finished: [0])]
        }
        book.hostStamps = [offer.uuidString: stamps]
        try ledger.update { $0 = book }
    }

    func ordinary() throws -> CacheTrialLink.Entry {
        try link.entry(offer: offer, project: project, survey: survey, ledger: ledger, at: time).get()
    }
}

private enum WatchScenario {
    typealias F = WatchFixture
    typealias W = CacheTrialWatch
    static let start = F.moved
    static let end = F.moved + F.day

    static func require(_ condition: Bool, line: Int = #line) throws {
        if !condition { throw F.Failure(line: line) }
    }

    static func receipt(_ f: F, through: Int = end, creation: Int? = nil) throws -> W.Journal {
        guard let original = try f.ordinary().watchTarget else { throw F.Failure(line: #line) }
        var changes: [W.Change] = []
        if let creation {
            changes.append(.init(row: original.rows[1], kind: .created,
                                 stamp: .init(at: creation, sequence: 6, reference: "source-new")))
        }
        let order = W.Order(issuer: "local-order", device: f.binding.device, registration: f.alias, project: f.project,
                            grant: f.binding.grant, selection: f.live.revision, moveSequence: F.moveSeq, movedAt: start, through: 50)
        let coverage = original.rows.enumerated().map { index, token in
            W.Coverage(row: token, reference: "observed-\(index)", from: start, through: through)
        }
        let batch = W.Batch(from: start, after: F.moveSeq, coverage: coverage, changes: changes,
                            seal: .init(at: through, sequence: 10, reference: "source-observed"), quality: .complete)
        guard let root = PhoneCacheOffer.Root(f.scope.root) else { throw F.Failure(line: #line) }
        return .init(target: original, root: .init(device: root.device, inode: root.inode), volume: f.volume,
                     order: order, stream: "local-subscription", checkedAt: f.now,
                     retainedUntil: end + F.day, batches: [batch])
    }

    static func observe(_ f: F, _ journal: W.Journal?) throws -> CacheTrialLink.Entry {
        try f.link.entry(offer: f.offer, project: f.project, survey: f.survey, ledger: f.ledger, at: f.time,
                         watching: { id in
                             f.reads += 1
                             guard id == f.offer else { throw F.Failure(line: #line) }
                             return journal
                         }).get()
    }

    static func receipts() throws {
        try F.isolated { f in
            try require(try f.ordinary().watch == nil)
            try require(try observe(f, nil).watch == nil)
            var journal = try receipt(f, creation: start)
            let row = journal.target.rows[0]
            journal.batches[0].changes.append(.init(row: row, kind: .created,
                stamp: .init(at: start, sequence: 7, reference: "other-row")))
            let entry = try observe(f, journal)
            try require(entry.record.sample.rows == 2 && entry.watch?.first?.sequence == 6)
            try require(entry.watch?.first?.at == start && entry.watch?.first?.reference == "source-new")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(entry)
            try require(try encoder.encode(observe(f, journal)) == data)
            let text = String(decoding: data, as: UTF8.self)
            for secret in [f.root.path, f.volume.uuidString, "private-", "A.build", "Fixture", "local-subscription", row] {
                try require(!text.contains(secret))
            }
        }
        // The original receipt through counter can stop at the move.
        // The later watch's upper bound comes from independent device order.
        try F.isolated { f in
            try f.commit(through: F.moveSeq)
            let entry = try observe(f, receipt(f, creation: start + 1))
            try require(entry.record.through == F.moveSeq && entry.watch?.sequence == 10)
        }
        for first in [nil, end - 1, end] as [Int?] {
            try F.isolated { f in
                let entry = try observe(f, receipt(f, creation: first))
                try require(entry.watch?.through == end && entry.watch?.first?.at == first)
                try require((entry.watch?.first?.at).map { $0 < end } == first.map { $0 < end })
            }
        }
    }
}

extension WatchScenario {
    private static func extend(_ input: W.Journal) throws -> W.Journal {
        guard let previous = input.batches.last?.seal else { throw F.Failure(line: #line) }
        var next = input
        next.checkedAt = end
        let coverage = input.target.rows.enumerated().map {
            W.Coverage(row: $1, reference: "next-\($0)", from: previous.at, through: end)
        }
        let hit = W.Change(row: input.target.rows[0], kind: .created,
                           stamp: .init(at: previous.at + 1, sequence: 11, reference: "recreated"))
        next.batches.append(.init(from: previous.at, after: previous.sequence, coverage: coverage, changes: [hit],
                                   seal: .init(at: end, sequence: 20, reference: "next-seal"), quality: .complete))
        return next
    }

    static func continuity() throws {
        let changes: [(inout W.Journal) -> Void] = [
            { $0.batches = [] }, { $0.batches[0].coverage.removeLast() },
            { $0.batches[0].coverage[0] = $0.batches[0].coverage[1] },
            { $0.batches[0].coverage[1].from += 1 }, { $0.batches[0].coverage[0].through -= 1 },
            { $0.batches[0].coverage[1].reference = "" }, { $0.batches[0].coverage[1].row = "other" },
            { $0.batches[0].from += 1 }, { $0.batches[0].after += 1 },
            { $0.batches[0].seal.sequence = 6 }, { $0.batches[0].seal.reference = "" },
            { $0.batches[0].seal.reference = "source-new" }, { $0.batches[0].seal.reference = "/private/name" },
            { $0.batches[0].changes[0].stamp.reference = "a@b" }, { $0.batches[0].changes[0].stamp.at -= 1 },
            { $0.batches[0].changes[0].stamp.sequence = F.moveSeq },
            { $0.batches[0].changes[0].stamp.at = end + 1 },
            { $0.batches[0].changes[0].row = "elsewhere" },
            { $0.batches[0].changes.append($0.batches[0].changes[0]) },
            { $0.batches[0].changes[0].kind = .restored },
            { $0.batches[0].changes[0].kind = .arrived },
            { $0.batches[0].changes[0].kind = .uncertain }
        ]
        for change in changes {
            try F.isolated { f in
                var journal = try receipt(f, creation: start)
                change(&journal)
                try require(try observe(f, journal).watch == nil)
            }
        }
        let faults: [W.Batch.Quality] = [.pollOnly, .coalesced, .lost, .rootChanged, .interrupted, .uncommitted]
        for fault in faults {
            try F.isolated { f in
                var journal = try receipt(f)
                journal.batches[0].quality = fault
                try require(try observe(f, journal).watch == nil)
                f.reopen()
                if fault != .uncommitted {
                    journal.batches[0].quality = .complete
                    try require(try observe(f, journal).watch == nil)
                }
            }
        }
        let brokenChain: [(inout W.Journal) -> Void] = [
            { $0.batches[1].from += 1 }, { $0.batches[1].after += 1 },
            { $0.batches[1].changes[0].stamp.at -= 1 }, { $0.batches[1].changes[0].stamp.sequence = 10 },
            { $0.batches[1].seal.sequence = 51 }, { $0.batches[1].seal.reference = "source-observed" },
            { $0.batches[1].coverage[0].from -= 1 }, { $0.batches.removeFirst() }
        ]
        for change in brokenChain {
            try F.isolated { f in
                var journal = try extend(receipt(f, through: start + 100))
                change(&journal)
                try require(try observe(f, journal).watch == nil)
            }
        }
        // Even a locally plausible watch cannot reuse a committed device slot or
        // put a later sequence before another recorded event on the same clock.
        for collision in [true, false] {
            try F.isolated { f in
                let journal = try receipt(f, creation: start + 1)
                try f.ledger.update {
                    let other = CacheHostStamp(at: Date(timeIntervalSince1970: Double(start)), sequence: collision ? 6 : 7)
                    $0.hostStamps?[UUID().uuidString] = .init(proposed: other)
                }
                try require(try observe(f, journal).watch == nil)
            }
        }
    }

    static func authorization() throws {
        let mismatch: [(inout W.Journal) -> Void] = [
            { $0.volume = UUID() }, { $0.root = nil }, { $0.root = .init(device: 0, inode: 0) },
            { $0.checkedAt -= 1 }, { $0.checkedAt += 1 },
            { $0.retainedUntil = end }, { $0.order = nil }, { $0.order?.issuer = "" },
            { $0.order?.device = "other" }, { $0.order?.registration = "other" },
            { $0.order?.selection += 1 }, { $0.order?.project = "other" },
            { $0.order?.grant = "other" }, { $0.order?.moveSequence += 1 }, { $0.order?.movedAt -= 1 },
            { $0.order?.through = 9 }, { $0.stream = "" }
        ]
        for change in mismatch {
            try F.isolated { f in
                var journal = try receipt(f)
                change(&journal)
                try require(try observe(f, journal).watch == nil)
            }
        }
        for missing in [true, false] {
            try F.isolated { f in
                let journal = try receipt(f)
                try f.commit(approved: !missing, complete: missing)
                do { _ = try observe(f, journal); throw F.Failure(line: #line) }
                catch CacheTrialLink.Hold.noCompleteMove {}
                try require(f.reads == 0)
            }
            try F.isolated { f in
                let journal = try receipt(f)
                try f.commit(volumes: !missing, mixed: !missing)
                let result = try observe(f, journal)
                try require(result.watchTarget == nil && result.watch == nil && f.reads == 0)
            }
        }
        try F.isolated { f in
            let journal = try receipt(f)
            try f.commit(restored: end - 1)
            let early = try observe(f, journal)
            try require(early.record.sample.interrupted && early.watch == nil && f.reads == 0)
        }
        try F.isolated { f in
            let journal = try receipt(f)
            try f.commit(restored: end)
            let late = try observe(f, journal)
            try require(!late.record.sample.interrupted && late.watch?.through == end && late.watch?.first == nil)
        }
        for change in 0..<3 {
            try F.isolated { f in
                let journal = try receipt(f)
                try require(try observe(f, journal).watch != nil)
                f.reads = 0
                if change == 0 { f.allowed = false }
                if change == 1 { f.alias = "different" }
                if change == 2 { f.survey.update(nil); f.survey.update(f.live) }
                do { _ = try observe(f, journal); throw F.Failure(line: #line) }
                catch CacheTrialLink.Hold.authority {}
                try require(f.reads == 0)
            }
        }
        try F.isolated { f in
            let journal = try receipt(f)
            let result = f.link.entry(offer: f.offer, project: f.project, survey: f.survey, ledger: f.ledger, at: f.time,
                                       watching: { _ in f.allowed = false; return journal })
            guard case .failure(.authority) = result else { throw F.Failure(line: #line) }
            try require(!FileManager.default.fileExists(atPath: f.checkpoint.path))
        }
        try F.isolated { f in
            let journal = try receipt(f)
            let result = f.link.entry(offer: f.offer, project: f.project, survey: f.survey, ledger: f.ledger, at: f.time,
                                       watching: { _ in f.reads += 1; return f.reads == 1 ? journal : nil })
            guard case .failure(.changed) = result else { throw F.Failure(line: #line) }
            try require(try observe(f, nil).watch == nil)
        }
    }
}

extension WatchScenario {
    static func persistence() throws {
        try F.isolated { f in
            f.now = start + 100
            let original = try receipt(f, through: f.now)
            let first = try observe(f, original)
            try require(first.watch?.through == start + 100 && first.watch?.first == nil)
            let checkpoint = try Data(contentsOf: f.checkpoint)
            let attrs = try FileManager.default.attributesOfItem(atPath: f.checkpoint.path)
            try require(attrs[.posixPermissions] as? Int == 0o600)
            for raw in [f.root.path, "private-", "local-order", "local-subscription", "registered-alias",
                        "A.build", "source-observed", f.volume.uuidString, original.target.rows[0]] {
                try require(!String(decoding: checkpoint, as: UTF8.self).contains(raw))
            }
            f.reopen()
            try require(try observe(f, nil).watch == nil)
            try require(try observe(f, original).watch?.through == start + 100)
            try require(try Data(contentsOf: f.checkpoint) == checkpoint)
            f.now = end
            let full = try extend(original)
            let final = try observe(f, full)
            try require(final.watch?.first?.at == start + 101 && final.watch?.first?.sequence == 11)
            try require(final.watch?.through == end && final.watch?.sequence == 20)
            f.reopen()
            var old = original
            old.checkedAt = end
            try require(try observe(f, old).watch == nil)
            try require(try observe(f, full).watch?.through == end)
            f.now = full.retainedUntil
            var expired = full
            expired.checkedAt = f.now
            try require(try observe(f, expired).watch == nil)
            expired.retainedUntil += F.day
            try require(try observe(f, expired).watch == nil)
        }
        // Retention can be shortened by the issuer. Once expired, neither
        // restoring the old deadline nor rolling the clock back is evidence.
        for shortened in [true, false] {
            try F.isolated { f in
                let initial = try receipt(f)
                try require(try observe(f, initial).watch != nil)
                var expired = initial
                if shortened {
                    expired.retainedUntil = f.now
                } else {
                    f.now = initial.retainedUntil
                    expired.checkedAt = f.now
                }
                try require(try observe(f, expired).watch == nil)
                f.reopen()
                f.now = initial.checkedAt
                try require(try observe(f, initial).watch == nil)
            }
        }
        // An actual replacement breaks coverage even if the old volume
        // comes back before the next local scan.
        try F.isolated { f in
            let approved = try receipt(f, through: start + 100)
            try require(try observe(f, approved).watch != nil)
            var rebound = approved
            rebound.volume = UUID()
            try require(try observe(f, rebound).watch == nil)
            f.reopen()
            try require(try observe(f, approved).watch == nil)
        }
        // A fresh loss notification can itself be shorter than the prior
        // history. It cannot be dismissed as a harmless shorter replay.
        try F.isolated { f in
            let first = try receipt(f, through: start + 100)
            let full = try extend(first)
            try require(try observe(f, full).watch != nil)
            var partial = first
            partial.batches[0].quality = .lost
            try require(try observe(f, partial).watch == nil)
            f.reopen()
            try require(try observe(f, full).watch == nil)
        }
        let edits: [(inout W.Journal) -> Void] = [
            { $0.root = .init(device: 0, inode: 0) },
            { $0.stream = "other-subscription" }, { $0.order?.issuer = "other-issuer" },
            { $0.batches[0].seal.reference = "other-seal" },
            { $0.batches[0].coverage[0].reference = "other-observation" },
            { $0.batches[0].changes[0].stamp.reference = "other-event" },
            { $0.batches[0].changes = [] }
        ]
        for edit in edits {
            try F.isolated { f in
                let approved = try receipt(f, creation: start + 1)
                try require(try observe(f, approved).watch != nil)
                f.reopen()
                var replaced = approved
                edit(&replaced)
                try require(try observe(f, replaced).watch == nil)
                try require(try observe(f, approved).watch == nil)
            }
        }
        try F.isolated { f in
            f.now = start + 500
            let original = try receipt(f, through: start + 100)
            try require(try observe(f, original).watch != nil)
            var old = original
            f.now -= 1
            old.checkedAt = f.now
            try require(try observe(f, old).watch == nil)
            f.now += 1
            old = original
            old.order?.through = 49
            try require(try observe(f, old).watch == nil)
            try f.commit(through: 39)
            try require(try observe(f, original).watch == nil)
        }
        try F.isolated { f in
            let journal = try receipt(f)
            try require(try observe(f, journal).watch != nil)
            try Data("corrupt".utf8).write(to: f.checkpoint)
            do { _ = try observe(f, journal); throw F.Failure(line: #line) }
            catch CacheTrialLink.Hold.storage {}
        }
        try F.isolated { f in
            let journal = try receipt(f)
            var checks = 0, prevented = false
            f.onAccess = { [unowned f] in
                guard f.reads == 1 else { return }
                checks += 1
                if checks == 2 {
                    // After reading an absent checkpoint but before the first write.
                    prevented = FileManager.default.createFile(atPath: f.checkpoint.deletingLastPathComponent().path,
                                                               contents: Data())
                }
            }
            do { _ = try observe(f, journal); throw F.Failure(line: #line) }
            catch CacheTrialLink.Hold.storage {}
            try require(prevented && !FileManager.default.fileExists(atPath: f.checkpoint.path))
        }
        try F.isolated { f in
            let journal = try receipt(f)
            let result = f.link.entry(offer: f.offer, project: f.project, survey: f.survey, ledger: f.ledger,
                                       at: f.time, watching: { _ in
                                           f.reads += 1
                                           if f.reads == 2 { try Data("changed".utf8).write(to: f.checkpoint) }
                                           return journal
                                       })
            guard case .failure(.storage) = result else { throw F.Failure(line: #line) }
        }
        try F.isolated { f in
            let journal = try receipt(f)
            let result = f.link.entry(offer: f.offer, project: f.project, survey: f.survey, ledger: f.ledger,
                                       at: f.time, watching: { _ in
                                           f.reads += 1
                                           if f.reads == 2 { try f.commit(restored: end - 1) }
                                           return journal
                                       })
            guard case .failure(.changed) = result else { throw F.Failure(line: #line) }
            try require(try observe(f, journal).watch == nil)
        }
    }
}
