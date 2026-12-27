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

    fileprivate func sameOffer(as other: Self) -> Bool {
        id == other.id && revision == other.revision && failures == other.failures && expires == other.expires
    }

    fileprivate func valid(at now: TimeInterval) -> Bool {
        guard revision == 1, failures >= 3, expires.isFinite, now.isFinite, now >= 0,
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
    private var queued: ReadGapAnswer?
    public private(set) var card: ReadGapCard?
    public private(set) var unsaved: UUID?

    public init(registration: String) { self.registration = registration }

    public mutating func interrupt() {
        card = nil
        queued = nil
        unsaved = nil
    }

    /// markNew returns true only for a newly persisted ID in this registration.
    @discardableResult
    public mutating func receive(_ poll: MacPoll, registration: String, now: TimeInterval,
                                 markNew: (UUID) -> Bool) -> CatSignal? {
        guard !registration.isEmpty, registration == self.registration, poll.phoneSharing == .receive,
              var next = poll.readGap, next.valid(at: now) else {
            interrupt()
            return nil
        }
        if let card {
            guard card.sameOffer(as: next) else { interrupt(); return nil }
            // One immutable offer per registration. A late poll cannot reopen a choice.
            if card.phase != next.phase && card.phase != .pending &&
                !(card.phase == .accepted && (next.phase == .revoked || next.phase == .blocked)
                  && card.answer == next.answer) {
                return nil
            }
        }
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
        if unsaved == next.answer || unsaved == next.revocation { unsaved = nil }
        let announce = card == nil && next.bell
        // The bell is an edge, not part of the question that stays on screen.
        next.bell = false
        card = next
        return announce && markNew(next.id) ? .bell : nil
    }

    /// Closing the card makes no choice. Only a tap on the current question queues an answer.
    public mutating func choose(_ choice: ReadGapConsent.Choice?, for shown: ReadGapCard, now: TimeInterval) -> Bool {
        guard let choice, queued == nil, let card, card.valid(at: now) else { return false }
        // A changing live count cannot prevent revocation of the exact same saved acceptance.
        let sameAcceptance = choice == .revoke && shown.phase == .accepted && card.phase == .accepted &&
            card.sameOffer(as: shown) && shown.answer == card.answer
        guard card == shown || sameAcceptance else { return false }
        let answer = ReadGapAnswer(id: UUID(), proposal: card.id, revision: card.revision, choice: choice,
                                   explicit: true, revoking: choice == .revoke ? card.answer : nil)
        guard answer.matches(card) else { return false }
        queued = answer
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
