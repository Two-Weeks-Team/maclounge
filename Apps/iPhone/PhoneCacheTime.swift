import Foundation
import MacLoungeKit

/// One optional, in-memory observation of the first C4 answer. The paired owner must authenticate
/// each input for this purpose and serialize changes with revocation. Neither a poll nor a stored
/// CacheDecision establishes visibility, a measurement grant, a timer, or a Mac receipt.
@MainActor
final class PhoneCacheTime {
    struct Scope: Equatable {
        var device, registration, phone, tag, grant, role, purpose: String
        var selection: Int
        // One verified phone uptime epoch. Its UTC origin is supplied, never estimated from arrival.
        var timer: String
        var originMS: Int64
    }

    struct Card: Equatable {
        var scope: Scope
        var offer: UUID
        var target, proposal, id, generation, digest, edition: String
    }

    struct Point: Equatable {
        var timer: String
        var utcMS, uptimeMS, seq: Int64
    }

    /// Fresh verified local facts, never decoded from an incoming card. Lacking any one, omit the input.
    struct Access: Equatable {
        var card: Card
        var point: Point
        var shared: PhoneSharing?
        var cacheShared: Bool?
        var mayDecide, mayMeasure, mayRetain, active: Bool
        // UTC milliseconds. Both end points are exclusive.
        var authorizedFrom, authorizedUntil, retainedUntil: Int64
    }

    /// A lookup of the actual original choice and committed record by the trusted service.
    /// A CacheOutcome alone does not identify the phone, generation, digest or original decision.
    struct Confirmation: Equatable {
        enum Result { case kept, accepted, expired, cancelled, unknown }
        var card: Card
        var source: String
        var asOfUTC: Int64  // verified lookup cutoff, never the user's decision time
        var original: CacheAnswer
        var result: Result
    }

    /// Local input only. Missing display evidence omits duration while preserving a proven direct choice.
    /// Repeated reads return the same identity and original sequence numbers.
    struct Observation: Equatable {
        let card: Card
        let source: String
        let first: Point?
        let saved: Point
        let rejected: Bool
        var elapsedMS: Int64? { first.map { saved.uptimeMS - $0.uptimeMS } }
    }

    private var access: Access?
    private var first: Point?
    private var displayToken: Int?
    private var interrupted = false
    private var needsVisibleFrame = false
    private var saved: Point?
    private var rejected: Bool?
    private var source: String?

    init?(current: Access?) {
        guard let current, Self.valid(current) else { return nil }
        access = current
    }

    /// Call on withdrawal, replacement, expiry, cancellation or loss of the trusted provider.
    /// A new grant or timer cannot revive this instance.
    func invalidate() {
        access = nil
        first = nil
        displayToken = nil
        saved = nil
        rejected = nil
        source = nil
    }

    /// End an unanswered sheet. Its stale callbacks cannot sample a subsequent answer.
    /// The automatic close immediately after a successful save leaves the completed pair alone.
    func disappeared() {
        if saved == nil { invalidate() }
    }

    /// Only a verified foreground presentation can resume after a background interval.
    /// The direct choice can still be confirmed but the gap makes elapsed time unavailable.
    func interruptedDisplay() {
        guard saved == nil else { return }
        interrupted = true
        needsVisibleFrame = true
        first = nil
        displayToken = nil
    }

    private static func alias(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { byte in
            (33...126).contains(byte) && byte != 47 && byte != 92 && byte != 64
        }
    }

    private static func valid(_ a: Access) -> Bool {
        let c = a.card, s = c.scope, p = a.point
        guard a.active, a.shared?.sends == true, a.cacheShared == true,
              a.mayDecide, a.mayMeasure, a.mayRetain, s.selection >= 0,
              [s.device, s.registration, s.phone, s.tag, s.grant, s.role, s.purpose, s.timer,
               c.proposal, c.id, c.generation, c.digest, c.edition].allSatisfy(alias),
              let digest = Data(base64Encoded: c.target), digest.count == 32, digest.base64EncodedString() == c.target,
              p.timer == s.timer, p.seq > 0, p.seq < Int64.max,
              s.originMS >= 0, p.utcMS >= s.originMS, p.utcMS - s.originMS == p.uptimeMS,
              a.authorizedFrom >= 0, a.authorizedFrom <= p.utcMS,
              p.utcMS < a.authorizedUntil, p.utcMS < a.retainedUntil else { return false }
        return true
    }

    /// Recheck even when no display changes. Do not feed this method an older completed poll.
    @discardableResult
    func refresh(_ current: Access?) -> Bool {
        guard let old = access, let current, Self.valid(current), current.card == old.card,
              current.authorizedFrom == old.authorizedFrom,
              current.authorizedUntil <= old.authorizedUntil, current.retainedUntil <= old.retainedUntil,
              current.point.utcMS >= old.point.utcMS,
              current.point.seq > old.point.seq || current.point == old.point else {
            invalidate()
            return false
        }
        access = current
        return true
    }

    private func open(_ offer: CacheOffer, on phone: PhoneCacheChoice, current: Access?) -> Point? {
        guard refresh(current), let a = access else { return nil }
        let p = a.point
        guard !phone.waiting, phone.registration == a.card.scope.tag,
              offer.id == a.card.offer, offer.target == a.card.target, offer.revision == a.card.scope.selection,
              let latest = phone.cache.offer, latest.allocated == offer.allocated, offer.allocated >= 0,
              !offer.project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              latest.project.utf8.elementsEqual(offer.project.utf8), latest.kind.utf8.elementsEqual(offer.kind.utf8),
              latest.expires == offer.expires, latest.secondsLeft.isFinite, latest.secondsLeft > 0,
              offer.expires.timeIntervalSince1970.isFinite, Double(p.utcMS) / 1_000 < offer.expires.timeIntervalSince1970,
              phone.cache.canAnswer(offer, now: Double(p.uptimeMS) / 1_000) else {
            invalidate()
            return nil
        }
        // Additional in-process change detection only. Never keep the project or kind,
        // and never use this transient value in place of the authenticated target.
        var surface = Hasher()
        surface.combine(Data(offer.project.utf8))
        surface.combine(Data(offer.kind.utf8))
        surface.combine(offer.allocated)
        surface.combine(offer.expires)
        let token = surface.finalize()
        if let displayToken, token != displayToken {
            invalidate()
            return nil
        }
        if !interrupted { displayToken = token }
        return p
    }

    /// Called only from the foreground decision sheet, when both original values are actually visible.
    /// These display inputs are compared synchronously and never retained.
    func displayed(_ offer: CacheOffer, on phone: PhoneCacheChoice, folder: String?, bytes: Int64?, current: Access?) {
        guard saved == nil, let p = open(offer, on: phone, current: current),
              let folder, let bytes else { return }
        guard folder.utf8.elementsEqual(offer.project.utf8), bytes == offer.allocated else {
            disappeared()
            return
        }
        needsVisibleFrame = false
        if !interrupted, first == nil { first = p }
    }

    fileprivate func didSave(_ offer: CacheOffer, before: PhoneCacheChoice, tap: TimeInterval,
                             answer: CacheAnswer?, observed: () -> Access?) {
        guard saved == nil, let prior = access?.point else { return }
        guard !needsVisibleFrame, let p = open(offer, on: before, current: observed()),
              p.seq > prior.seq, tap.isFinite,
              let tappedMS = Int64(exactly: (tap * 1_000).rounded(.down)),
              prior.uptimeMS <= tappedMS, tappedMS <= p.uptimeMS,
              let answer, answer.offer == offer.id, answer.target == offer.target,
              answer.revision == offer.revision else {
            invalidate()
            return
        }
        saved = p
        displayToken = nil
        rejected = !answer.approve
    }

    /// Query only an already completed week. Confirmations are independently current facts about
    /// this exact source. Recheck again after reading, even on retry. Never use receipt time as tap time.
    func read(fromUTC: Int64, asOfUTC: Int64, current: () -> Access?,
              confirm: () -> Confirmation?) -> Observation? {
        guard access != nil, let saved, let rejected, refresh(current()), let live = access,
              fromUTC >= 0, fromUTC <= Int64.max - 604_800, asOfUTC >= fromUTC + 604_800,
              asOfUTC <= live.point.utcMS / 1_000,
              (fromUTC..<(fromUTC + 604_800)).contains(saved.utcMS / 1_000) else { return nil }
        func verified() -> Confirmation? {
            let value = confirm()
            guard refresh(current()), let value, value.card == live.card,
                  value.asOfUTC == asOfUTC, Self.alias(value.source),
                  value.original.offer == live.card.offer, value.original.target == live.card.target,
                  value.original.revision == live.card.scope.selection, value.original.approve != rejected,
                  source == nil || source == value.source else { return nil }
            if value.result == .cancelled || value.result == .expired {
                invalidate()
                return nil
            }
            return value.result == (rejected ? .kept : .accepted) ? value : nil
        }
        guard let proof = verified(), verified() == proof else { return nil }
        source = proof.source
        return Observation(card: live.card, source: proof.source, first: first, saved: saved, rejected: rejected)
    }
}

extension PhoneCacheChoice {
    /// Only the original first-answer operation may commit a choice. Observing it is optional and
    /// never changes its return value, recovery state, number of writes or outgoing answer.
    @MainActor
    mutating func answer(_ offer: CacheOffer, approve: Bool, now: TimeInterval, timing: PhoneCacheTime?,
                         observed: () -> PhoneCacheTime.Access?, persist: (CacheDecision.Saved) -> Bool) -> Bool {
        let before = self
        let committed = answer(offer, approve: approve, now: now, persist: persist)
        if committed {
            timing?.didSave(offer, before: before, tap: now, answer: cache.answer, observed: observed)
        }
        return committed
    }
}
