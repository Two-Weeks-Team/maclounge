import Foundation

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
/// cushion, and it keeps reporting `returned` until the phone stops naming that visit.
public struct MacVisit: Equatable, Sendable {
    public enum Command: Equatable, Sendable {
        case show(UUID)
        case dismiss(UUID)
    }

    public private(set) var showing: UUID?
    private var shownAt: TimeInterval = 0
    private var answer: VisitSignal?
    private var finished: [UUID] = []

    public init() {}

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
            if finished.contains(visit) {
                if answer == nil { answer = VisitSignal(id: visit, phase: .returned) }
            } else if canShow {
                showing = visit
                shownAt = now
                answer = nil
                commands.append(.show(visit))
            } else {
                finish(visit)
                answer = VisitSignal(id: visit, phase: .declined)
            }
        case .stay, .recall:
            if showing == visit {
                if signal.phase == .recall { commands.append(end(visit)) }
            } else {
                finish(visit)
                if answer == nil { answer = VisitSignal(id: visit, phase: .returned) }
            }
        case .arrived, .returned, .declined:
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

    private mutating func end(_ visit: UUID) -> Command {
        showing = nil
        finish(visit)
        answer = VisitSignal(id: visit, phase: .returned)
        return .dismiss(visit)
    }

    private mutating func finish(_ visit: UUID) {
        guard !finished.contains(visit) else { return }
        finished.append(visit)
        if finished.count > 32 { finished.removeFirst() }
    }
}
