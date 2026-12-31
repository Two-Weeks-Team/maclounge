import CryptoKit
import Foundation
@testable import MacFreeSpace
@testable import MacLoungeKit
import XCTest

/// Synthetic C4 bytes in a test-only file. No offer discovery, approval claim, move or return.
final class CacheFirstAnswerTests: XCTestCase {
    typealias Check = CacheFirstAnswer
    typealias Recovery = PhoneCacheOffer.Recovery

    private enum Outcome: Encodable {
        case kept, moved(CacheReceipt), held(ResultCleanup.Held)
    }

    private struct Saved: Encodable {
        var id: UUID
        var target: String
        var scope: PhoneCacheOffer.Scope
        var root: PhoneCacheOffer.Root
        var approve: Bool
        var outcome: Outcome
        var recovery: [Recovery]?
    }

    private struct LedgerBytes: Encodable {
        var version = 1
        var cleaned = [CacheRecord.Cleaned]()
        var phoneResults: [String: Data]?
        var phoneReturns: [String: CacheRecord.ReturnProgress]?
        var hostStamps: [String: CacheHostTimes]?
        var hostSequence: Int?
    }

    private static func encode<T: Encodable>(_ value: T, ledger: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if ledger { encoder.dateEncodingStrategy = .iso8601 }
        return try encoder.encode(value)
    }

    private static func hash(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

    private final class Fixture {
        let start: Int64 = 1_893_456_000
        var zero: Int64 { start * 1_000 }
        let folder: URL, ledger: CacheLedger, live: PhoneCacheDesk.Live
        let scope: PhoneCacheOffer.Scope
        let receipt: CacheReceipt
        let id = UUID(uuidString: "00000000-1111-2222-3333-000000000000")!
        var index: String { id.uuidString }
        var stored: Saved
        var record = LedgerBytes()
        var access: Check.Access
        var observation: Check.Observation
        var time: Int64
        var reads = 0
        var during: ((Int) -> Void)?
        var permitted = true

        init(approve: Bool = false) throws {
            #if C8_ISOLATED
            let directory = try XCTUnwrap(ProcessInfo.processInfo.environment["C8_SYNTHETIC_DIRECTORY"])
            folder = URL(fileURLWithPath: directory, isDirectory: true)
            #else
            folder = FileManager.default.temporaryDirectory
            #endif
            ledger = CacheLedger(url: folder.appendingPathComponent("C8-\(UUID().uuidString).json"))
            live = .init(registration: "tag", folders: .init(registration: "tag",
                paths: ["synthetic": folder.path], bindings: ["synthetic": "binding"]))
            scope = try XCTUnwrap(live.scope(folder))
            let root = try XCTUnwrap(PhoneCacheOffer.Root(folder))
            let target = Data(repeating: 1, count: 32).base64EncodedString()
            let move = ResultReceipt.Moved(original: "fixture/file", trashed: "virtual/item", fingerprint: "example")
            receipt = CacheReceipt(cache: "sample", planned: [move.original], moved: [move], allocated: 80,
                                   regenerated: false, freeBefore: nil, freeAfter: nil,
                                   at: Date(timeIntervalSince1970: Double(start) + 2))
            stored = Saved(id: id, target: target, scope: scope, root: root, approve: approve,
                           outcome: approve ? .moved(receipt) : .kept, recovery: nil)
            let row = try CacheFirstAnswerTests.encode(stored)
            record.phoneResults = [id.uuidString: row]
            let ms = start * 1_000
            let binding = Check.Binding(device: "device", registration: "alias", phone: "phone", grant: "epoch",
                user: "user", tag: "tag", role: "owner", purpose: "weekly", timer: "continuous", issuer: "issuer",
                selection: scope.revision, originMS: ms - 100_000)
            let card = Check.Card(binding: binding, offer: id, target: target, proposal: "K0",
                                  id: "c0", generation: "g", digest: "d0", edition: "v1")
            let post = Check.Publication(card: card, source: "ledger-c0", proposedAt: start - 9,
                                         seq: 1, expiresMS: ms + 591_000)
            let choice = Check.Submission(card: card, source: post.source,
                answer: CacheAnswer(offer: id, target: target, revision: scope.revision, approve: approve))
            access = try XCTUnwrap(Check.Access(original: post, phone: choice, request: "week-1",
                rowSHA256: CacheFirstAnswerTests.hash(row), live: live, root: folder,
                fromUTC: start, asOfUTC: start + 604_800, through: 30,
                authorizedFromMS: ms - 80_000, authorizedUntilMS: ms + 1_700_000_000, retainedUntilMS: ms + 1_800_000_000,
                active: true, shared: true, cacheShared: true, mayDecide: true, mayMeasure: true,
                mayRetain: true, complete: true))
            observation = .init(card: card, source: post.source,
                first: .init(timer: "continuous", utcMS: ms - 5_000, uptimeMS: 95_000, seq: 6),
                saved: .init(timer: "continuous", utcMS: ms, uptimeMS: 100_000, seq: 9), rejected: !approve)
            time = ms + 604_800_000
            try write()
        }

        deinit { try? FileManager.default.removeItem(at: ledger.url) }

        func write() throws { try CacheFirstAnswerTests.encode(record, ledger: true).write(to: ledger.url) }
        func replace(_ change: (inout Saved) -> Void) throws {
            change(&stored)
            let row = try CacheFirstAnswerTests.encode(stored)
            record.phoneResults = [index: row]
            access.rowSHA256 = CacheFirstAnswerTests.hash(row)
            try write()
        }
        func bytes() throws -> Data { try Data(contentsOf: ledger.url) }
        func simulateReplacement(_ bytes: Data) {
            do { try bytes.write(to: ledger.url) }
            catch { XCTFail("Could not replace synthetic ledger") }
        }
        func current() -> Check.Access? {
            reads += 1
            during?(reads)
            return permitted ? access : nil
        }
        func check() throws -> Check { try XCTUnwrap(Check(expected: access)) }
        func read(_ check: Check) -> Check.Confirmation? {
            check.read(ledger: ledger, current: current, clock: { self.time })
        }
        func match(_ check: Check) -> Check.Confirmation? {
            check.match(observation, ledger: ledger, current: current, clock: { self.time })
        }
        func stamps() -> CacheHostTimes {
            .init(proposed: .init(at: Date(timeIntervalSince1970: Double(start - 9)), sequence: 1),
                  moved: .init(at: Date(timeIntervalSince1970: Double(start + 4)), sequence: 12))
        }
    }

    func testAnsweredChoicesBeforeAndAfterObservationLeaveEveryByteUntouched() throws {
        for approve in [false, true] {
            let f = try Fixture(approve: approve)
            let before = try f.bytes()
            let check = try f.check()
            let first = try XCTUnwrap(f.read(check))
            XCTAssertEqual(first.original, f.access.phone.answer)
            XCTAssertEqual(first.result, approve ? .accepted : .kept)
            XCTAssertEqual(first.card, f.access.original.card)
            XCTAssertEqual(first.source, f.observation.source)
            XCTAssertEqual(first.asOfUTC, f.access.asOfUTC)
            XCTAssertNotEqual(first.asOfUTC * 1_000, f.observation.saved.utcMS)
            XCTAssertEqual(f.read(check), first)
            XCTAssertEqual(f.match(check), first)
            XCTAssertEqual(f.read(check), first)
            XCTAssertEqual(f.match(check), first)
            let after = try f.bytes()
            XCTAssertEqual(before, after)
            XCTAssertFalse(FileManager.default.fileExists(atPath: f.ledger.url.path + ".lock"))
            let fields = Set(Mirror(reflecting: first).children.compactMap(\.label))
            XCTAssertEqual(fields, ["original", "result", "source", "asOfUTC", "card"])
            print("C4", first.result, "before", Self.hash(before).base64EncodedString(),
                  "after", Self.hash(after).base64EncodedString(), "same", before == after)
        }
    }

    func testMissingAnswerThenCommittedThenWithdrawn() throws {
        let f = try Fixture()
        let original = f.record
        f.record.phoneResults = nil
        try f.write()
        let earlier = try f.check()
        let noAnswer = try f.bytes()
        XCTAssertNil(f.read(earlier))
        XCTAssertEqual(try f.bytes(), noAnswer)
        f.record = original
        try f.write()
        XCTAssertNil(f.read(earlier))
        let later = try f.check()
        XCTAssertEqual(f.read(later)?.result, .kept)
        f.permitted = false
        XCTAssertNil(f.match(later))
        f.permitted = true
        XCTAssertNil(f.read(later))
        let fresh = try f.check()
        XCTAssertEqual(f.match(fresh)?.result, .kept)
        fresh.invalidate()
        XCTAssertNil(f.read(fresh))
    }

    func testEveryHeldResultAndRecoveryRemainUnconfirmed() throws {
        for approve in [true, false] {
            let f = try Fixture(approve: approve)
            let item = f.receipt.moved[0]
            let failed = Unrestored(item: item, why: .occupied)
            for reason in [ResultCleanup.Held.expired, .gone, .changed, .alreadyUsed, .wrongFolder,
                           .notReady([.running]), .unreadable, .moveFailed, .incomplete(.moveFailed, [failed])] {
                try f.replace { $0.outcome = .held(reason) }
                let before = try f.bytes()
                XCTAssertNil(f.read(try f.check()), "\(reason)")
                XCTAssertEqual(try f.bytes(), before)
            }
            for state in [Recovery.State.notMoved, .moved, .restored, .pending(.occupied), .unknown(.missing)] {
                try f.replace {
                    $0.outcome = .held(.incomplete(.moveFailed, [failed]))
                    $0.recovery = [.init(original: item.original, move: item, state: state)]
                }
                XCTAssertNil(f.match(try f.check()))
            }
            try f.replace { $0.recovery = []; $0.outcome = approve ? .moved(f.receipt) : .kept }
            XCTAssertNil(f.read(try f.check()))
            try f.replace { $0.recovery = nil; $0.outcome = approve ? .kept : .moved(f.receipt) }
            XCTAssertNil(f.read(try f.check()))
        }
    }

    func testOriginalApprovalSurvivesLaterReturnWithoutReportingAMove() throws {
        let f = try Fixture(approve: true)
        let check = try f.check()
        let approval = try XCTUnwrap(f.match(check))
        XCTAssertEqual(approval.result, .accepted)
        f.record.hostSequence = 25
        f.record.hostStamps = [f.index: f.stamps()]
        for progress in [CacheRecord.ReturnProgress(generation: 1, inFlight: [0]),
                         CacheRecord.ReturnProgress(generation: 1, finished: [0])] {
            f.record.phoneReturns = [f.index: progress]
            if !progress.finished.isEmpty {
                f.record.hostStamps?[f.index]?.restored = [0: .init(at: Date(timeIntervalSince1970: Double(f.start + 30)), sequence: 24)]
            }
            try f.write()
            let bytes = try f.bytes()
            XCTAssertEqual(f.read(check), approval)
            XCTAssertEqual(f.match(check), approval)
            XCTAssertEqual(try f.bytes(), bytes)
        }
        let decline = try Fixture()
        decline.record.phoneReturns = f.record.phoneReturns
        try decline.write()
        XCTAssertNil(decline.read(try decline.check()))
        decline.record.phoneReturns = nil
        decline.record.hostStamps = f.record.hostStamps
        try decline.write()
        XCTAssertNil(decline.read(try decline.check()))
    }

    func testOriginalProjectionAndCurrentRegistrationAreIndependent() throws {
        let f = try Fixture()
        print("synthetic folder", f.folder.path)
        XCTAssertNil(Check(expected: nil))
        let bad: [(inout Check.Access) -> Void] = [
            { $0.active = false }, { $0.shared = false }, { $0.cacheShared = false }, { $0.mayDecide = false },
            { $0.mayMeasure = false }, { $0.mayRetain = false }, { $0.complete = false }, { $0.request = "" },
            { $0.rowSHA256 = Data() }, { $0.through = 0 }, { $0.through = .max },
            { $0.fromUTC = -1 }, { $0.asOfUTC -= 1 }, { $0.asOfUTC = .max }, { $0.fromUTC = .max },
            { $0.authorizedFromMS = f.time + 1 }, { $0.authorizedUntilMS = f.time },
            { $0.retainedUntilMS = f.time }, { $0.authorizedUntilMS = .max },
            { $0.original.proposedAt = .max }, { $0.original.proposedAt = -1 }, { $0.original.seq = 0 },
            { $0.original.seq = 31 }, { $0.original.expiresMS = (f.start - 9) * 1_000 },
            { $0.original.source += "2" }, { $0.phone.source = "" }, { $0.phone.card.binding.device += "B" },
            { $0.phone.card.binding.registration += "B" }, { $0.phone.card.binding.phone += "B" },
            { $0.phone.card.binding.grant += "B" }, { $0.phone.card.binding.selection += 1 },
            { $0.phone.card.binding.user += "B" }, { $0.phone.card.binding.role = "other" },
            { $0.phone.card.binding.tag += "B" }, { $0.phone.card.binding.timer += "B" },
            { $0.phone.card.binding.issuer += "B" }, { $0.phone.card.binding.originMS += 1 },
            { $0.phone.card.offer = UUID() }, { $0.phone.card.target += "B" }, { $0.phone.card.id += "B" },
            { $0.phone.card.proposal += "B" }, { $0.phone.card.digest += "B" },
            { $0.phone.card.edition += "B" }, { $0.phone.card.generation += "B" },
            { $0.scope = .init(registration: "other", root: f.folder, revision: f.scope.revision, projectBinding: "binding") },
            { $0.scope = .init(registration: "tag", root: f.folder, revision: f.scope.revision) },
            { $0.scope = .init(registration: "tag", root: f.folder, revision: f.scope.revision + 1, projectBinding: "binding") }
        ]
        for (i, change) in bad.enumerated() {
            var a = f.access
            change(&a)
            XCTAssertNil(Check(expected: a), "access \(i)")
        }
        let invalid: [(inout Check.Card) -> Void] = [
            { $0.id = "/fake" }, { $0.binding.phone = "fake@location" }, { $0.binding.user = "not an alias" },
            { $0.binding.issuer = "" }, { $0.binding.originMS = -1 }, { $0.binding.purpose = "survey" },
            { $0.binding.timer = "" }, { $0.generation = "" }, { $0.target = "not-base64" }, { $0.target = "YQ==" }
        ]
        for (i, change) in invalid.enumerated() {
            var a = f.access
            change(&a.original.card)
            a.phone.card = a.original.card
            a.phone.answer = CacheAnswer(offer: f.id, target: a.original.card.target, revision: f.scope.revision, approve: false)
            XCTAssertNil(Check(expected: a), "card \(i)")
        }
        let original = f.access.phone.answer
        for wrong in [
            CacheAnswer(offer: UUID(), target: original.target, revision: original.revision, approve: false),
            CacheAnswer(offer: f.id, target: "elsewhere", revision: original.revision, approve: false),
            CacheAnswer(offer: f.id, target: original.target, revision: original.revision + 1, approve: false)
        ] {
            var access = f.access
            access.phone.answer = wrong
            XCTAssertNil(Check(expected: access))
        }
        f.access.phone.answer = CacheAnswer(offer: f.id, target: original.target, revision: original.revision, approve: true)
        XCTAssertNil(f.read(try f.check()))
    }

    func testLegacyOrMissingProjectCannotAuthorizeARead() throws {
        let f = try Fixture()
        let a = f.access
        let links: [PhoneCacheDesk.Live?] = [nil, .init(registration: "tag", folders: ["x": f.folder.path]),
            .init(registration: "other", folders: .init(registration: "tag", paths: ["x": f.folder.path], bindings: ["x": "proof"])),
            .init(registration: "tag", folders: .init(registration: "tag", paths: ["x": f.folder.path, "y": f.folder.path],
                                                        bindings: ["x": "proof", "y": "proof2"]))]
        for link in links {
            XCTAssertNil(Check.Access(original: a.original, phone: a.phone, request: a.request, rowSHA256: a.rowSHA256,
                live: link, root: f.folder, fromUTC: a.fromUTC, asOfUTC: a.asOfUTC, through: a.through,
                authorizedFromMS: a.authorizedFromMS, authorizedUntilMS: a.authorizedUntilMS, retainedUntilMS: a.retainedUntilMS,
                active: true, shared: true, cacheShared: true, mayDecide: true, mayMeasure: true, mayRetain: true, complete: true))
        }
    }

    func testEachRevocationOrReplacementIsFinalForTheLookup() throws {
        let control = try Fixture()
        XCTAssertNotNil(control.read(try control.check()))
        XCTAssertGreaterThanOrEqual(control.reads, 3)
        for position in 1...control.reads {
            let f = try Fixture()
            let check = try f.check()
            let old = f.access
            f.during = { [unowned f] call in if call == position { f.access.mayMeasure = false } }
            XCTAssertNil(f.read(check), "revocation \(position)")
            f.access = old
            f.during = nil
            XCTAssertNil(f.read(check), "reinstatement \(position)")
        }
        let edits: [(inout Check.Access) -> Void] = [
            { $0.request += "2" }, { $0.authorizedUntilMS -= 1 }, { $0.retainedUntilMS += 1 },
            { $0.asOfUTC += 1 }, { $0.through += 1 }, { $0.phone.card.binding.device = "replacement" },
            { $0.original.card.proposal = "new" }, { $0.phone.source = "new" }, { $0.rowSHA256 = Data(repeating: 0, count: 32) },
            { $0.scope = .init(registration: "another-tag", root: control.folder, revision: control.scope.revision,
                               projectBinding: "binding") }
        ]
        for change in edits {
            let f = try Fixture()
            let check = try f.check()
            XCTAssertNotNil(f.read(check))
            let old = f.access
            change(&f.access)
            XCTAssertNil(f.match(check))
            f.access = old
            XCTAssertNil(f.read(check))
        }
        let q = try Fixture()
        let check = try q.check()
        q.during = { n in if n == 2 { check.invalidate() } }
        XCTAssertNil(q.read(check))
        let reentrant = try Fixture()
        let nested = try reentrant.check()
        reentrant.during = { [unowned reentrant] n in if n == 2 { XCTAssertNil(reentrant.read(nested)) } }
        XCTAssertNil(reentrant.read(nested))
    }

    func testChangesBetweenSnapshotAndLastAuthorityCheckInvalidateTheRead() throws {
        let original = try Fixture()
        XCTAssertEqual(original.read(try original.check())?.result, .kept)
        let other = try Fixture(approve: true)
        let swapped = try other.bytes()
        for position in 1...original.reads {
            let f = try Fixture()
            let check = try f.check()
            f.during = { [unowned f] i in
                if i == position { f.simulateReplacement(swapped) }
            }
            XCTAssertNil(f.read(check), "receipt changed during callback \(position)")
            XCTAssertEqual(try f.bytes(), swapped)
            f.during = nil
            try f.write()
            XCTAssertNil(f.read(check), "a stale read cannot resume \(position)")
        }
    }

    func testAReplacedSnapshotCannotBeRestoredDuringTheSameRead() throws {
        let other = try Fixture(approve: true)
        let swap = try other.bytes()
        let f = try Fixture()
        let original = try f.bytes()
        let check = try f.check()
        f.during = { [unowned f] n in
            if n == 2 { f.simulateReplacement(swap) }
            if n == 3 { f.simulateReplacement(original) }
        }
        XCTAssertNil(f.read(check))
        f.during = nil
        XCTAssertNil(f.read(check))
    }

    func testAnInterveningRewriteWithinOneCallbackIsNotAStableRead() throws {
        let f = try Fixture()
        let check = try f.check()
        let original = try f.bytes()
        let replacement = try Fixture(approve: true).bytes()
        f.during = { [unowned f] n in
            if n == 2 {
                f.simulateReplacement(replacement)
                f.simulateReplacement(original)
            }
        }
        XCTAssertNil(f.read(check))
        XCTAssertEqual(try f.bytes(), original)
        f.during = nil
        XCTAssertNil(f.match(check))
    }

    func testOnlyOriginalRawSavedBytesAtTheCutoff() throws {
        let f = try Fixture()
        let check = try f.check()
        XCTAssertNotNil(f.read(check))
        let first = try XCTUnwrap(f.record.phoneResults?[f.index])
        var sameFields = first
        sameFields.append(0x20)
        f.record.phoneResults?[f.index] = sameFields
        try f.write()
        XCTAssertNil(f.read(check))
        XCTAssertNil(f.match(try f.check()))
        f.record.phoneResults = ["other": first]
        try f.write()
        XCTAssertNil(f.read(try f.check()))
        f.record.phoneResults = [f.index: first]
        f.record.version = 2
        try f.write()
        XCTAssertNil(f.read(try f.check()))
        f.record.version = 1
        try Data("{}".utf8).write(to: f.ledger.url)
        XCTAssertNil(f.read(try f.check()))
        let absent = CacheLedger(url: f.folder.appendingPathComponent(UUID().uuidString))
        XCTAssertNil(try f.check().read(ledger: absent, current: f.current, clock: { f.time }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.url.path))
        let wrong = Data("not a receipt".utf8)
        f.access.rowSHA256 = Self.hash(wrong)
        f.record.phoneResults = [f.index: wrong]
        try f.write()
        XCTAssertNil(f.read(try f.check()))
    }

    func testClockCannotExpireInsideFinalAccessCallbackOrRunBackwards() throws {
        let control = try Fixture()
        XCTAssertNotNil(control.read(try control.check()))
        let last = control.reads
        let revoked = try Fixture()
        revoked.during = { [unowned revoked] n in
            if n == last { revoked.time = revoked.access.retainedUntilMS }
        }
        XCTAssertNil(revoked.read(try revoked.check()))
        for offset in [-1, 1_700_000_000 - 604_800_000, 1_800_000_000 - 604_800_000] {
            let q = try Fixture()
            q.time += Int64(offset)
            XCTAssertNil(q.read(try q.check()))
        }
        let q = try Fixture()
        let check = try q.check()
        q.time += 50
        XCTAssertEqual(q.read(check)?.result, .kept)
        q.time -= 1
        XCTAssertNil(q.read(check))
        q.time += 5
        XCTAssertNil(q.read(check))
        let missing = try q.check()
        XCTAssertNil(missing.read(ledger: q.ledger, current: q.current, clock: { nil }))
        XCTAssertNil(q.read(missing))
    }

    func testOnlyTheVerifiedPhoneTimesAndOriginalOrderMatch() throws {
        let f = try Fixture()
        let good = f.observation
        let mutations: [(inout Check.Observation) -> Void] = [
            { $0.card.binding.device = "B" }, { $0.card.binding.grant = "another" }, { $0.card.binding.user = "corrected" },
            { $0.card.offer = UUID() }, { $0.card.target = "other" }, { $0.card.id = "other" },
            { $0.card.edition = "v2" }, { $0.source = "other" }, { $0.rejected.toggle() },
            { $0.saved.timer = "other" }, { $0.saved.uptimeMS -= 1 }, { $0.saved.seq = 31 },
            { $0.saved.seq = 1 }, { $0.saved.utcMS -= 1; $0.saved.uptimeMS -= 1 },
            { $0.saved.utcMS += 591_000; $0.saved.uptimeMS += 591_000 },
            { $0.first?.timer = "other" }, { $0.first?.seq = 1 }, { $0.first?.seq = 9 },
            { $0.first?.utcMS -= 4_001; $0.first?.uptimeMS -= 4_001 },
            { $0.first?.utcMS += 5_001; $0.first?.uptimeMS += 5_001 },
            { $0.saved.utcMS = .min }, { $0.saved.uptimeMS = .max }, { $0.first?.seq = .max }
        ]
        for (n, mutate) in mutations.enumerated() {
            f.observation = good
            let check = try f.check()
            XCTAssertEqual(f.read(check)?.result, .kept)
            mutate(&f.observation)
            XCTAssertNil(f.match(check), "incorrect phone point \(n)")
            f.observation = good
            XCTAssertNil(f.match(check))
        }
        let first = try f.check()
        XCTAssertNotNil(f.match(first))
        f.observation.first?.seq += 1
        XCTAssertNil(f.match(first))
        f.observation = good
        let decision = try f.check()
        XCTAssertNotNil(f.match(decision))
        f.observation.saved.utcMS += 1
        f.observation.saved.uptimeMS += 1
        XCTAssertNil(f.match(decision))
        f.observation = good
        let missing = try f.check()
        XCTAssertNil(missing.match(nil, ledger: f.ledger, current: f.current, clock: { f.time }))
        XCTAssertNil(f.match(missing))
    }

    func testPeriodBoundaryAndMissingDisplayDoNotInventATime() throws {
        let f = try Fixture()
        let old = f.observation
        let q = try f.check()
        XCTAssertEqual(f.match(q)?.result, .kept)
        XCTAssertEqual(f.observation.first?.utcMS, f.zero - 5_000)
        XCTAssertEqual(f.observation.saved.utcMS, f.zero)
        f.observation.first = nil
        XCTAssertEqual(f.match(try f.check())?.result, .kept)
        XCTAssertNil(f.observation.first)
        f.observation = old
        f.observation.first?.utcMS += 5_000
        f.observation.first?.uptimeMS += 5_000
        XCTAssertNotNil(f.match(try f.check()))
        f.observation.saved.utcMS += 432
        f.observation.saved.uptimeMS += 432
        XCTAssertNotNil(f.match(try f.check()))
        XCTAssertEqual(f.observation.saved.utcMS % 1_000, 432)
        f.access.original.expiresMS = f.zero + 604_800_100
        f.observation.saved.utcMS = f.zero + 604_799_999
        f.observation.saved.uptimeMS = 604_899_999
        XCTAssertNotNil(f.match(try f.check()))
        f.observation.saved.utcMS += 1
        f.observation.saved.uptimeMS += 1
        XCTAssertNil(f.match(try f.check()))
        f.observation = old
        f.access.authorizedFromMS = f.zero - 4_999
        XCTAssertNil(f.match(try f.check()))
        f.access.authorizedFromMS = f.zero - 5_000
        XCTAssertNotNil(f.match(try f.check()))
    }

    func testSavedHeaderRootAndReceiptMustAgreeEvenWithPinnedBytes() throws {
        let other = UUID()
        let edits: [(inout Saved) -> Void] = [
            { $0.id = other }, { $0.target = "another" }, { $0.approve.toggle() },
            { $0.scope = .init(registration: "tag", root: $0.scope.root, revision: $0.scope.revision, projectBinding: "changed") },
            { $0.scope = .init(registration: "tag", root: $0.scope.root, revision: $0.scope.revision + 1, projectBinding: "binding") },
            { $0.scope = .init(registration: "replacement", root: $0.scope.root, revision: $0.scope.revision, projectBinding: "binding") }
        ]
        for change in edits {
            let f = try Fixture()
            try f.replace(change)
            XCTAssertNil(f.read(try f.check()))
        }
        let f = try Fixture()
        let bytes = try XCTUnwrap(f.record.phoneResults?[f.index])
        var dict = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var root = try XCTUnwrap(dict["root"] as? [String: Any])
        root["inode"] = 0
        dict["root"] = root
        let invalidRoot = try JSONSerialization.data(withJSONObject: dict)
        f.access.rowSHA256 = Self.hash(invalidRoot)
        f.record.phoneResults = [f.index: invalidRoot]
        try f.write()
        XCTAssertNil(f.read(try f.check()))
        for mode in ["empty", "negative", "partial", "duplicate", "before", "after"] {
            let q = try Fixture(approve: true)
            let r = q.receipt
            let loaded = mode == "empty" ? [] : (mode == "duplicate" ? r.moved + r.moved : r.moved)
            let planned = mode == "partial" ? r.planned + ["fixture/b"] : loaded.map(\.original)
            let at = mode == "before" ? Double(q.start - 1) : (mode == "after" ? Double(q.start + 604_801) : Double(q.start + 2))
            let changed = CacheReceipt(cache: r.cache, planned: planned, moved: loaded, allocated: mode == "negative" ? -1 : 99,
                regenerated: true, freeBefore: 0, freeAfter: 4_000, at: Date(timeIntervalSince1970: at))
            try q.replace { $0.outcome = .moved(changed) }
            XCTAssertNil(q.match(try q.check()), mode)
        }
    }

    func testExistingMacStampsCanContradictButNeverSupplyPhoneTime() throws {
        let f = try Fixture(approve: true)
        f.record.hostSequence = 30
        let edits: [(inout CacheHostTimes) -> Void] = [
            { $0.proposed = .init(at: Date(timeIntervalSince1970: Double(f.start - 8)), sequence: 1) },
            { $0.proposed = .init(at: Date(timeIntervalSince1970: Double(f.start - 9)), sequence: 2) },
            { $0.moved = .init(at: Date(timeIntervalSince1970: Double(f.start + 4)), sequence: 9) },
            { $0.moved = .init(at: Date(timeIntervalSince1970: Double(f.start + 4)), sequence: 31) },
            { $0.moved = .init(at: Date(timeIntervalSince1970: Double(f.start - 1)), sequence: 12) }
        ]
        for edit in edits {
            var stamps = f.stamps()
            edit(&stamps)
            f.record.hostStamps = [f.index: stamps]
            try f.write()
            XCTAssertNil(f.match(try f.check()))
        }
        f.record.hostStamps = [f.index: f.stamps()]
        try f.write()
        let check = try f.check()
        XCTAssertEqual(f.read(check)?.result, .accepted)
        f.observation.saved.seq = 12
        XCTAssertNil(f.match(check))
        f.observation.saved.seq = 9
        XCTAssertNil(f.read(check))
    }

    func testUnusableMoveRowsCannotStandInForAnOriginalReceipt() throws {
        for mode in ["missing-cache", "missing-original", "missing-destination", "same-place", "missing-fingerprint"] {
            let f = try Fixture(approve: true)
            let item = ResultReceipt.Moved(original: mode == "missing-original" ? "" : "fixture/a",
                trashed: mode == "missing-destination" ? "" : (mode == "same-place" ? "fixture/a" : "virtual/a"),
                fingerprint: mode == "missing-fingerprint" ? "" : "fingerprint")
            let receipt = CacheReceipt(cache: mode == "missing-cache" ? "" : "cache", planned: [item.original],
                moved: [item], allocated: 0, regenerated: false, freeBefore: nil, freeAfter: nil, at: f.receipt.at)
            try f.replace { $0.outcome = .moved(receipt) }
            XCTAssertNil(f.read(try f.check()), mode)
        }
    }

    func testASecondActionWithNoOriginalPhoneResultProvidesNoFirstAnswer() throws {
        let f = try Fixture(approve: true)
        let op = UUID(), decision = UUID()
        let facts: [String: Any] = ["decision": decision.uuidString, "operation": op.uuidString,
            "offer": f.id.uuidString, "index": 0, "volume": UUID().uuidString,
            "decidedAt": f.start + 30, "state": "completed"]
        let second = try JSONDecoder().decode(PhoneCacheSecondChoice.Outcome.self,
                                               from: JSONSerialization.data(withJSONObject: facts))
        f.record.phoneResults = nil
        f.record.phoneReturns = [f.index: .init(generation: 1, secondChoices: [decision: second])]
        f.record.hostStamps = [f.index: f.stamps()]
        f.record.hostSequence = 30
        try f.write()
        let before = try f.bytes()
        XCTAssertNil(f.read(try f.check()))
        XCTAssertNil(f.match(try f.check()))
        XCTAssertEqual(before, try f.bytes())
    }
}
