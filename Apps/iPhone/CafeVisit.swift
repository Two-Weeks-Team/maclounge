import Foundation
import MacLoungeKit
import Observation

/// One authenticated channel. The owner reports every authority or display change,
/// including a changed room binding, before delivering any more callbacks.
@MainActor
protocol CafeSource: AnyObject {
    var index: CottageEvidenceIndex { get }
    var key: CottageEvidenceIndex.Key { get }
    var changed: (() -> Void)? { get set }
    func access() -> CafeAccess?
    func route(for evidence: CottageEvidenceIndex.Evidence) -> CafeRoute?
    func nextFrame() -> UInt64
    func request(_ request: CottageEvidenceIndex.Request, completion: @escaping (Data?) -> Void)
}

struct CafeAccess {
    let current: CottageEvidenceIndex.Current
    /// Earliest local deadline for showing this page, including consent and freshness.
    let until: ContinuousClock.Instant
}

/// The independently verified link from one publication to a still-open living room card.
/// A cache choice revision and a ledger source revision belong to separate records.
struct CafeRoute: Equatable {
    enum Card: Equatable {
        case cache(PhoneCacheChoice.Review)
        case team(LoungeCard)
    }
    let registration, publication: UUID
    let caseID: String
    let revision: Int64
    let card: Card

    /// A full refresh can reduce the remaining time. It cannot change the
    /// publication, the session or anything the user needs to review.
    func continues(_ original: Self) -> Bool {
        guard case .cache(let latest) = card, case .cache(let prior) = original.card else {
            return self == original
        }
        return registration == original.registration && publication == original.publication &&
            caseID == original.caseID && revision == original.revision &&
            latest.session == prior.session && prior.cafeReview(for: latest.offer) != nil
    }
}

extension PhoneCacheChoice.Review {
    // The caller also checks the live room lease through PhoneLink.currentOffer.
    // Compare every field except the decreasing countdown, including optional
    // evidence. Never replenish a hidden project name from the original offer.
    func cafeReview(for latest: CacheOffer?) -> Self? {
        guard let latest, latest.secondsLeft.isFinite, latest.secondsLeft > 0,
              offer.secondsLeft.isFinite, latest.secondsLeft <= offer.secondsLeft else { return nil }
        var expected = CacheOffer(id: offer.id, target: offer.target, revision: offer.revision,
                                  project: offer.project, kind: offer.kind, allocated: offer.allocated,
                                  lastChanged: offer.lastChanged, expires: offer.expires,
                                  secondsLeft: latest.secondsLeft, keptByActivity: offer.keptByActivity)
        expected.experience = offer.experience
        guard latest == expected else { return nil }
        return Self(offer: latest, session: session)
    }
}

@Observable @MainActor
final class CafeVisit {
    typealias Index = CottageEvidenceIndex
    typealias Event = Index.Evidence
    private(set) var page: Index.Snapshot?
    private(set) var selection: Event?
    private(set) var detail = false
    private(set) var showing = false
    private(set) var inRoomReview = false
    private(set) var deadline: ContinuousClock.Instant?
    @ObservationIgnored var floorTime: TimeInterval = 0
    private var pending: UUID?
    private var source: CafeSource?
    private var bound: Index.Key?
    private var active = false
    private var paired = false
    private var live = false
    private var route: CafeRoute?

    private(set) var needsRecheck = false
    var checking: Bool { pending != nil }
    var textOnly: Bool { page?.offline != false || page?.agents.isEmpty != false }

    // An empty public roster says nothing about work outside the shared record.
    var activityStatus: String {
        guard let page, let deadline, deadline > .now else {
            return "Team records are unavailable. Activity can’t be verified."
        }
        if page.offline { return "Offline. Current team activity can’t be verified." }
        if page.events.isEmpty { return "No public activity to show for this Mac." }
        return "Shared activity is available in the living room."
    }

    func bind(_ next: CafeSource?) {
        if let source {
            source.changed = nil
            if let bound, source !== next || bound != next?.key {
                source.index.refresh(bound, current: nil)
            }
        }
        clear()
        source = next
        bound = next?.key
        next?.changed = { [weak self] in self?.refresh() }
        refresh()
    }

    func activate(paired: Bool, active: Bool, live: Bool) {
        self.paired = paired
        self.active = active
        self.live = live
        if !paired { bind(nil) } else { refresh() }
    }

    private func clear() {
        leave()
        page = nil
        deadline = nil
    }

    private func authorized() -> CafeAccess? {
        guard let source, let bound else { return nil }
        guard paired, source.key == bound, let access = source.access(), access.until > .now else {
            source.index.refresh(bound, current: nil)
            return nil
        }
        return access
    }

    func refresh() {
        guard let source, let access = authorized(),
              let fresh = source.index.snapshot(source.key, current: access.current) else { clear(); return }
        guard live || fresh.offline else {
            source.index.refresh(source.key, current: nil)
            clear()
            return
        }
        guard active else { clear(); return }
        if page?.offline != fresh.offline || page?.key != fresh.key ||
            selection.map({ !fresh.events.contains($0) }) == true {
            dismissSelection()
        }
        page = fresh
        if deadline != access.until { cancelCheck() }
        deadline = access.until
        let current = selection.flatMap { match($0, source: source, access: access) }
        if let route, current?.continues(route) != true { cancelCheck() }
        route = current
    }

    func waitForExpiry() async {
        guard let deadline else { return }
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        guard !Task.isCancelled, self.deadline == deadline else { return }
        refresh()
    }

    func enter() {
        refresh()
        showing = page != nil
    }

    func leave() {
        dismissSelection()
        inRoomReview = false
        showing = false
        floorTime = 0
    }

    func select(_ event: Event, detail: Bool) {
        refresh()
        guard showing, !inRoomReview, page?.events.contains(event) == true else { return }
        cancelCheck()
        selection = event
        self.detail = detail
        refresh()
    }

    func dismissSelection() {
        cancelCheck()
        selection = nil
        detail = false
        route = nil
    }

    func back() {
        refresh()
        if detail, let selection { select(selection, detail: false) }
        else { dismissSelection() }
    }

    private func match(_ evidence: Event, source: CafeSource, access: CafeAccess) -> CafeRoute? {
        guard live, page?.offline == false, let route = source.route(for: evidence),
              source.index.matches(evidence, registration: route.registration, publication: route.publication,
                                   caseID: route.caseID, revision: route.revision, current: access.current)
        else { return nil }
        switch (route.card, evidence.key.stream) {
        case (.cache(let review), .cache) where !review.offer.target.isEmpty && review.offer.revision > 0: return route
        case (.team(let card), .document) where card.kind == "team.v1" && card.generation?.isEmpty == false &&
            !card.digest.isEmpty && Int64(card.fields["Version"] ?? "") == evidence.sourceRevision: return route
        default: return nil
        }
    }

    func review(using current: (CafeRoute.Card) -> Bool) -> CafeRoute? {
        guard showing, detail, !inRoomReview, let route, current(route.card) else { return nil }
        return route
    }

    /// Ask for the exact position again. Only a fresh full response may open the
    /// existing review. No answer or approval travels through this channel.
    func check(_ intended: CafeRoute, using current: @escaping (CafeRoute.Card) -> Bool,
               open: @escaping (CafeRoute.Card) -> Void) {
        refresh()
        guard !checking, let source, let selection, let start = review(using: current), start.continues(intended),
              let access = authorized(),
              let request = source.index.begin(source.key, frame: source.nextFrame(),
                                               current: access.current, checking: selection) else { return }
        let token = UUID()
        needsRecheck = false
        pending = token
        source.request(request) { [weak self, weak source] data in
            guard let self, let source, self.source === source else { return }
            // Leaving a detail cancels navigation, never a newly received withdrawal.
            // The receiver itself drops superseded requests and obsolete connections.
            let result: Index.Update
            if let data, let access = self.authorized() {
                result = source.index.receive(data, for: request, current: access.current)
            } else {
                result = .ignored
            }
            self.refresh()
            guard self.pending == token else { return }
            self.pending = nil
            guard self.selection == selection, let latest = self.review(using: current),
                  latest.continues(start), self.deadline == access.until, access.until > .now else { return }
            if data == nil {
                self.needsRecheck = true
                return
            }
            guard result == .confirmed else { return }
            self.inRoomReview = true
            open(latest.card)
        }
    }

    func cancelCheck() {
        pending = nil
        needsRecheck = false
    }

    func returned() {
        guard inRoomReview else { return }
        refresh()
        inRoomReview = false
    }
}

extension CottageEvidenceIndex.Evidence {
    var cafeRole: String { assignment.role.rawValue.capitalized }
    var cafeAction: String {
        switch action {
        case .read: "Read the build cache evidence"
        case .opinion: "Recorded an opinion"
        case .review(let vote, _): vote == .agree ? "Agreed" : "Disagreed"
        case .reviewRequested: "Asked for a review"
        case .opinionRead: "Read the opinion"
        case .replied: "Replied to the review request"
        case .readback: "Checked the result independently"
        }
    }
    var cafeReason: String? {
        guard case .review(_, let reason) = action else { return nil }
        return reason.rawValue
    }
    var cafeReference: String? {
        switch action {
        case .opinionRead(let request): "Request #\(request)"
        case .replied(let read): "Read #\(read)"
        case .readback: "Executed by Your Mac"
        default: nil
        }
    }
}

extension CafeVisit {
    /// Only the selected detail may replay this history. Ask the authority again
    /// and compare all three original references with the visible page.
    func discussion(for event: Event) -> Index.Discussion? {
        guard showing, active, live, detail, !inRoomReview, !checking,
              selection == event, let page, !page.offline, page.key == event.key,
              let source, let access = authorized(), self.source === source,
              let record = source.index.discussion(containing: event, current: access.current),
              record.events.allSatisfy(page.events.contains) else { return nil }
        return record
    }

    // A delayed action from a former detail may not change a newer selection.
    func showDiscussionEvent(_ next: Event, from event: Event) {
        guard selection == event, detail, event != next else { return }
        refresh()
        guard discussion(for: event)?.events.contains(next) == true else { return }
        select(next, detail: true)
    }
}

extension CottageEvidenceIndex.Discussion {
    /// CacheWorkView accepts only canonical YYYY-MM-DDTHH:MM:SSZ timestamps.
    /// Do not fold two dates into one when a review crosses midnight.
    var sharedUTCDate: String? {
        let day = request.measuredAt.prefix(10)
        return events.allSatisfy { $0.measuredAt.prefix(10) == day } ? String(day) : nil
    }
}
