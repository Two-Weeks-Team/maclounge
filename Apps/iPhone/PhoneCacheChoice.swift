import Foundation
import MacLoungeKit

/// The iPhone never stores a replayable second answer. A tap is valid only until the next authenticated poll.
struct PhoneCacheChoice: Equatable {
    struct Prompt: Equatable, Identifiable {
        var id: UUID { key.decision }
        fileprivate let registration: String
        let key: CacheSecondKey
        let name: String
        let count: Int

        var subject: String { "Folder \(key.index + 1) of \(count) · \(name)" }
        var warning: String {
            "Your Mac will permanently delete this folder and everything inside it from the Trash. You won’t be able to put it back. No other folder will be deleted."
        }
    }

    private struct Selection: Equatable {
        let prompt: Prompt
        let choice: CacheSecondReply.Choice
    }

    /// A first answer or a Put Back this iPhone could not save. It was not sent and is not kept to send later: only a
    /// new tap on what is still open saves it again.
    enum Unsaved: Equatable {
        case answer(offer: UUID, target: String, revision: Int)
        case putBack(offer: UUID)
    }

    let registration: String?
    var cache: CacheDecision
    private(set) var unsaved: Unsaved?
    private var needsCheckpoint = false
    private var mayQuery = false
    private var selected: Selection?
    private(set) var notSent = false
    var waiting: Bool { selected != nil }

    init(registration: String? = nil, restoring saved: CacheDecision.Saved = .init()) {
        self.registration = registration
        cache = CacheDecision(restoring: saved)
    }

    private func current(now: TimeInterval) -> Prompt? {
        guard let registration, !registration.isEmpty, let key = cache.secondQuestion(now: now), let rows = cache.returned?.folders,
              let original = cache.outcome?.folders, original.count == rows.count,
              original[key.index].state == .moved, original[key.index].name == rows[key.index].name,
              !rows[key.index].name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Prompt(registration: registration, key: key, name: rows[key.index].name, count: rows.count)
    }

    func question(now: TimeInterval) -> Prompt? {
        waiting ? nil : current(now: now)
    }

    /// The user's answer to the offer as opened. It is kept, and so sent, only once it is saved: a choice that could not
    /// be saved would be sent once and then forgotten by a relaunch, so its result could not be found again.
    mutating func answer(_ offer: CacheOffer, approve: Bool, now: TimeInterval,
                         persist: (CacheDecision.Saved) -> Bool) -> Bool {
        var next = cache
        guard next.choose(offer, approve: approve, now: now) != nil else { return false }
        guard persist(next.saved) else {
            unsaved = .answer(offer: offer.id, target: offer.target, revision: offer.revision)
            return false
        }
        cache = next
        unsaved = nil
        return true
    }

    /// Asks the Mac to put one moved folder back. Like an answer, it is sent only once it is saved.
    mutating func putBack(_ index: Int, persist: (CacheDecision.Saved) -> Bool) -> Bool {
        var next = cache
        guard next.putBack(index), let offer = next.returning?.offer else { return false }
        guard persist(next.saved) else {
            unsaved = .putBack(offer: offer)
            return false
        }
        cache = next
        unsaved = nil
        return true
    }

    /// Whether the last tap on this offer could not be saved, so nothing was sent for it.
    func answerUnsaved(_ offer: CacheOffer) -> Bool {
        unsaved == .answer(offer: offer.id, target: offer.target, revision: offer.revision)
    }

    /// Whether the last Put Back on this result could not be saved, so nothing was sent for it.
    func putBackUnsaved(_ outcome: CacheOutcome) -> Bool { unsaved == .putBack(offer: outcome.offer) }

    mutating func select(_ prompt: Prompt, choice: CacheSecondReply.Choice, now: TimeInterval) {
        guard choice != .status, question(now: now) == prompt else { return }
        selected = Selection(prompt: prompt, choice: choice)
    }

    mutating func interrupt() {
        selected = nil
        cache.dismissSecond()
    }

    mutating func receive(_ poll: MacPoll, now: TimeInterval, continuous: Bool) {
        mayQuery = poll.phoneSharing?.sends == true && poll.cacheShared == true
        if !continuous { interrupt() }
        // Keep the display order from the original receipt. A result must never label another row.
        var outcome = poll.cacheOutcome
        var view = !mayQuery && cache.secondResult != nil ? nil : poll.cacheReturn
        if let original = cache.outcome, original.state == .moved, let names = original.folders?.map(\.name) {
            if outcome?.offer == original.offer, outcome?.folders?.map(\.name) != names {
                outcome = nil
                view = nil
            }
            if let update = view, update.offer == original.offer, let rows = update.folders,
               rows.map(\.name) != names {
                view = nil
            }
        }
        cache.receive(offer: poll.cacheOffer, outcome: outcome, now: now, shared: poll.cacheShared, returned: view)
        // The notice belongs to what the user tapped. It ends with that offer or that result, and says nothing about
        // anything newer.
        switch unsaved {
        case .answer(let id, let target, let revision)?
            where cache.answer != nil || cache.offer.map({ $0.id != id || $0.target != target || $0.revision != revision }) ?? true:
            unsaved = nil
        case .putBack(let offer)? where cache.outcome?.offer != offer: unsaved = nil
        default: break
        }
        if !continuous || !mayQuery
            || (waiting && selected?.prompt != current(now: now)) {
            interrupt()
        }
        if cache.secondResult?.state != .unknown {
            notSent = false
            needsCheckpoint = false
        }
    }

    /// Called immediately before constructing PhoneStatus. The saved form contains the lookup key only.
    mutating func outbound(registration tag: String, now: () -> TimeInterval,
                           persist: (CacheDecision.Saved) -> Bool) -> CacheReturnRequest? {
        guard tag == registration, !tag.isEmpty else { interrupt(); return nil }
        guard let selected else {
            if cache.secondResult?.state == .unknown {
                // Recovery may retry storage of a lookup, never storage or transmission of an answer.
                if needsCheckpoint { needsCheckpoint = !persist(cache.saved) }
                guard mayQuery, cache.returnRequest?.second?.choice == .status else { return nil }
            }
            return cache.returnRequest
        }
        self.selected = nil
        let instant = now()
        var next = cache
        guard selected.prompt == current(now: instant),
              next.chooseSecond(selected.prompt.key, choice: selected.choice, now: instant),
              let request = next.takeReturnRequest(now: instant), request.second?.choice == selected.choice else {
            interrupt()
            return cache.returnRequest
        }
        // Even a failed or slow write consumes this tap. Never retry the decision.
        needsCheckpoint = !persist(next.saved)
        notSent = needsCheckpoint || selected.prompt != current(now: now())
        cache = next
        return notSent ? cache.returnRequest : request
    }

    func resultLine(for index: Int) -> String? {
        guard let result = cache.secondResult, result.key.offer == cache.outcome?.offer,
              result.key.index == index else { return nil }
        switch result.state {
        case .unknown:
            return notSent ? "The decision couldn’t be saved in time. No decision was sent. Checking the result only."
                : "Permanent deletion unconfirmed. Checking the result only."
        case .cancelled: return "Permanent deletion declined."
        case .expired: return "The decision expired. Nothing was deleted."
        case .blocked: return "Your Mac blocked permanent deletion."
        case .completed:
            let change = result.deltaBytes.map { ($0 > 0 ? "+" : "") + String($0) + " bytes" } ?? "not measured"
            return "Permanently deleted. Measured change in free space on that volume: " + change + "."
        }
    }
}
