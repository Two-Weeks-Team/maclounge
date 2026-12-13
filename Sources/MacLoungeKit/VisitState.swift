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
    /// Maximum time after showing a visit or receiving an interactive renewal.
    public static let longestShow: TimeInterval = 12
    /// Covers an offer still in flight after the phone sends it. Phone connections close after 4 seconds.
    public static let transit: TimeInterval = 6
    /// The Mac removes a visit when no authenticated reply has arrived for this long.
    public static let silence: TimeInterval = 5
}

/// The phone side of one visit. The phone owns the cat until the Mac takes it (drawing or showing),
/// and owns it again only after the Mac confirms that nothing is showing or the Mac's own limits prove it.
public struct PhoneVisit: Equatable, Sendable {
    public enum Stage: String, Codable, Sendable {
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
        /// The Mac showed the cat.
        case visited
        /// The user called the cat home.
        case cancelled
        /// The Mac was busy.
        case declined
        /// The Mac tried to show the cat and could not.
        case failed
        /// The phone could not save the visit, so it never offered it to the Mac.
        case notSaved
        /// The Mac never answered the offer.
        case unanswered
        /// Whether the Mac showed the cat is unknown.
        case unconfirmed
    }

    public private(set) var stage: Stage = .home
    public private(set) var id: UUID?
    /// The Mac has shown the visit on screen.
    public private(set) var acknowledged = false
    /// The Mac took the visit, drawing or showing it, so the phone stops offering it and waits for the Mac.
    public private(set) var accepted = false
    public private(set) var outcome: Outcome?
    public private(set) var stageStartedAt: TimeInterval = 0
    public private(set) var stageEndsAt: TimeInterval = 0
    private var offeredUntil: TimeInterval = 0
    private var lastOfferAt: TimeInterval?
    private var homecoming: TimeInterval = 0
    private var cancelled = false
    private var interactive = false

    public init() {}

    /// Enabling Reduce Motion takes effect immediately. Turning it off cannot extend
    /// the return time chosen when this visit began.
    public func canAnimateHomecoming(duration: TimeInterval, reduceMotion: Bool) -> Bool {
        !reduceMotion && homecoming >= duration
    }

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

    /// The visit the phone must have saved before it offers it, so that a relaunch recalls it before the
    /// cat is drawn again. Nil when nothing needs to survive a restart.
    public var mustSurviveRestart: UUID? { awayFromCushion ? id : nil }

    /// The phone could not save the visit before its first offer, so it is never offered and the cat comes home.
    public mutating func couldNotSave(now: TimeInterval) {
        guard stage == .away, lastOfferAt == nil else { return }
        outcome = .notSaved
        come(now: now)
    }

    @discardableResult
    public mutating func invite(now: TimeInterval, departure: TimeInterval, homecoming: TimeInterval,
                                interactive: Bool = false) -> UUID? {
        guard stage == .home else { return nil }
        self.interactive = interactive
        let visit = UUID()
        id = visit
        acknowledged = false
        accepted = false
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
            if stage == .away, !accepted {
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
        case .away where accepted:
            if interactive && acknowledged {
                lastOfferAt = now
                return VisitSignal(id: id, phase: .stay, interactive: true)
            }
            return VisitSignal(id: id, phase: .stay)
        case .away where now < offeredUntil:
            lastOfferAt = now
            return VisitSignal(id: id, phase: .arrive, interactive: interactive ? true : nil)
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
                // An accepted visit the Mac no longer knows about may or may not have appeared.
                outcome = cancelled ? .cancelled : accepted ? .unconfirmed : .unanswered
                come(now: now)
            }
            return
        }
        switch signal.phase {
        case .drawing:
            // The Mac owns the cat but nothing has appeared yet, so the cushion stays empty without a visit.
            accepted = true
        case .arrived:
            accepted = true
            if stage == .away { acknowledged = true }
        case .returned:
            // The Mac showed the cat, even if its acknowledgement was lost on the way.
            outcome = cancelled ? .cancelled : .visited
            come(now: now)
        case .unseen:
            // An accepted visit the Mac never showed was dropped before it appeared or forgotten.
            outcome = cancelled ? .cancelled : accepted ? .unconfirmed : .unanswered
            come(now: now)
        case .failed:
            outcome = cancelled ? .cancelled : .failed
            come(now: now)
        case .unconfirmed:
            outcome = cancelled ? .cancelled : .unconfirmed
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

    /// A visit this Mac has handled.
    public struct Record: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable {
            /// The overlay was asked to draw the visit and has not appeared yet.
            case drawing
            /// The overlay appeared on screen.
            case shown
            /// The overlay could not draw the visit, or the Mac could not save it first.
            case failed
            /// The Mac was busy and drew nothing.
            case declined
            /// The Mac never drew the visit.
            case unseen
            /// An earlier run quit while drawing the visit, so whether it appeared is unknown.
            case interrupted
        }

        public let id: UUID
        public var state: State

        public init(id: UUID, state: State) {
            self.id = id
            self.state = state
        }

        /// The answer once nothing for this visit is showing.
        public var answer: VisitSignal.Phase {
            switch state {
            case .shown: .returned
            case .failed: .failed
            case .declined: .declined
            case .drawing, .unseen: .unseen
            case .interrupted: .unconfirmed
            }
        }
    }

    public private(set) var showing: UUID?
    /// Visits handled for the current registration, newest last. A visit is recorded as `drawing`
    /// before the overlay is asked to draw it, so that history saved at that point keeps a restarted
    /// Mac from drawing the same visit twice.
    public private(set) var history: [Record] = []
    private var shownAt: TimeInterval = 0
    private var answering: UUID?

    public static let historyLimit = 32

    public init() {}

    /// Restores the visits an earlier run handled for the same registration. That run's overlay is
    /// gone. A visit it was still drawing may or may not have appeared.
    public init(history: [Record]) {
        self.history = history.suffix(Self.historyLimit).map { record in
            var record = record
            if record.state == .drawing { record.state = .interrupted }
            return record
        }
    }

    /// The visit field for the next poll. A visit counts as arrived only after its overlay is on screen.
    public var outbound: VisitSignal? {
        if let showing {
            let appeared = record(for: showing)?.state == .shown
            return VisitSignal(id: showing, phase: appeared ? .arrived : .drawing)
        }
        guard let answering, let record = record(for: answering) else { return nil }
        return VisitSignal(id: answering, phase: record.answer)
    }

    /// Handles the visit field of an authenticated reply from the phone.
    public mutating func receive(_ signal: VisitSignal?, now: TimeInterval, canShow: Bool) -> [Command] {
        var commands: [Command] = []
        if let showing, signal?.id != showing {
            // The phone no longer names this visit, so it may already be drawing the cat.
            commands.append(end(showing))
        }
        answering = signal?.id
        guard let signal else { return commands }
        let visit = signal.id
        switch signal.phase {
        case .arrive:
            guard showing != visit, record(for: visit) == nil else { break }
            if canShow {
                remember(visit, .drawing)
                showing = visit
                shownAt = now
                commands.append(.show(visit))
            } else {
                remember(visit, .declined)
            }
        case .stay, .recall:
            if showing == visit {
                if signal.phase == .stay, signal.interactive == true, record(for: visit)?.state == .shown {
                    if canShow { shownAt = now }
                    else { commands.append(end(visit)) }
                }
                if signal.phase == .recall { commands.append(end(visit)) }
            } else if record(for: visit) == nil {
                remember(visit, .unseen)
            }
        case .arrived, .drawing, .returned, .declined, .unseen, .failed, .unconfirmed:
            break
        }
        return commands
    }

    /// The overlay is on screen. Only now does the visit count as shown.
    public mutating func overlayShown(_ visit: UUID) {
        guard showing == visit, record(for: visit)?.state == .drawing else { return }
        update(visit, to: .shown)
    }

    /// The overlay could not draw the visit, or the visit could not be saved before drawing it.
    /// Nothing is showing for it.
    public mutating func drawingFailed(_ visit: UUID) {
        guard showing == visit else { return }
        showing = nil
        update(visit, to: .failed)
    }

    /// The Mac decided not to draw a visit it had accepted, for example because the file the visit would
    /// point at is no longer selected in Finder. Nothing was drawn, as when the Mac is busy.
    public mutating func drawingSkipped(_ visit: UUID) {
        guard showing == visit, record(for: visit)?.state == .drawing else { return }
        showing = nil
        update(visit, to: .declined)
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
        // A visit removed before the overlay appeared was never seen.
        if record(for: visit)?.state == .drawing { update(visit, to: .unseen) }
        return .dismiss(visit)
    }

    private mutating func update(_ visit: UUID, to state: Record.State) {
        guard let index = history.lastIndex(where: { $0.id == visit }) else { return }
        history[index].state = state
    }

    private mutating func remember(_ visit: UUID, _ state: Record.State) {
        history.append(Record(id: visit, state: state))
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
    }
}

/// The Mac's visits together with the saved history that keeps a restarted Mac from drawing a visit twice.
/// A visit is drawn only after its record is in storage.
public struct MacVisitLedger: Sendable {
    public private(set) var visit = MacVisit()
    /// The visit from the last reply that was not drawn because its record could not be saved.
    public private(set) var unsaved: UUID?
    private let file: DurableFile
    private var registration: String?
    private var stored: [MacVisit.Record] = []
    private var readable = true

    private struct Saved: Codable {
        let registration: String
        let visits: [MacVisit.Record]
    }

    /// Reads nothing yet. Call `load(registration:)` once the registration is known.
    public init(file: DurableFile) {
        self.file = file
    }

    /// Restores what an earlier run saved for this registration and drops history of any other.
    public mutating func load(registration: String?) {
        self.registration = registration
        visit = MacVisit()
        stored = []
        let data: Data?
        do {
            data = try file.read()
            readable = true
        } catch {
            // Without the history a visit might be drawn twice, so none is drawn until it can be read.
            readable = false
            return
        }
        guard let data else { return }
        guard let registration, let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.registration == registration else {
            try? file.remove()
            return
        }
        visit = MacVisit(history: saved.visits)
        stored = saved.visits
    }

    /// Starts over for a new registration, or for none after the registration is removed.
    public mutating func use(registration: String?) -> MacVisit.Command? {
        guard registration != self.registration else { return nil }
        let command = visit.reset()
        self.registration = registration
        stored = []
        readable = (try? file.remove()) != nil
        return command
    }

    public var outbound: VisitSignal? { visit.outbound }

    /// Handles the visit field of an authenticated reply. A visit is drawn only when its record was saved.
    public mutating func receive(_ signal: VisitSignal?, now: TimeInterval, canShow: Bool) -> [MacVisit.Command] {
        unsaved = nil
        var commands = visit.receive(signal, now: now, canShow: canShow)
        let drawing = commands.firstIndex { if case .show = $0 { true } else { false } }
        guard let drawing, case let .show(id) = commands[drawing] else {
            save()
            return commands
        }
        if !save() {
            commands.remove(at: drawing)
            visit.drawingFailed(id)
            unsaved = id
        }
        return commands
    }

    public mutating func overlayShown(_ id: UUID) {
        visit.overlayShown(id)
        save()
    }

    public mutating func drawingFailed(_ id: UUID) {
        visit.drawingFailed(id)
        save()
    }

    public mutating func drawingSkipped(_ id: UUID) {
        visit.drawingSkipped(id)
        save()
    }

    public mutating func overlayEnded(_ id: UUID) {
        visit.overlayEnded(id)
        save()
    }

    public mutating func tick(now: TimeInterval, lastReply: TimeInterval?) -> MacVisit.Command? {
        let command = visit.tick(now: now, lastReply: lastReply)
        save()
        return command
    }

    /// Writes the history when it changed since the last write. Most polls change nothing and write nothing.
    @discardableResult
    private mutating func save() -> Bool {
        guard visit.history != stored else { return true }
        guard readable, let registration,
              let data = try? JSONEncoder().encode(Saved(registration: registration, visits: visit.history)) else { return false }
        do {
            try file.write(data)
        } catch {
            return false
        }
        stored = visit.history
        return true
    }
}

/// The phone's away visit, kept in a file so that a relaunch recalls the visit before drawing the cat.
public struct PhoneVisitFile: Sendable {
    private let file: DurableFile
    private var stored: SavedPhoneVisit?
    private var readable: Bool

    public init(file: DurableFile) {
        self.file = file
        do {
            stored = try file.read().flatMap { try? JSONDecoder().decode(SavedPhoneVisit.self, from: $0) }
            readable = true
        } catch {
            stored = nil
            readable = false
        }
    }

    /// The saved visit for this registration. A visit saved for another registration is removed.
    public mutating func visit(for registration: String) -> UUID? {
        guard let stored else { return nil }
        if stored.registration == registration { return stored.id }
        keep(nil)
        return nil
    }

    /// Makes the file hold exactly this visit, writing only when it changes.
    /// Returns false when the visit is not in storage.
    @discardableResult
    public mutating func keep(_ visit: SavedPhoneVisit?) -> Bool {
        guard visit != stored else { return true }
        guard readable else { return visit == nil }
        do {
            if let visit {
                try file.write(JSONEncoder().encode(visit))
            } else {
                try file.remove()
            }
        } catch {
            return false
        }
        stored = visit
        return true
    }
}

/// When the Mac keeps cat visits away. A visit the Mac keeps away is answered as declined, so the cat
/// comes home on the phone and nothing is drawn.
public enum VisitQuiet {
    /// `focused` is the system's Focus status, or nil when MacLounge may not read it.
    public static func holds(quietVisits: Bool, quietDuringFocus: Bool, focused: Bool?) -> Bool {
        quietVisits || (quietDuringFocus && focused == true)
    }
}
