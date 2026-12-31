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

    // A sheet stays tied to the settings it opened under, even if the same offer reappears.
    struct Review: Identifiable, Equatable {
        let offer: CacheOffer
        let session: UUID
        var id: UUID { offer.id }
    }

    private(set) var session = UUID()

    /// The snapshot pins the choice, but only the current poll can describe other projects.
    func currentOffer(for review: Review, now: TimeInterval) -> CacheOffer? {
        guard session == review.session, !waiting, cache.canAnswer(review.offer, now: now) else { return nil }
        return cache.offer
    }

    private struct Selection: Equatable {
        let prompt: Prompt
        let choice: CacheSecondReply.Choice
    }

    /// A first answer or a Put Back this iPhone could not save. It was not sent and is not kept to send later: only a
    /// new tap on what is still open saves it again. Each names the choice tried, so its notice says nothing else.
    enum Unsaved: Equatable {
        case answer(offer: UUID, target: String, revision: Int, approve: Bool)
        case putBack(CacheDecision.PutBackRow)
    }

    /// A Put Back as its question showed it: the folder on the Mac's look, on this registration and connection.
    struct PutBackAsk: Equatable {
        let registration: String
        let link: Int
        let row: CacheDecision.PutBackRow
    }

    /// Counts the breaks of the connection. A question asked before one is not confirmed after it.
    private var link = 0
    /// The result whose folders changed while a Put Back was being confirmed. Nothing was sent for it.
    private(set) var putBackChanged: UUID?

    let registration: String?
    var cache: CacheDecision
    private(set) var unsaved: Unsaved?
    private var needsCheckpoint = false
    private var mayQuery = false
    // The decision keeps a previous look for ordering and retries. Only a matching
    // view actually in the latest poll can describe the current folder locations.
    private(set) var folderCheck: CacheReturnView?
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
            unsaved = .answer(offer: offer.id, target: offer.target, revision: offer.revision, approve: approve)
            return false
        }
        cache = next
        unsaved = nil
        return true
    }

    /// The question for putting back one folder, on what the Mac shows now. A new question ends an earlier notice.
    mutating func askPutBack(_ index: Int) -> PutBackAsk? {
        guard let row = cache.putBackRow(index) else { return nil }
        putBackChanged = nil
        return PutBackAsk(registration: registration ?? "", link: link, row: row)
    }

    /// Asks the Mac to put back the folder the question showed. Like an answer, it is sent only once it is saved.
    /// When the registration, the connection or the Mac's look changed since the question opened, nothing is saved
    /// or sent: the user chooses again on what is shown now.
    mutating func putBack(_ ask: PutBackAsk, persist: (CacheDecision.Saved) -> Bool) -> Bool {
        guard ask.registration == (registration ?? ""), ask.link == link, cache.stillShows(ask.row) else {
            changedWhileAsked(ask)
            return false
        }
        var next = cache
        guard next.putBack(ask.row) else { return false }
        guard persist(next.saved) else {
            unsaved = .putBack(ask.row)
            return false
        }
        cache = next
        unsaved = nil
        putBackChanged = nil
        return true
    }

    /// The question could not be confirmed as asked: tell it, and send nothing.
    mutating func changedWhileAsked(_ ask: PutBackAsk) {
        // The same question confirmed twice: its choice is already saved and sent, and that is all it does.
        let row = ask.row
        if let chosen = cache.returning?.choice, cache.returning?.offer == row.offer, chosen.look == row.look,
           chosen.generation == row.generation, chosen.indices == [row.index] { return }
        if case .putBack? = unsaved { unsaved = nil }
        putBackChanged = row.offer
    }

    /// Puts back a folder by its place in the Mac's latest look, as a question asked and confirmed at once.
    mutating func putBack(_ index: Int, persist: (CacheDecision.Saved) -> Bool) -> Bool {
        guard let ask = askPutBack(index) else { return false }
        return putBack(ask, persist: persist)
    }

    /// The choice on this offer that could not be saved, so nothing was sent for it: true to move, false to keep.
    func answerUnsaved(_ offer: CacheOffer) -> Bool? {
        guard case let .answer(id, target, revision, approve)? = unsaved,
              id == offer.id, target == offer.target, revision == offer.revision else { return nil }
        return approve
    }

    /// The folder whose Put Back on this result could not be saved, while the Mac still shows it the same way.
    func putBackUnsaved(_ outcome: CacheOutcome) -> CacheOutcome.Folder? {
        guard case let .putBack(row)? = unsaved, row.offer == outcome.offer, cache.stillShows(row) else { return nil }
        return row.folder
    }

    mutating func select(_ prompt: Prompt, choice: CacheSecondReply.Choice, now: TimeInterval) {
        guard choice != .status, question(now: now) == prompt else { return }
        selected = Selection(prompt: prompt, choice: choice)
    }

    mutating func interrupt() {
        selected = nil
        cache.dismissSecond()
    }

    /// Retire the open review without losing a saved answer or its receipt.
    mutating func disconnect() {
        if cache.offer != nil { session = UUID() }
        interrupt()
    }

    /// Retire actions and open confirmations but keep the key for a later read-only lookup.
    mutating func pause(now: TimeInterval) {
        if mayQuery || cache.offer != nil || cache.returned != nil {
            session = UUID()
            link += 1
        }
        interrupt()
        mayQuery = false
        folderCheck = nil
        unsaved = nil
        cache.receive(offer: nil, outcome: nil, now: now, shared: false)
        cache.scope = nil
    }

    mutating func receive(_ poll: MacPoll, now: TimeInterval, continuous: Bool, settingsSettled: Bool = true) {
        guard settingsSettled, poll.phoneSharing?.sends == true, poll.sharingStopPending != true,
              poll.cacheShared != false else { pause(now: now); return }
        var scope: CacheDecision.Scope?
        // Only older frames omit both settings. Never downgrade a partially supplied selection.
        if poll.sharingRevision != nil || poll.projectQuestion != nil {
            guard let revision = poll.sharingRevision, let question = poll.projectQuestion,
                  poll.cacheShared == true, question.paused != true, question.unsaved != true,
                  !question.reading.isEmpty,
                  Set(question.reading).isSubset(of: question.projects.map(\.id)) else { pause(now: now); return }
            scope = .init(revision: revision, question: question)
        }
        if cache.scope != scope {
            pause(now: now)
            cache.scope = scope
        }
        // An offer that comes back after a gap needs a new review, even with the same ID.
        if let old = cache.offer, !continuous || (mayQuery && poll.cacheShared != true)
            || poll.storage?.withheld == true || old.id != poll.cacheOffer?.id
            || old.target != poll.cacheOffer?.target || old.revision != poll.cacheOffer?.revision {
            session = UUID()
        }
        mayQuery = poll.cacheShared == true
        if !continuous {
            interrupt()
            link += 1
        }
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
        folderCheck = mayQuery && view == cache.returned && view?.offer == cache.outcome?.offer ? view : nil
        // The notice belongs to what the user tapped. It ends with that offer or that result, and says nothing about
        // anything newer.
        switch unsaved {
        case .answer(let id, let target, let revision, _)?
            where cache.answer != nil || cache.offer.map({ $0.id != id || $0.target != target || $0.revision != revision }) ?? true:
            unsaved = nil
        case .putBack(let row)? where !cache.stillShows(row): unsaved = nil
        default: break
        }
        if let changed = putBackChanged, cache.outcome?.offer != changed { putBackChanged = nil }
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
        guard mayQuery, tag == registration, !tag.isEmpty else { interrupt(); return nil }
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
