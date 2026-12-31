import Foundation
import MacLoungeKit

/// Compile with PhoneCacheChoice.swift and PhoneCacheTime.swift. No app, network, files or real clocks.
@MainActor
final class Example {
    typealias Time = PhoneCacheTime
    nonisolated static let start: Int64 = 1_893_456_000
    nonisolated static let end = start + 604_800
    nonisolated static let zero = start * 1_000
    var phone: PhoneCacheChoice
    var card: Time.Card
    var offer: CacheOffer
    var probe: Time?
    var writes = 0
    var reads = 0
    var expected: CacheDecision.Saved?
    let arrival: Int64

    init(index: Int = 0, proposal: String = "K0", arrival: Int64 = -9_000,
         lifetime: Int64 = 600_000, selection: Int = 9) {
        self.arrival = arrival
        let id = UUID(uuidString: String(format: "00000000-1111-2222-3333-%012d", index))!
        let target = Data(repeating: UInt8(index + 1), count: 32).base64EncodedString()
        let scope = Time.Scope(device: "A", registration: "P", phone: "I", tag: "tag", grant: "epoch",
                               role: "owner", purpose: "weekly", selection: selection,
                               timer: "continuous", originMS: Self.zero - 100_000)
        card = Time.Card(scope: scope, offer: id, target: target, proposal: proposal,
                         id: "c\(index)", generation: "g", digest: "d\(index)", edition: "v1")
        offer = CacheOffer(id: id, target: target, revision: selection, project: "Example", kind: "Build",
                           allocated: 80, lastChanged: nil,
                           expires: Date(timeIntervalSince1970: Double(Self.zero + arrival + lifetime) / 1_000),
                           secondsLeft: Double(lifetime) / 1_000)
        phone = PhoneCacheChoice(registration: scope.tag)
        phone.cache.receive(offer: offer, outcome: nil, now: Self.uptime(arrival), shared: true)
        probe = Time(current: access(arrival, 1))
    }

    static func uptime(_ ms: Int64) -> Double { Double(100_000 + ms) / 1_000 }

    func access(_ ms: Int64, _ seq: Int64) -> Time.Access {
        let point = Time.Point(timer: "continuous", utcMS: Self.zero + ms, uptimeMS: ms + 100_000, seq: seq)
        return Time.Access(card: card, point: point, shared: .receive, cacheShared: true,
                           mayDecide: true, mayMeasure: true, mayRetain: true, active: true,
                           authorizedFrom: Self.zero - 80_000, authorizedUntil: Self.zero + 1_700_000_000,
                           retainedUntil: Self.zero + 1_800_000_000)
    }

    func show(_ ms: Int64 = -5_000, _ seq: Int64 = 6) {
        probe?.displayed(offer, on: phone, folder: offer.project, bytes: offer.allocated, current: access(ms, seq))
    }

    @discardableResult
    func choose(_ ms: Int64 = 0, _ seq: Int64 = 9, yes: Bool = false, saves: Bool = true,
                atSave: Time.Access? = nil) -> Bool {
        let point = atSave ?? access(ms, seq)
        return phone.answer(offer, approve: yes, now: Self.uptime(ms), timing: probe,
                            observed: { point }, persist: { value in
                                writes += 1
                                if saves { expected = value }
                                return saves
                            })
    }

    func ledger(asOfUTC: Int64 = end) -> Time.Confirmation? {
        guard let original = expected?.answer else { return nil }
        return .init(card: card, source: "ledger-\(card.id)", asOfUTC: asOfUTC, original: original,
                     result: original.approve ? .accepted : .kept)
    }

    func read(_ date: Int64 = end, seq: Int64 = 100,
              proof: (() -> Time.Confirmation?)? = nil) -> Time.Observation? {
        probe?.read(fromUTC: date - 604_800, asOfUTC: date,
                    current: { self.access((date - Self.start) * 1_000, seq) },
                    confirm: { self.reads += 1; return proof == nil ? self.ledger(asOfUTC: date) : proof?() })
    }
}

#if !fixture
@main @MainActor
struct PhoneCacheTimeTests {
    typealias Time = PhoneCacheTime
    static var total = 0
    static var failures = 0

    static func check(_ name: String, _ result: Bool) {
        total += 1
        if !result { failures += 1 }
        print(result ? "PASS" : "FAIL", name)
    }

    static func decisions() {
        let test = Example(index: 1, proposal: "K2")
        test.show(11_000, 15)
        test.show(13_000, 16)
        check("new tap saved", test.choose(18_000, 17, yes: true))
        let one = test.read()
        check("redisplay keeps first", one?.elapsedMS == 7_000 && one?.first?.seq == 15)
        check("approval recorded by phone", one?.saved.seq == 17 && one?.rejected == false)
        check("two verified reads per result", test.read() == one && test.writes == 1 && test.reads == 4)

        let failure = Example()
        failure.show()
        check("failed write", !failure.choose(-2_000, 7, yes: true, saves: false))
        check("no auto retry", failure.phone.cache.answer == nil && failure.phone.answerUnsaved(failure.offer) == true)
        for _ in 0..<3 {
            failure.phone.cache.receive(offer: failure.offer, outcome: nil, now: Example.uptime(-1_000), shared: true)
        }
        check("polls do not save", failure.writes == 1 && failure.expected == nil)
        failure.show(-1_000, 8)
        check("only a fresh tap saves", failure.choose() && !failure.choose(1_000, 10, yes: true))
        let retried = failure.read()
        check("retry from first showing", retried?.elapsedMS == 5_000 && retried?.rejected == true && failure.writes == 2)
        failure.probe?.disappeared()
        check("automatic close after success", failure.read() == retried)

        let unopened = Example()
        check("delivery is not display", unopened.choose() && unopened.read()?.first == nil && unopened.read()?.rejected == true)
        let noReply = Example()
        noReply.show()
        noReply.probe?.disappeared()
        check("closed no answer", noReply.read() == nil && noReply.reads == 0 && noReply.writes == 0)
        let suspended = Example()
        suspended.show()
        suspended.probe?.interruptedDisplay()
        check("missing resumed display", suspended.choose() && suspended.read() == nil)
        let nothing = Example()
        nothing.show()
        check("no response is not Keep", nothing.read() == nil && nothing.reads == 0)
        let unsaved = Example()
        unsaved.show()
        check("no decision for unsaved tap", !unsaved.choose(saves: false) && unsaved.read() == nil && unsaved.reads == 0)
        let back = Example()
        back.show()
        back.probe?.interruptedDisplay()
        back.show(-1_000, 8)
        check("background cannot restart a shorter timer", back.choose() && back.read()?.elapsedMS == nil && back.read()?.rejected == true)

        for missing in ["folder", "size", "mismatch"] {
            let t = Example()
            t.probe?.displayed(t.offer, on: t.phone, folder: missing == "folder" ? nil : t.offer.project,
                               bytes: missing == "size" ? nil : (missing == "mismatch" ? 9 : 80),
                               current: t.access(-5_000, 6))
            check("incomplete \(missing) not measured", t.choose() && t.read()?.first == nil)
        }
        let partial = Example()
        partial.probe?.displayed(partial.offer, on: partial.phone, folder: nil, bytes: 80, current: partial.access(-6_000, 5))
        partial.show()
        partial.show()
        check("first complete frame and duplicate", partial.choose() && partial.read()?.elapsedMS == 5_000)

        let same = Example()
        same.show(0, 6)
        check("proven zero", same.choose() && same.read()?.elapsedMS == 0)
        let ms = Example()
        ms.show(-1, 6)
        check("millisecond precision across UTC boundary", ms.choose() && ms.read()?.elapsedMS == 1)
        let delayed = Example()
        delayed.show()
        check("save stamp wins over arrival and later lookup",
              delayed.choose(-100, 9, atSave: delayed.access(250, 9)) && delayed.read()?.elapsedMS == 5_250)
        let expired = Example(lifetime: 9_000)
        expired.show()
        check("tap at expiry", !expired.choose() && expired.read() == nil && expired.writes == 0)
        let slow = Example(lifetime: 9_001)
        slow.show()
        check("C4 saved but timing window expired during write", slow.choose(atSave: slow.access(1, 9))
              && slow.read() == nil && slow.phone.cache.answer == slow.expected?.answer)
        let until = Example(arrival: 604_790_000)
        until.show(604_795_000, 6)
        check("right endpoint not counted", until.choose(604_800_000, 9) && until.read() == nil && until.reads == 0)
        check("same endpoint next interval", until.read(Example.end + 604_800, seq: 101)?.elapsedMS == 5_000)
    }

    static func authority() {
        typealias Alter = (inout Time.Access) -> Void
        let invalid: [(String, Alter)] = [
            ("no sharing", { $0.shared = nil }), ("declined", { $0.shared = .decline }),
            ("cache scope missing", { $0.cacheShared = nil }), ("cache sharing off", { $0.cacheShared = false }),
            ("decision role absent", { $0.mayDecide = false }), ("measurement refused", { $0.mayMeasure = false }),
            ("unknown retention", { $0.mayRetain = false }), ("inactive", { $0.active = false }),
            ("authorization starts later", { $0.authorizedFrom = $0.point.utcMS + 1 }),
            ("permission ended", { $0.authorizedUntil = $0.point.utcMS }),
            ("retention ended", { $0.retainedUntil = $0.point.utcMS }),
            ("negative absolute date", { $0.point.utcMS = -1 }), ("missing sequence", { $0.point.seq = 0 }),
            ("saturated sequence", { $0.point.seq = Int64.max }), ("wrong timer", { $0.point.timer = "other" }),
            ("clock jump", { $0.point.utcMS += 1 }), ("uptime jump", { $0.point.uptimeMS += 1 }),
            ("invalid origin", { $0.card.scope.originMS = -1 }), ("invalid selection", { $0.card.scope.selection = -1 }),
            ("missing grant", { $0.card.scope.grant = "" }), ("missing role", { $0.card.scope.role = "" }),
            ("unknown card", { $0.card.id = "" }), ("missing digest", { $0.card.digest = "" }),
            ("missing proposal", { $0.card.proposal = "" }), ("foreign path", { $0.card.scope.phone = "a/b" }),
            ("target is not the C4 digest", { $0.card.target = "d0" }),
        ]
        let replacements: [(String, Alter)] = [
            ("another device", { $0.card.scope.device = "B" }),
            ("other registration", { $0.card.scope.registration = "Q" }),
            ("another local key tag", { $0.card.scope.tag = "other" }),
            ("another phone", { $0.card.scope.phone = "Ib" }),
            ("off then on", { $0.card.scope.grant = "new" }),
            ("other selection", { $0.card.scope.selection += 1 }),
            ("other role", { $0.card.scope.role = "observer" }),
            ("other purpose", { $0.card.scope.purpose = "survey" }),
            ("new timer", { $0.point.timer = "new"; $0.card.scope.timer = "new" }),
            ("replacement cache", { $0.card.offer = UUID(uuidString: "00000000-0000-0000-0000-000000000002")! }),
            ("other target", { $0.card.target = Data(repeating: 7, count: 32).base64EncodedString() }),
            ("other proposal", { $0.card.proposal = "K3" }),
            ("other card", { $0.card.id = "c2" }),
            ("previous generation", { $0.card.generation = "old" }),
            ("digest changed", { $0.card.digest = "new" }),
            ("edition changed", { $0.card.edition = "v2" }),
            ("origin changed", { $0.point.uptimeMS += 10; $0.card.scope.originMS -= 10 }),
            ("retroactive extension", { $0.retainedUntil += 1 }),
            ("backdated permission", { $0.authorizedFrom -= 1 }),
        ]
        check("default absent", Time(current: nil) == nil)
        for (name, alter) in invalid {
            let sample = Example()
            var a = sample.access(0, 10)
            alter(&a)
            check("no acquisition \(name)", Time(current: a) == nil)
        }
        for (name, alter) in invalid + replacements {
            let t = Example()
            t.show()
            var a = t.access(0, 9)
            alter(&a)
            check("hold on save \(name)", t.choose(atSave: a) && t.read() == nil && t.reads == 0
                  && t.writes == 1 && t.phone.cache.answer?.approve == false)
            let revoked = Example()
            revoked.show()
            _ = revoked.choose()
            var grant = revoked.access(604_800_000, 100)
            alter(&grant)
            let held = revoked.probe?.read(fromUTC: Example.start, asOfUTC: Example.end, current: { grant },
                                           confirm: { revoked.reads += 1; return revoked.ledger() })
            check("no revival \(name)", held == nil && revoked.read(seq: 101) == nil && revoked.reads == 0)
        }
        for (ms, seq) in [(Int64(-6_000), Int64(9)), (1, 6), (1, 5), (-1, 9)] {
            let reversed = Example()
            reversed.show()
            check("out-of-order \(ms),\(seq)", reversed.choose(atSave: reversed.access(ms, seq)) && reversed.read() == nil)
        }
        let shortened = Example()
        shortened.show()
        var short = shortened.access(-1_000, 8)
        short.retainedUntil = Example.zero + 50
        check("shorter retention accepted", shortened.probe?.refresh(short) == true)
        check("earlier lease cannot return", shortened.choose() && shortened.read() == nil)
        let tag = Example()
        tag.phone = PhoneCacheChoice(registration: "Q")
        tag.phone.cache.receive(offer: tag.offer, outcome: nil, now: Example.uptime(-6_000), shared: true)
        tag.show()
        check("never combine another phone registration", tag.choose() && tag.read() == nil)
        let missing = Example()
        missing.show()
        missing.probe?.invalidate()
        check("withdrawn", missing.choose() && missing.read() == nil && missing.writes == 1)
    }

    static func confirmation() {
        typealias Alter = (inout Time.Confirmation) -> Void
        let defects: [(String, Alter)] = [
            ("future receipt snapshot", { $0.asOfUTC += 1 }),
            ("different lookup cutoff", { $0.asOfUTC -= 1 }),
            ("empty source", { $0.source = "" }), ("path source", { $0.source = "path/to/file" }),
            ("changed registration", { $0.card.scope.registration = "Q" }),
            ("earlier generation", { $0.card.generation = "older" }),
            ("foreign source", { $0.card.digest = "different" }),
            ("other proposal", { $0.card.proposal = "Ka" }),
            ("other offer", { $0.original = CacheAnswer(offer: UUID(), target: $0.card.target, revision: 9, approve: false) }),
            ("other target", { $0.original = CacheAnswer(offer: $0.card.offer, target: "other", revision: 9, approve: false) }),
            ("other revision", { $0.original = CacheAnswer(offer: $0.card.offer, target: $0.card.target, revision: 8, approve: false) }),
            ("other choice", { $0.original = CacheAnswer(offer: $0.card.offer, target: $0.card.target, revision: 9, approve: true) }),
            ("approval for Keep", { $0.result = .accepted }),
            ("expired", { $0.result = .expired }), ("cancelled", { $0.result = .cancelled }),
            ("unknown", { $0.result = .unknown }),
        ]
        for (name, alter) in defects {
            let t = Example()
            t.show()
            _ = t.choose()
            var falseProof = t.ledger()!
            alter(&falseProof)
            check("unverified \(name)", t.read(proof: { falseProof }) == nil)
        }
        let t = Example()
        t.show()
        _ = t.choose()
        check("no response", t.read(proof: { nil }) == nil)
        check("later actual matching receipt", t.read()?.elapsedMS == 5_000 && t.writes == 1)
        var other = t.ledger()!
        other.source = "replaced"
        check("stable original record", t.read(proof: { other }) == nil)
        let changed = Example()
        changed.show()
        _ = changed.choose()
        check("changed between reads", changed.read(proof: { changed.reads == 1 ? changed.ledger() : nil }) == nil)
        let revoked = Example()
        revoked.show()
        _ = revoked.choose()
        var count = 0
        let row = revoked.probe?.read(fromUTC: Example.start, asOfUTC: Example.end, current: {
            count += 1
            var result = revoked.access(604_800_000, 100)
            result.mayMeasure = count == 1
            return result
        }, confirm: { revoked.ledger() })
        check("withdrawn during read", row == nil && count == 2 && revoked.read() == nil)
        for period in [(Int64(-1), Example.end), (Int64.max, Int64.max), (Example.start, Example.end - 1),
                       (Example.start, Example.end + 1)] {
            let t = Example()
            t.show()
            _ = t.choose()
            let value = t.probe?.read(fromUTC: period.0, asOfUTC: period.1, current: {
                t.access(604_800_000, 100)
            }, confirm: { t.reads += 1; return t.ledger() })
            check("invalid or future interval \(period)", value == nil && t.reads == 0)
        }
        let nop = Example()
        nop.probe = nil
        var sampled = false
        let ok = nop.phone.answer(nop.offer, approve: true, now: Example.uptime(0), timing: nil, observed: {
            sampled = true
            return nil
        }, persist: { _ in true })
        check("disabled does not sample", ok && !sampled && nop.phone.cache.answer?.approve == true)
        for yes in [false, true] {
            for save in [false, true] {
                let ex = Example()
                ex.show()
                var original = ex.phone
                var originalWrites = [CacheDecision.Saved]()
                let old = original.answer(ex.offer, approve: yes, now: Example.uptime(0)) { originalWrites.append($0); return save }
                var observedWrites = [CacheDecision.Saved]()
                let new = ex.phone.answer(ex.offer, approve: yes, now: Example.uptime(0), timing: ex.probe, observed: { nil },
                                          persist: { observedWrites.append($0); return save })
                check("unchanged C4 yes \(yes) save \(save)", old == new && original == ex.phone &&
                      originalWrites == observedWrites && ex.read() == nil)
            }
        }
    }

    static func boundaries() {
        for change in ["folder", "amount", "expires"] {
            let t = Example()
            t.show()
            let old = t.offer
            let replacement = CacheOffer(id: old.id, target: old.target, revision: old.revision,
                                         project: change == "folder" ? "Other" : old.project,
                                         kind: old.kind, allocated: change == "amount" ? 111 : old.allocated, lastChanged: nil,
                                         expires: change == "expires" ? old.expires.addingTimeInterval(10) : old.expires,
                                         secondsLeft: old.secondsLeft)
            t.phone.cache.receive(offer: replacement, outcome: nil, now: Example.uptime(-1_000), shared: true)
            t.offer = replacement
            check("display changed under same ID \(change)", t.choose() && t.read() == nil)
        }
        for result in [Time.Confirmation.Result.expired, .cancelled] {
            let t = Example()
            t.show()
            _ = t.choose()
            var ended = t.ledger()!
            ended.result = result
            check("terminal \(result) cannot be undone by a late reply",
                  t.read(proof: { ended }) == nil && t.read() == nil)
        }
    }

    static func connections() {
        let precise = Example()
        precise.show()
        let proof = precise.access(0, 9)
        let saved = precise.phone.answer(precise.offer, approve: false, now: Example.uptime(0) + 0.000_4,
                                         timing: precise.probe, observed: { proof },
                                         persist: { precise.expected = $0; return true })
        check("a submillisecond tap and save within one measured tick", saved && precise.read()?.elapsedMS == 5_000)

        let t = Example()
        t.show()
        // A newly completed exchange changes the countdown. An older one cannot extend it.
        func remaining(_ seconds: Double) -> CacheOffer {
            CacheOffer(id: t.offer.id, target: t.offer.target, revision: t.offer.revision, project: t.offer.project,
                       kind: t.offer.kind, allocated: t.offer.allocated, lastChanged: nil, expires: t.offer.expires,
                       secondsLeft: seconds)
        }
        t.phone.cache.receive(offer: remaining(2), outcome: nil, now: Example.uptime(-2_000), shared: true)
        t.phone.cache.receive(offer: remaining(600), outcome: nil, now: Example.uptime(-1_000), shared: true)
        check("overlap cannot reopen deadline", !t.choose() && t.read() == nil && t.writes == 0)

        let replay = Example()
        replay.show()
        _ = replay.choose()
        let original = replay.expected
        for _ in 0..<4 {
            replay.phone.cache.receive(offer: nil, outcome: CacheOutcome(offer: replay.offer.id, state: .working),
                                       now: Example.uptime(20_000), shared: true)
        }
        check("repeated poll with no matching record", replay.read(proof: { nil }) == nil && replay.writes == 1)
        replay.phone.cache.receive(offer: nil, outcome: CacheOutcome(offer: replay.offer.id, state: .kept,
                                                                     at: Date(timeIntervalSince1970: Double(Example.start + 999))),
                                   now: Example.uptime(25_000), shared: true)
        check("a visible Mac outcome is not record confirmation", replay.read(proof: { nil }) == nil)
        check("late receipt leaves the clock unchanged", replay.read()?.saved.utcMS == Example.zero && original == replay.expected)

        let abandoned = Example()
        abandoned.show()
        abandoned.probe?.disappeared()
        abandoned.show(-1_000, 8)
        var clockReads = 0
        let stillSaved = abandoned.phone.answer(abandoned.offer, approve: false, now: Example.uptime(0), timing: abandoned.probe,
                                                observed: { clockReads += 1; return abandoned.access(0, 9) },
                                                persist: { abandoned.expected = $0; return true })
        check("no measurement after explicit close", stillSaved && abandoned.read() == nil && clockReads == 0)
        let revoked = Example()
        revoked.show()
        revoked.probe?.invalidate()
        clockReads = 0
        let allowed = revoked.phone.answer(revoked.offer, approve: true, now: Example.uptime(0), timing: revoked.probe,
                                          observed: { clockReads += 1; return revoked.access(0, 9) },
                                          persist: { _ in true })
        check("no new sample after invalidation", allowed && clockReads == 0)

        let reopened = Example()
        reopened.phone = PhoneCacheChoice(registration: "tag", restoring: original!)
        reopened.expected = original
        check("restored saved answer does not forge a timestamp", reopened.read() == nil && reopened.reads == 0)
        let denied = Example()
        denied.show()
        _ = denied.choose()
        var turn = 0
        let result = denied.probe?.read(fromUTC: Example.start, asOfUTC: Example.end, current: {
            turn += 1
            var lease = denied.access(604_800_000, 100)
            if turn == 3 { lease.card.scope.grant = "new" }
            return lease
        }, confirm: { denied.ledger() })
        check("authority after second receipt read", turn == 3 && result == nil && denied.read() == nil)
        let later = Example()
        later.show()
        _ = later.choose()
        let unstable = later.read(proof: {
            var row = later.ledger()!
            if later.reads == 2 { row.result = .cancelled }
            return row
        })
        check("late cancellation during second read", unstable == nil && later.read() == nil)

        let changedTime = Example()
        changedTime.show()
        _ = changedTime.choose()
        _ = changedTime.probe?.refresh(changedTime.access(5_000, 12))
        check("clock going backwards before retrieval",
              changedTime.probe?.refresh(changedTime.access(4_000, 13)) == false && changedTime.read() == nil)
        let replayIdentity = Example()
        replayIdentity.show()
        _ = replayIdentity.choose()
        let retained = replayIdentity.read()
        replayIdentity.probe?.invalidate()
        check("old result unavailable after revocation", retained != nil && replayIdentity.read() == nil)
    }

    static func main() {
        decisions()
        authority()
        confirmation()
        boundaries()
        connections()
        print("checks", total, "failed", failures)
        if failures > 0 { exit(1) }
    }
}
#endif
