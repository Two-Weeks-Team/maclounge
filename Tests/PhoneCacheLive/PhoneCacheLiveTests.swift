import CoreGraphics
import Foundation
import MacLoungeKit

/// Standalone synthetic test. Compile with the exact PhoneLink decision methods, the label
/// geometry predicate, and the previous PhoneCacheTime Example. No app or storage service.
@MainActor
private final class Sheet {
    let fixture = Example()
    lazy var review = PhoneCacheChoice.Review(offer: fixture.offer, session: link.cacheChoice.session)
    var ticket: UUID?
    var ms: Int64 = -7_000
    var seq: Int64 = 2
    var saves = true
    var reads = 0
    var requests = 0
    var stops = 0
    var changed: (@MainActor () -> Void)?
    var adjust: ((inout PhoneCacheTime.Access) -> Void)?
    var onWrite: (() -> Void)?
    var onWatch: (() -> Void)?
    var available = true
    var watchable = true

    lazy var link = PhoneLink(fixture.phone, now: { [unowned self] in Example.uptime(ms) }, save: { [unowned self] saved in
        fixture.writes += 1
        onWrite?()
        if saves { fixture.expected = saved }
        return saves
    })

    func install() {
        link.cacheTimeSource = { [unowned self] id in
            requests += 1
            precondition(id == fixture.offer.id)
            return .init(probe: fixture.probe!, current: { [unowned self] in
                reads += 1
                guard available else { return nil }
                var access = fixture.access(ms, seq)
                adjust?(&access)
                return access
            }, watch: { [unowned self] callback in
                changed = callback
                onWatch?()
                if !watchable { return nil }
                return { [unowned self] in stops += 1 }
            })
        }
    }

    func begin(provider: Bool = true, permitted: Bool = true) {
        link.accept(fixture.phone, permitted: permitted)
        if provider { install() }
        ticket = link.watchCacheDisplay(review)
    }

    func display(_ at: Int64 = -5_000, seq: Int64 = 3) {
        ms = at
        self.seq = seq
        if let ticket { link.sawCacheDisplay(review, ticket: ticket) }
    }

    @discardableResult
    func tap(_ at: Int64 = 0, seq: Int64 = 9, approve: Bool = false) -> Bool {
        ms = at
        self.seq = seq
        return link.answerCache(review, approve: approve, display: ticket)
    }

    func read() -> PhoneCacheTime.Observation? { fixture.read() }

    func replace(_ change: String) {
        let o = fixture.offer
        let next = CacheOffer(id: change == "identity" ? UUID() : o.id,
                              target: change == "target" ? "other" : o.target,
                              revision: change == "selection" ? o.revision + 1 : o.revision,
                              project: change == "project" ? "Elsewhere" : o.project,
                              kind: change == "kind" ? "New" : o.kind,
                              allocated: change == "allocation" ? 90 : o.allocated,
                              lastChanged: nil, expires: change == "expiry" ? o.expires.addingTimeInterval(1) : o.expires,
                              secondsLeft: change == "expired" ? 0 : 60)
        var choice = fixture.phone
        choice.cache.receive(offer: change == "missing" ? nil : next, outcome: nil, now: Example.uptime(ms), shared: true)
        link.accept(choice)
    }
}

@main @MainActor
struct PhoneCacheLiveTests {
    static var total = 0
    static var failures = 0

    static func check(_ name: String, _ passed: Bool) {
        total += 1
        if !passed { failures += 1 }
        print(passed ? "PASS" : "FAIL", name)
    }

    static func visibility() {
        let visible = CGRect(x: 0, y: 0, width: 375, height: 600)
        let folder = CGRect(x: 30, y: 15, width: 160, height: 38)
        let bytes = CGRect(x: 30, y: 60, width: 175, height: 51)
        let buttons = CGRect(x: 0, y: 440, width: 375, height: 160)
        func fits(_ first: CGRect, _ second: CGRect, in viewport: CGRect = visible,
                  controls: CGRect? = nil, inline: Bool = true) -> Bool {
            CacheLabelFrame(project: first, amount: second, viewport: viewport, controls: controls, inline: inline) != nil
        }
        let offer = Sheet().fixture.offer
        let formatted = ByteCountFormatter.string(fromByteCount: offer.allocated, countStyle: .file)
        check("actual project and amount", CacheLabelFrame.matches(offer, project: offer.project, amount: formatted))
        check("another project", !CacheLabelFrame.matches(offer, project: offer.project + "2", amount: formatted))
        check("another amount", !CacheLabelFrame.matches(offer, project: offer.project, amount: formatted + "2"))
        check("portrait, pinned controls", fits(folder, bytes, controls: buttons, inline: false))
        let large = CGRect(x: 0, y: 0, width: 320, height: 190)
        check("large type, only the labels fit, footer clipped", fits(CGRect(x: 10, y: 0, width: 299, height: 95),
                                                                      CGRect(x: 10, y: 102, width: 298, height: 85), in: large))
        check("landscape simultaneous", fits(folder, bytes, in: CGRect(x: 0, y: 0, width: 780, height: 112)))
        check("landscape clipped amount", !fits(folder, bytes, in: CGRect(x: 0, y: 0, width: 780, height: 110)))
        check("label under navigation", !fits(folder.offsetBy(dx: 0, dy: -16), bytes))
        check("clipped project edge", !fits(folder.offsetBy(dx: -31, dy: 0), bytes))
        check("amount under pinned controls", !fits(folder, bytes.offsetBy(dx: 0, dy: 342), controls: buttons, inline: false))
        check("unknown pinned area", !fits(folder, bytes, inline: false))
        check("unexpected controls after rotation", !fits(folder, bytes, controls: buttons))
        check("overlapping labels", !fits(folder, bytes.offsetBy(dx: 0, dy: -8)))
        check("missing label", !fits(.zero, bytes) && !fits(folder, .null))
        check("non-finite coordinates", !fits(.infinite, bytes) && !fits(folder, bytes, in: .infinite))
        check("negative height", !fits(CGRect(x: 10, y: 35, width: 10, height: -15), bytes))
        check("negative viewport extent", !fits(folder, bytes, in: CGRect(x: 0, y: 180, width: 375, height: -180)))
    }

    static func answerAndRetry() {
        for approve in [false, true] {
            for mode in ["no-provider", "never-shown", "valid", "late-first-callback"] {
                let q = Sheet()
                q.begin(provider: mode != "no-provider")
                if mode == "valid" { q.display() }
                check("\(mode) original storage", q.tap(approve: approve) && q.fixture.writes == 1 &&
                      q.link.cache.answer?.approve == approve && q.link.cache.answer == q.fixture.expected?.answer)
                if mode == "late-first-callback" { q.display(1_000, seq: 10) }
                q.link.closeCacheDisplay(q.ticket)
                let value = q.read()
                check("\(mode) paired evidence only", mode == "valid" ? value?.elapsedMS == 5_000 && value?.rejected == !approve : value == nil)
                check("\(mode) duplicate tap", !q.tap(1_000, seq: 11, approve: !approve) && q.fixture.writes == 1)
            }
        }
        let q = Sheet()
        q.begin()
        q.display()
        q.saves = false
        check("failure not sent", !q.tap(-3_000, seq: 5, approve: true) && q.link.cache.answer == nil &&
              q.link.cacheChoice.answerUnsaved(q.fixture.offer) == true && q.read() == nil)
        q.display(-2_000, seq: 6)
        q.saves = true
        for _ in 1...3 { q.link.accept(q.link.cacheChoice) }
        check("refresh never writes", q.fixture.writes == 1)
        check("fresh tap stores refusal", q.tap() && q.fixture.writes == 2 && q.link.cache.answer?.approve == false)
        let value = q.read()
        check("retry keeps first frame", value?.first?.seq == 3 && value?.elapsedMS == 5_000 && value?.rejected == true)
        q.display(1_000, seq: 10)
        check("late callback after a valid pair", q.read() == value && q.stops == 1)
        let late = Sheet()
        late.begin()
        late.saves = false
        check("unseen failed tap keeps ordinary retry", !late.tap(-3_000, seq: 5) &&
              late.link.cacheChoice.answerUnsaved(late.fixture.offer) == false && late.fixture.writes == 1)
        check("unseen failed tap ends frame witness", late.link.cacheDisplayTicket == nil && late.stops == 1)
        late.display(-2_000, seq: 6)
        late.saves = true
        check("retry cannot invent a first frame after the first tap",
              late.tap(approve: true) && late.fixture.writes == 2 && late.link.cache.answer?.approve == true && late.read() == nil)
        let write = Sheet()
        write.begin()
        write.display()
        write.onWrite = { [unowned write] in write.ms = 250; write.seq = 10 }
        check("only after successful persistence", write.tap() && write.read()?.elapsedMS == 5_250)
    }

    static func interruptions() {
        for mode in ["no-access", "denied", "no-retention", "wrong-tag", "wrong-offer", "wrong-selection",
                     "unknown-sharing", "watch-failed", "watch-revoked", "disconnected", "source-replaced",
                     "closed", "wrong-ticket", "permission", "permission-at-save", "sharing", "generation",
                     "missing-clock", "expired-at-save", "retention-at-save", "not-live", "pending-session"] {
            let q = Sheet()
            switch mode {
            case "no-access": q.available = false
            case "denied": q.adjust = { $0.mayMeasure = false }
            case "no-retention": q.adjust = { $0.mayRetain = false }
            case "wrong-tag": q.adjust = { $0.card.scope.tag = "different" }
            case "wrong-offer": q.adjust = { $0.card.offer = UUID() }
            case "wrong-selection": q.adjust = { $0.card.scope.selection += 1 }
            case "unknown-sharing": q.adjust = { $0.cacheShared = nil }
            case "watch-failed": q.watchable = false
            case "watch-revoked": q.onWatch = { [unowned q] in q.changed?() }
            case "pending-session": q.link.foreground = false
            default: break
            }
            q.begin(permitted: mode != "sharing")
            q.display()
            switch mode {
            case "disconnected": q.link.interrupted()
            case "source-replaced": q.install()
            case "closed": q.link.closeCacheDisplay(q.ticket)
            case "wrong-ticket": q.ticket = UUID()
            case "permission": q.changed?()
            case "permission-at-save": q.onWrite = { [unowned q] in q.changed?() }
            case "generation": q.adjust = { $0.card.generation = "new" }
            case "missing-clock": q.available = false
            case "expired-at-save": q.adjust = { $0.authorizedUntil = $0.point.utcMS }
            case "retention-at-save": q.adjust = { $0.retainedUntil = $0.point.utcMS }
            case "not-live": q.link.storageAvailable = false
            default: break
            }
            if mode != "wrong-ticket" { q.display(-500, seq: 8) }
            let permitted = mode != "not-live" && mode != "pending-session"
            check("\(mode) ordinary choice requires current session",
                  q.tap() == permitted && q.fixture.writes == (permitted ? 1 : 0) && q.read() == nil)
            check("\(mode) no active watcher", !q.link.pendingDisplay && q.stops <= 1)
        }
        for edit in ["identity", "target", "selection", "project", "allocation", "expiry", "expired", "kind", "missing"] {
            let q = Sheet()
            q.begin()
            q.display()
            q.replace(edit)
            check("change \(edit) stops synchronously", q.stops == 1 && !q.link.pendingDisplay)
            q.link.accept(q.fixture.phone)
            q.display()
            check("replayed \(edit) cannot rearm", q.link.watchCacheDisplay(q.review) == nil &&
                  q.tap() && q.read() == nil && q.fixture.writes == 1)
        }
        let unmeasured = Sheet()
        unmeasured.begin(provider: false)
        check("no provider has no owner request or observation", unmeasured.ticket == nil &&
              unmeasured.requests == 0 && unmeasured.reads == 0 && unmeasured.read() == nil)
        unmeasured.install()
        unmeasured.link.poll(pollFor(.receive, cacheShared: true, cacheOffer: unmeasured.fixture.offer))
        let secondChance = unmeasured.link.watchCacheDisplay(unmeasured.review)
        check("late installation cannot restart an already opened offer", secondChance == nil && unmeasured.requests == 0)
        unmeasured.link.closeCacheDisplay(secondChance)
        let withoutSharing = Sheet()
        withoutSharing.begin(permitted: false)
        withoutSharing.link.poll(pollFor(.receive, cacheShared: true, cacheOffer: withoutSharing.fixture.offer))
        let afterGrant = withoutSharing.link.watchCacheDisplay(withoutSharing.review)
        check("new permission cannot backfill a first opening", afterGrant == nil && withoutSharing.requests == 0)
        withoutSharing.link.closeCacheDisplay(afterGrant)
        let stop = Sheet()
        stop.begin()
        stop.display()
        stop.link.closeCacheDisplay(stop.ticket)
        check("close is not decline", stop.fixture.writes == 0 && stop.read() == nil && stop.link.cache.answer == nil)
        check("reopen cannot reset first time", stop.link.watchCacheDisplay(stop.review) == nil &&
              stop.requests == 1 && stop.stops == 1)
        let receipt = Sheet()
        receipt.begin()
        receipt.display()
        check("direct call cannot infer display from a prior ticket",
              receipt.link.answerCache(receipt.review, approve: true) && receipt.read() == nil)
        let sharing = Sheet()
        sharing.begin()
        sharing.display()
        sharing.link.accept(sharing.fixture.phone, permitted: false)
        check("sharing withdrawn", sharing.stops == 1 && sharing.tap() && sharing.read() == nil)
        let same = Sheet()
        same.begin()
        same.display()
        same.replace("no-change")
        check("equivalent poll preserves initial frame", same.link.cacheDisplayTicket == same.ticket &&
              same.ticket != nil && same.stops == 0 && same.tap() && same.read()?.elapsedMS == 5_000)
        let revoke = Sheet()
        revoke.begin()
        let old = revoke.ticket
        revoke.changed?()
        check("revocation detaches mounted witness", old != nil && revoke.link.cacheDisplayTicket == nil &&
              revoke.stops == 1 && !revoke.link.pendingDisplay)
        revoke.display()
        check("revocation before first frame", revoke.tap() && revoke.read() == nil)
        let a = Sheet()
        a.begin()
        a.display()
        a.link.closeCacheDisplay(a.ticket)
        let b = Example(index: 1)
        let again = Example()
        a.link.cacheTimeSource = { id in
            let ex = id == b.offer.id ? b : again
            return .init(probe: ex.probe!, current: { ex.access(-5_000, 3) }, watch: { _ in {} })
        }
        a.link.accept(b.phone)
        let second = a.link.watchCacheDisplay(.init(offer: b.offer, session: a.link.cacheChoice.session))
        check("different offer can be observed", second != nil)
        a.link.closeCacheDisplay(second)
        a.link.accept(again.phone)
        check("A then B then A cannot restart A", a.link.watchCacheDisplay(.init(offer: again.offer, session: a.link.cacheChoice.session)) == nil)

        let switched = Sheet()
        switched.link.accept(switched.fixture.phone)
        switched.link.cacheTimeSource = { [unowned switched] _ in
            switched.link.cacheTimeSource = nil
            return .init(probe: switched.fixture.probe!, current: { switched.fixture.access(-5_000, 3) },
                         watch: { _ in {} })
        }
        check("provider retired during setup", switched.link.watchCacheDisplay(switched.review) == nil)
        let waiting = Sheet()
        waiting.begin()
        waiting.display()
        waiting.link.status = .stale
        check("stale connection unable to store", !waiting.tap() && waiting.fixture.writes == 0)
        waiting.link.interrupted()
    }

    static func pollFor(_ sharing: PhoneSharing?, cacheShared: Bool?, cacheOffer: CacheOffer?, withheld: Bool = false) -> MacPoll {
        MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 32, diskFree: nil),
                receipt: nil, storage: .init(notice: nil, reply: nil, withheld: withheld),
                phoneSharing: sharing, cacheOffer: cacheOffer, cacheShared: cacheShared)
    }

    static func registrationAndPoll() {
        for mode in ["current", "recent", "stale", "missing-update", "app-inactive", "background", "storage",
                     "registration", "unregistered", "sharing-pending", "projects-pending", "sharing-unsaved", "projects-unsaved"] {
            let q = Sheet()
            q.begin()
            q.display()
            switch mode {
            case "recent": q.link.lastAge = 4.999
            case "stale": q.link.lastAge = 5
            case "missing-update": q.link.lastAge = nil
            case "app-inactive": UIApplication.shared.applicationState = .inactive
            case "background": q.link.foreground = false
            case "storage": q.link.storageAvailable = false
            case "registration": q.link.key = "other"
            case "unregistered": q.link.key = nil
            case "sharing-pending": q.link.sharingAnswer = true
            case "projects-pending": q.link.projectAnswer = true
            case "sharing-unsaved": q.link.sharingUnsaved = true
            case "projects-unsaved": q.link.projectsUnsaved = true
            default: break
            }
            let saved = q.tap()
            UIApplication.shared.applicationState = .active
            let paired = mode == "current" || mode == "recent"
            let value = q.read()
            check("session gate \(mode)", saved == paired && q.fixture.writes == (paired ? 1 : 0) &&
                  (paired ? value?.elapsedMS == 5_000 : value == nil))
        }
        for mode in ["current", "decline", "no-sharing", "withheld", "no-cache", "cache-stopped", "discontinuous", "lost-offer"] {
            let q = Sheet()
            q.begin()
            q.display()
            q.link.poll(pollFor(.receive, cacheShared: true, cacheOffer: q.fixture.offer))
            let poll = pollFor(mode == "no-sharing" ? nil : (mode == "decline" ? .decline : .receive),
                               cacheShared: mode == "no-cache" ? nil : mode != "cache-stopped",
                               cacheOffer: mode == "lost-offer" ? nil : q.fixture.offer, withheld: mode == "withheld")
            q.link.poll(poll, continuous: mode != "discontinuous", withheld: mode == "withheld")
            check("received poll \(mode) watcher", q.link.pendingDisplay == (mode == "current"))
            q.link.poll(pollFor(.receive, cacheShared: true, cacheOffer: q.fixture.offer))
            q.display(-500, seq: 8)
            let saved = q.tap()
            let value = q.read()
            let sameSession = mode == "current"
            check("return after poll \(mode) cannot reset", saved == sameSession &&
                  q.fixture.writes == (sameSession ? 1 : 0) &&
                  (mode == "current" ? value?.elapsedMS == 5_000 : value == nil))
        }
    }

    static func retiredSheet() {
        for change in ["registration", "settings", "selection", "disconnect"] {
            let q = Sheet()
            q.begin()
            q.display()
            let original = q.review
            let frame = pollFor(.receive, cacheShared: true, cacheOffer: q.fixture.offer)
            q.link.poll(frame)
            switch change {
            case "registration":
                q.link.accept(PhoneCacheChoice(registration: "other"))
                q.link.accept(PhoneCacheChoice(registration: "tag"))
            case "settings":
                q.link.projectAnswer = true
                q.link.poll(frame)
                q.link.projectAnswer = nil
            case "selection":
                let other = MacPoll(metrics: frame.metrics, receipt: nil, phoneSharing: .receive,
                    sharingRevision: UUID(), projectQuestion: .init(id: UUID(), projects: [.init(id: "B", name: "B")],
                    reading: ["B"], asking: []), cacheOffer: q.fixture.offer, cacheShared: true)
                q.link.poll(other)
            default: q.link.poll(frame, continuous: false)
            }
            q.link.poll(frame)
            q.display(-200, seq: 8)
            check("old review retired: \(change)", !q.tap() && q.fixture.writes == 0 &&
                  q.link.cache.answer == nil && q.read() == nil && !q.link.pendingDisplay)
            let reopened = PhoneCacheChoice.Review(offer: original.offer, session: q.link.cacheChoice.session)
            check("fresh choice without a second clock: \(change)",
                  q.link.watchCacheDisplay(reopened) == nil && q.link.answerCache(reopened, approve: false) &&
                  q.fixture.writes == 1 && q.link.cache.answer?.approve == false && q.read() == nil)
        }
    }

    static func expiry() async {
        let q = Sheet()
        q.adjust = { $0.retainedUntil = Example.zero - 6_980 }
        q.begin()
        check("expiry armed", q.link.pendingDisplay)
        try? await Task.sleep(for: .milliseconds(80))
        check("expiry even without another callback", !q.link.pendingDisplay && q.stops == 1)
        q.display()
        check("expiry cannot revive", q.tap() && q.read() == nil)
    }

    static func main() async {
        visibility()
        answerAndRetry()
        interruptions()
        registrationAndPoll()
        retiredSheet()
        await expiry()
        print("conditions", total, "failed", failures)
        if failures > 0 { exit(1) }
    }
}
