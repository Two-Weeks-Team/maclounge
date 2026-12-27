import Foundation

/// A single free-space read gap. IDs are random proposal and decision IDs only.
/// Both peers use the host-supplied common clock for expiry.
public struct ReadGapCard: Codable, Equatable, Sendable {
    public let id: UUID
    public let revision: UInt64
    public let failures: Int
    public let expires: TimeInterval
    public let phase: ReadGapConsent.Phase
    public let answer, revocation: UUID?
    public let active: Bool
    /// Consecutive failed reads in a new, currently verified episode after acceptance.
    /// The original suggestion's failure count never changes.
    public let detectedFailures: Int?
    fileprivate var bell: Bool
    /// The originating poll's measurement time in Unix seconds. An unstamped
    /// legacy card is never evidence of the current state.
    public private(set) var measuredAt: TimeInterval?
    private(set) var sequence: UInt64?

    func stamped(sequence: UInt64, measuredAt: TimeInterval) -> Self {
        var value = self
        value.sequence = sequence
        value.measuredAt = measuredAt
        return value
    }

    fileprivate func sameOffer(as other: Self) -> Bool {
        id == other.id && revision == other.revision && failures == other.failures && expires == other.expires
    }

    /// Use the same gate for rendering, choosing and returning a decision.
    public func valid(at now: TimeInterval) -> Bool {
        guard let sequence, sequence > 0, let measuredAt, measuredAt.isFinite, measuredAt >= 0,
              now.isFinite, (0...StorageLimits.longestSampleGap).contains(now - measuredAt),
              revision == 1, failures >= 3, expires.isFinite, expires >= 0,
              !active || phase == .accepted, !bell || phase == .pending else { return false }
        if let detectedFailures, !active || detectedFailures < 3 { return false }
        switch phase {
        case .pending: return now < expires && expires - now <= 900 && answer == nil && revocation == nil
        case .accepted, .rejected: return answer != nil && revocation == nil
        case .revoked: return answer != nil && revocation != nil && revocation != answer
        case .withdrawn, .blocked: return revocation == nil
        }
    }
}

extension ReadGapConsent.View {
    public var card: ReadGapCard { card(currentCount: detection?.samples.count) }

    func card(currentCount: Int?) -> ReadGapCard {
        ReadGapCard(id: proposal.id, revision: proposal.revision, failures: proposal.finding.samples.count,
                    expires: proposal.expires, phase: phase, answer: answer, revocation: revocation,
                    active: active, detectedFailures: detection == nil ? nil : currentCount, bell: bell == .bell)
    }
}

public struct ReadGapAnswer: Codable, Equatable, Sendable {
    public let id, proposal: UUID
    public let revision: UInt64
    public let choice: ReadGapConsent.Choice
    public let explicit: Bool
    /// Revocation names the saved acceptance, never a pending offer.
    public let revoking: UUID?

    fileprivate func saved(in card: ReadGapCard) -> Bool {
        guard proposal == card.id, revision == card.revision else { return false }
        switch choice {
        case .accept, .reject:
            return revoking == nil && id == card.answer && card.phase == (choice == .accept ? .accepted : .rejected)
        case .revoke:
            return card.phase == .revoked && revoking == card.answer && id == card.revocation
        }
    }

    fileprivate func matches(_ card: ReadGapCard) -> Bool {
        guard explicit, proposal == card.id, revision == card.revision else { return false }
        switch choice {
        case .accept, .reject: return revoking == nil && card.phase == .pending
        case .revoke: return card.phase == .accepted && revoking == card.answer && id != card.answer
        }
    }
}

extension ReadGapAnswer {
    private struct Field: CodingKey {
        let stringValue: String
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { return nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Only the one named suggestion can be decided. Drop expanded or mixed choices.
        let fields = try decoder.container(keyedBy: Field.self)
        guard c.allKeys.count == fields.allKeys.count else { throw CocoaError(.coderInvalidValue) }
        id = try c.decode(UUID.self, forKey: .id)
        proposal = try c.decode(UUID.self, forKey: .proposal)
        revision = try c.decode(UInt64.self, forKey: .revision)
        choice = try c.decode(ReadGapConsent.Choice.self, forKey: .choice)
        explicit = try c.decode(Bool.self, forKey: .explicit)
        revoking = try c.decodeIfPresent(UUID.self, forKey: .revoking)
        guard explicit, revision > 0, id != proposal, id != revoking,
              (choice == .revoke) == (revoking != nil) else { throw CocoaError(.coderInvalidValue) }
    }
}

extension ReadGapConsent {
    /// After authenticating the status and applying sharing changes. Resolve the
    /// opaque reference locally. The commit checks the full offer and live scope again.
    public func receive(_ status: PhoneStatus, from sender: Phone?, sharing: PhoneSharing,
                        current: () -> Context) throws -> SharingReceipt? {
        guard let sender, sharing.sends, status.sharingAnswer == nil, let reply = status.readGapAnswer, reply.explicit,
              let stored = try update(.check, current: current),
              stored.proposal.phone == sender, stored.proposal.id == reply.proposal,
              stored.proposal.revision == reply.revision else { return nil }
        let card = stored.card
        if reply.saved(in: card) { return SharingReceipt(id: reply.id, saved: true) }
        guard reply.matches(card) else { return nil }
        let event = Event.answer(stored.proposal, reply.choice, id: reply.id, explicit: reply.explicit, sender: sender)
        let result: View?
        do { result = try update(event, current: current) }
        catch { return SharingReceipt(id: reply.id, saved: false) }
        guard let result, reply.saved(in: result.card) else { return nil }
        return SharingReceipt(id: reply.id, saved: true)
    }
}

/// One foreground receiver for the authenticated registration. Recreate on
/// replacement or restart. Pending choices never survive an interruption.
public struct ReadGapPhone {
    private let registration: String
    public enum HistoryIssue: Error, Equatable, Sendable {
        case unavailable, unverified, waiting
    }
    public private(set) var historyIssue: HistoryIssue?
    private struct Position: Codable, Equatable {
        let registration: String
        let sequence: UInt64
        let measuredAt: TimeInterval

        func follows(_ previous: Position?) -> Bool {
            guard let previous else { return true }
            return registration == previous.registration && sequence > previous.sequence && measuredAt > previous.measuredAt
        }
    }
    /// Remember only a verified first read until this registration has a durable position.
    /// Never interpret a later disappearance or a different previous file as a clean start.
    private enum InitialRecord: Equatable {
        case empty
        case previous(Data)
    }
    private var initialRecord: InitialRecord?
    private let history: DurableFile?
    private var latest: Position?
    private var failedPosition: Position?
    private var firstVisiblePosition: Position?
    #if DEBUG
    private var failNextWrite = false
    /// Exercise exactly the write failure path without changing a file or its permissions.
    public mutating func failNextHistoryWriteForTesting() { failNextWrite = true }
    #endif
    private var queued: ReadGapAnswer?
    // Retain the exact submitted choice through a failed write receipt. A
    // later saved card can correct that receipt, but only for this choice.
    private var submitted: ReadGapAnswer?
    public private(set) var card: ReadGapCard?
    public private(set) var unsaved: UUID?

    /// Supply a dedicated file in the app for replay protection across a
    /// relaunch. It never restores a pending answer or an active card.
    public init(registration: String, history: DurableFile? = nil) {
        self.registration = registration
        self.history = history
    }

    private mutating func confirmStart(_ state: InitialRecord) throws {
        guard latest == nil else { throw HistoryIssue.unverified }
        if let initialRecord {
            guard initialRecord == state else { throw HistoryIssue.unverified }
        } else {
            // A failed first read cannot establish a baseline on a later retry.
            guard failedPosition == nil else { throw HistoryIssue.unverified }
            initialRecord = state
        }
    }

    private mutating func storedPosition() throws -> Position? {
        guard let history else { return nil }
        guard let bytes = try history.read() else {
            try confirmStart(.empty)
            return nil
        }
        guard let saved = try? JSONDecoder().decode(Position.self, from: bytes),
              !saved.registration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              saved.sequence > 0, saved.measuredAt.isFinite, saved.measuredAt >= 0 else {
            throw HistoryIssue.unverified
        }
        guard saved.registration == registration else {
            try confirmStart(.previous(bytes))
            return nil
        }
        guard saved == latest || saved.follows(latest) else { throw HistoryIssue.unverified }
        initialRecord = nil
        return saved
    }

    /// A user-requested read can confirm the file state, never a card, a decision or write access.
    public mutating func recheckHistory() {
        guard historyIssue != nil else { return }
        do {
            if let saved = try storedPosition() { latest = saved }
            historyIssue = .waiting
        } catch {
            historyIssue = error as? HistoryIssue ?? .unavailable
        }
    }

    private mutating func advance(to position: Position) -> Bool {
        guard position.follows(latest), position.follows(failedPosition) else { return false }
        do {
            if let history {
                if let saved = try storedPosition() {
                    // Another newer durable position invalidates any tap on the previous display.
                    if latest != nil, saved != latest { interrupt() }
                    latest = saved
                    guard position.follows(saved) else { return false }
                }
                #if DEBUG
                if failNextWrite {
                    failNextWrite = false
                    throw CocoaError(.fileWriteUnknown)
                }
                #endif
                try history.write(JSONEncoder().encode(position), permissions: 0o600)
            }
            latest = position
            initialRecord = nil
            failedPosition = nil
            historyIssue = nil
            return true
        } catch {
            failedPosition = position
            historyIssue = error as? HistoryIssue ?? .unavailable
            interrupt()
            return false
        }
    }

    public mutating func interrupt() {
        card = nil
        firstVisiblePosition = nil
        queued = nil
        submitted = nil
        unsaved = nil
    }

    private func consistent(_ next: ReadGapCard, with previous: ReadGapCard) -> Bool {
        guard previous.sameOffer(as: next) else { return false }
        if previous.phase == next.phase {
            return previous.answer == next.answer && previous.revocation == next.revocation
        }
        switch (previous.phase, next.phase) {
        case (.pending, .accepted), (.pending, .rejected):
            return submitted?.saved(in: next) == true
        case (.pending, .withdrawn), (.pending, .blocked):
            return true
        case (.accepted, .revoked):
            return previous.answer == next.answer && (submitted?.saved(in: next) ?? true)
        case (.accepted, .blocked):
            return previous.answer == next.answer
        default:
            return false
        }
    }

    /// Convenience for receivers that can present immediately. The iPhone waits for a visible slot.
    @discardableResult
    public mutating func receive(_ poll: MacPoll, registration: String, now: TimeInterval,
                                 markNew: (UUID) -> Bool) -> CatSignal? {
        let first = card == nil
        guard receive(poll, registration: registration, now: now), first, let card else { return nil }
        return announce(card, registration: registration, now: now, markNew: markNew)
    }

    /// Call only when this exact current proposal can be seen. Quiet updates and explicit opening
    /// from Settings share the same registration-scoped record. Nothing here can queue an answer.
    public func announce(_ shown: ReadGapCard, registration: String, now: TimeInterval,
                         markNew: (UUID) -> Bool) -> CatSignal? {
        guard registration == self.registration, historyIssue == nil, queued == nil,
              shown == card, shown.phase == .pending, shown.valid(at: now) else { return nil }
        return markNew(shown.id) ? .bell : nil
    }

    /// Receiving an authenticated position alone never consumes the first announcement.
    @discardableResult
    public mutating func receive(_ poll: MacPoll, registration: String, now: TimeInterval) -> Bool {
        guard !registration.isEmpty, registration == self.registration, poll.phoneSharing == .receive,
              var next = poll.readGap else {
            interrupt()
            return false
        }
        guard next.valid(at: now), let sequence = next.sequence, let measuredAt = next.measuredAt else {
            // A provably older packet cannot erase a fresh display. Missing
            // provenance or a clock conflict in a new packet suspends input.
            if let latest, let number = next.sequence, number > 0, number <= latest.sequence,
               let time = next.measuredAt, time >= 0, time <= latest.measuredAt,
               card?.valid(at: now) == true { return false }
            interrupt()
            return false
        }
        // A first authenticated state after relaunch may already be saved.
        // While an offer is visible a conflicting update cannot consume its reply.
        if let card, !consistent(next, with: card) { return false }
        let position = Position(registration: registration, sequence: sequence, measuredAt: measuredAt)
        guard advance(to: position) else { return false }
        if let queued {
            if queued.saved(in: next) {
                self.queued = nil
            } else if let receipt = poll.readGapReceipt, receipt.id == queued.id, !receipt.saved {
                unsaved = receipt.id
                self.queued = nil
            } else if !queued.matches(next) {
                self.queued = nil
            }
        }
        if let submitted, !submitted.matches(next) { self.submitted = nil }
        if unsaved == next.answer || unsaved == next.revocation { unsaved = nil }
        if card == nil { firstVisiblePosition = position }
        next.bell = false
        card = next
        return true
    }

    /// Closing the card makes no choice. Only a tap on the current question queues an answer.
    public mutating func choose(_ choice: ReadGapConsent.Choice?, for shown: ReadGapCard, now: TimeInterval) -> Bool {
        guard let choice, queued == nil, let card, card.valid(at: now), shown.valid(at: now),
              let firstVisiblePosition, let sequence = shown.sequence, let stamp = shown.measuredAt,
              sequence >= firstVisiblePosition.sequence, stamp >= firstVisiblePosition.measuredAt else { return false }
        let sameQuestion = shown.phase == .pending && card.phase == .pending && card.sameOffer(as: shown)
        // A changing live count cannot prevent revocation of the exact same saved acceptance.
        let sameAcceptance = choice == .revoke && shown.phase == .accepted && card.phase == .accepted &&
            card.sameOffer(as: shown) && shown.answer == card.answer
        guard sameQuestion || sameAcceptance else { return false }
        let answer = ReadGapAnswer(id: UUID(), proposal: card.id, revision: card.revision, choice: choice,
                                   explicit: true, revoking: choice == .revoke ? card.answer : nil)
        guard answer.matches(card) else { return false }
        queued = answer
        submitted = answer
        unsaved = nil
        return true
    }

    public mutating func outbound(registration: String, now: TimeInterval) -> ReadGapAnswer? {
        guard self.registration == registration, let card, card.valid(at: now) else {
            interrupt()
            return nil
        }
        return queued
    }
}
