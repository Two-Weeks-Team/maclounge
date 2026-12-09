import CryptoKit
import Foundation

/// Ties saved visit state to one registration, so a new or removed registration never inherits it.
public enum VisitRegistration {
    /// A short one-way tag of the registration key. It is not the key and cannot unlock anything.
    public static func tag(for key: Data) -> String {
        SHA256.hash(data: key).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// A visit the phone must still settle with the Mac, saved so it survives the app being closed.
public struct SavedPhoneVisit: Codable, Equatable, Sendable {
    public let registration: String
    public let id: UUID

    public init(registration: String, id: UUID) {
        self.registration = registration
        self.id = id
    }
}

public enum VisitTiming {
    /// The phone offers a visit to the Mac for at most this long after the cushion is empty.
    public static let offer: TimeInterval = 8
    /// The Mac removes a visit no later than this after showing it.
    public static let longestShow: TimeInterval = 12
    /// Covers an offer still in flight after the phone sends it. Phone connections close after 4 seconds.
    public static let transit: TimeInterval = 6
    /// The Mac removes a visit when no authenticated reply has arrived for this long.
    public static let silence: TimeInterval = 5
}

/// The phone side of one visit. The phone owns the cat until the Mac acknowledges it,
/// and owns it again only after the Mac confirms that nothing is showing or the Mac's own limits prove it.
public struct PhoneVisit: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        /// The cat rests on the cushion.
        case home
        /// The cat walks out. Nothing has been offered to the Mac yet.
        case leaving
        /// The cushion is empty and the visit is offered to, or showing on, the Mac.
        case away
        /// The phone asks the Mac to end the visit.
        case recalling
        /// Nothing is showing on the Mac and the cat walks back to the cushion.
        case coming
    }

    public enum Outcome: Equatable, Sendable {
        case visited, cancelled, declined, unanswered, unconfirmed
    }

    public private(set) var stage: Stage = .home
    public private(set) var id: UUID?
    public private(set) var acknowledged = false
    public private(set) var outcome: Outcome?
    public private(set) var stageStartedAt: TimeInterval = 0
    private var stageEndsAt: TimeInterval = 0
    private var offeredUntil: TimeInterval = 0
    private var lastOfferAt: TimeInterval?
    private var homecoming: TimeInterval = 0
    private var cancelled = false

    public init() {}

    /// Restores a visit that was away when the app last stopped. The earlier offers all
    /// happened before `now`, so `now` is a safe late bound for them.
    public init(restoring id: UUID, now: TimeInterval, homecoming: TimeInterval) {
        self.id = id
        self.homecoming = homecoming
        lastOfferAt = now
        enter(.recalling, now: now)
    }

    /// The cat is away from the cushion and the visit must survive an app restart.
    public var awayFromCushion: Bool { stage == .away || stage == .recalling }

    @discardableResult
    public mutating func invite(now: TimeInterval, departure: TimeInterval, homecoming: TimeInterval) -> UUID? {
        guard stage == .home else { return nil }
        let visit = UUID()
        id = visit
        acknowledged = false
        cancelled = false
        outcome = nil
        lastOfferAt = nil
        self.homecoming = homecoming
        enter(.leaving, now: now)
        stageEndsAt = now + departure
        return visit
    }

    /// Calls the cat home before the Mac ends the visit.
    public mutating func recall(now: TimeInterval) {
        switch stage {
        case .leaving:
            cancelled = true
            come(now: now)
        case .away:
            cancelled = true
            enter(.recalling, now: now)
            settleIfNeverOffered(now: now)
        default:
            break
        }
    }

    public mutating func tick(now: TimeInterval) {
        switch stage {
        case .leaving:
            guard now >= stageEndsAt else { return }
            enter(.away, now: now)
            offeredUntil = now + VisitTiming.offer
        case .away, .recalling:
            if stage == .away, !acknowledged {
                guard now >= offeredUntil else { return }
                enter(.recalling, now: now)
                settleIfNeverOffered(now: now)
                return
            }
            // Every offer reached the Mac within `transit`, and the Mac ends a visit within `longestShow`.
            if let lastOfferAt, now >= lastOfferAt + VisitTiming.longestShow + VisitTiming.transit {
                outcome = .unconfirmed
                come(now: now)
            }
        case .coming:
            guard now >= stageEndsAt else { return }
            enter(.home, now: now)
            id = nil
        case .home:
            break
        }
    }

    /// The visit field for the next authenticated reply to the Mac.
    public mutating func outbound(now: TimeInterval) -> VisitSignal? {
        guard let id else { return nil }
        switch stage {
        case .away where acknowledged:
            return VisitSignal(id: id, phase: .stay)
        case .away where now < offeredUntil:
            lastOfferAt = now
            return VisitSignal(id: id, phase: .arrive)
        case .away, .recalling:
            return VisitSignal(id: id, phase: .recall)
        case .home, .leaving, .coming:
            return nil
        }
    }

    /// Handles the visit field of an authenticated poll.
    /// - Parameter exchangeOpenedAt: when the phone accepted the connection that carried the poll.
    public mutating func receive(_ signal: VisitSignal?, exchangeOpenedAt: TimeInterval, now: TimeInterval) {
        guard let id, stage == .away || stage == .recalling else { return }
        guard let signal, signal.id == id else {
            // The Mac answers every offer it accepts in its next poll and sends each poll only after
            // handling the previous reply. A poll on a connection opened after the last offer that
            // still says nothing about this visit proves that no offer was accepted.
            if stage == .recalling, lastOfferAt.map({ exchangeOpenedAt > $0 }) ?? true {
                outcome = cancelled ? .cancelled : acknowledged ? .visited : .unanswered
                come(now: now)
            }
            return
        }
        switch signal.phase {
        case .arrived:
            if stage == .away { acknowledged = true }
        case .returned:
            // The Mac showed the cat, even if its acknowledgement was lost on the way.
            outcome = cancelled ? .cancelled : .visited
            come(now: now)
        case .unseen:
            outcome = cancelled ? .cancelled : acknowledged ? .visited : .unanswered
            come(now: now)
        case .declined:
            outcome = .declined
            come(now: now)
        case .arrive, .stay, .recall:
            break
        }
    }

    /// The app left the foreground.
    public mutating func interrupted(now: TimeInterval) {
        switch stage {
        case .leaving, .coming:
            // Nothing was offered yet, or the Mac already confirmed it shows nothing.
            enter(.home, now: now)
            id = nil
        case .away:
            enter(.recalling, now: now)
            settleIfNeverOffered(now: now)
        case .home, .recalling:
            break
        }
    }

    private mutating func settleIfNeverOffered(now: TimeInterval) {
        guard lastOfferAt == nil else { return }
        outcome = cancelled ? .cancelled : .unanswered
        come(now: now)
    }

    private mutating func come(now: TimeInterval) {
        enter(.coming, now: now)
        stageEndsAt = now + homecoming
    }

    private mutating func enter(_ next: Stage, now: TimeInterval) {
        stage = next
        stageStartedAt = now
    }
}

/// The Mac side of visits. The Mac draws a visit only after the phone offers it from an empty
/// cushion, and it keeps answering for that visit until the phone stops naming it.
public struct MacVisit: Equatable, Sendable {
    public enum Command: Equatable, Sendable {
        case show(UUID)
        case dismiss(UUID)
    }

    /// A visit this Mac has handled and the answer it keeps giving for it.
    public struct Record: Codable, Equatable, Sendable {
        public let id: UUID
        /// `returned` when the Mac showed the visit, otherwise `declined` or `unseen`.
        public let answer: VisitSignal.Phase

        public init(id: UUID, answer: VisitSignal.Phase) {
            self.id = id
            self.answer = answer
        }
    }

    public private(set) var showing: UUID?
    /// Visits handled for the current registration, newest last. Save it before drawing a visit so
    /// that a restarted Mac never draws the same visit twice.
    public private(set) var history: [Record] = []
    private var shownAt: TimeInterval = 0
    private var answer: VisitSignal?

    public static let historyLimit = 32

    public init() {}

    /// Restores the visits an earlier run handled for the same registration. That run's overlay is
    /// gone, so a visit it was showing counts as shown and ended.
    public init(history: [Record]) {
        self.history = Array(history.suffix(Self.historyLimit))
    }

    /// The visit field for the next poll.
    public var outbound: VisitSignal? {
        if let showing { return VisitSignal(id: showing, phase: .arrived) }
        return answer
    }

    /// Handles the visit field of an authenticated reply from the phone.
    public mutating func receive(_ signal: VisitSignal?, now: TimeInterval, canShow: Bool) -> [Command] {
        var commands: [Command] = []
        if let showing, signal?.id != showing {
            // The phone no longer names this visit, so it may already be drawing the cat.
            commands.append(end(showing))
        }
        guard let signal else {
            answer = nil
            return commands
        }
        if let answer, answer.id != signal.id { self.answer = nil }
        let visit = signal.id
        switch signal.phase {
        case .arrive:
            guard showing != visit else { break }
            if let known = record(for: visit) {
                if answer == nil { answer = VisitSignal(id: visit, phase: known.answer) }
            } else if canShow {
                remember(visit, answer: .returned)
                showing = visit
                shownAt = now
                answer = nil
                commands.append(.show(visit))
            } else {
                remember(visit, answer: .declined)
                answer = VisitSignal(id: visit, phase: .declined)
            }
        case .stay, .recall:
            if showing == visit {
                if signal.phase == .recall { commands.append(end(visit)) }
            } else {
                if record(for: visit) == nil { remember(visit, answer: .unseen) }
                if answer == nil, let known = record(for: visit) {
                    answer = VisitSignal(id: visit, phase: known.answer)
                }
            }
        case .arrived, .returned, .declined, .unseen:
            break
        }
        return commands
    }

    /// The overlay finished its visit or the user dismissed it.
    public mutating func overlayEnded(_ visit: UUID) {
        guard showing == visit else { return }
        _ = end(visit)
    }

    /// Ends a showing visit at its limit or when the phone has been silent.
    public mutating func tick(now: TimeInterval, lastReply: TimeInterval?) -> Command? {
        guard let showing else { return nil }
        let silent = lastReply.map { now - $0 >= VisitTiming.silence } ?? true
        guard silent || now - shownAt >= VisitTiming.longestShow else { return nil }
        return end(showing)
    }

    /// Forgets every visit, for example after the registration is removed.
    public mutating func reset() -> Command? {
        defer { self = MacVisit() }
        return showing.map { .dismiss($0) }
    }

    private func record(for visit: UUID) -> Record? {
        history.last { $0.id == visit }
    }

    private mutating func end(_ visit: UUID) -> Command {
        showing = nil
        answer = VisitSignal(id: visit, phase: .returned)
        return .dismiss(visit)
    }

    private mutating func remember(_ visit: UUID, answer: VisitSignal.Phase) {
        history.append(Record(id: visit, answer: answer))
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
    }
}
