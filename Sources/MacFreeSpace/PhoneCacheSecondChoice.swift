import Foundation

/// Mac-only D3 question. Retain the original object until answered. No phone-supplied paths,
/// no implicit operation, and no reconstruction of an outstanding question on restart.
public final class PhoneCacheSecondChoice {
    public enum Phase: String, Codable, Sendable { case before, after }

    public struct Action: Sendable {
        public let operation: UUID
        public let offer: UUID
        public let index: Int
        public let item: ResultReceipt.Moved
        public let volume: String
    }

    public struct Sample: Codable, Equatable, Sendable {
        public let operation: UUID
        public let offer: UUID
        public let index: Int
        public let volume: String
        public let phase: Phase
        public let at: TimeInterval
        public let bytes: Int64

        public init(operation: UUID, offer: UUID, index: Int, volume: String, phase: Phase, at: Date, bytes: Int64) {
            self.operation = operation
            self.offer = offer
            self.index = index
            self.volume = volume
            self.phase = phase
            self.at = at.timeIntervalSince1970
            self.bytes = bytes
        }
    }

    public struct Outcome: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case cancelled, expired, blocked, unknown, completed }
        public let decision: UUID
        public let operation: UUID
        public let offer: UUID
        public let index: Int
        public let volume: String
        public let decidedAt: TimeInterval
        public fileprivate(set) var state: State
        public fileprivate(set) var before: Sample?
        public fileprivate(set) var after: Sample?
        public fileprivate(set) var completedAt: TimeInterval?

        var attempted: Bool { state == .unknown || state == .completed }

        public var deltaBytes: Int64? {
            guard state == .completed, let before, let after,
                  before.operation == operation, after.operation == operation,
                  before.offer == offer, after.offer == offer, before.index == index, after.index == index,
                  before.volume == volume, after.volume == volume,
                  before.phase == .before, after.phase == .after,
                  before.bytes >= 0, after.bytes >= 0,
                  let completedAt, decidedAt <= before.at, before.at <= completedAt,
                  completedAt <= after.at else { return nil }
            return after.bytes - before.bytes
        }
    }

    public let id = UUID()
    public let expires: Date
    public let name: String
    private let action: Action
    private let source: PhoneCacheOffer.ReturnSource
    private let target: String
    private let progress: CacheRecord.ReturnProgress
    private let ledger: CacheLedger
    private let io: ResultCleanup.RestoreIO
    private let current: () -> PhoneCacheDesk.Live?
    private let now: () -> Date
    private let verifiedVolume: (UUID, Int, ResultReceipt.Moved) -> String?
    private let presented: Date
    private let lock = NSLock()
    private var answered = false
    private var cancelled = false

    /// The host provides a trusted deadline and a volume verified against this exact moved item.
    /// Supply nil from current on withdrawal or loss of either share. Never infer a volume from the project root.
    public init?(offer: UUID, target: String, revision: Int, generation: Int, index: Int,
                 registration: String, expires: Date, ledger: CacheLedger,
                 current: @escaping () -> PhoneCacheDesk.Live?, now: @escaping () -> Date,
                 io: ResultCleanup.RestoreIO,
                 verifiedVolume: @escaping (UUID, Int, ResultReceipt.Moved) -> String?) {
        let start = now()
        guard !registration.isEmpty, current()?.registration == registration, start < expires,
              let record = try? ledger.read(),
              let saved = PhoneCacheOffer.returnSource(in: record, id: offer, target: target,
                                                       revision: revision, registration: registration),
              saved.receipt.at <= start, saved.receipt.moved.indices.contains(index),
              current()?.scope(saved.scope.root) == saved.scope,
              PhoneCacheOffer.Root(saved.scope.root) == saved.root else { return nil }
        let previous = record.phoneReturns?[offer.uuidString] ?? .init()
        let item = saved.receipt.moved[index]
        guard previous.generation == generation, generation >= 0, generation < Int.max,
              previous.inFlight.isEmpty, !previous.finished.contains(index),
              BuildCaches.inside(item.original, root: saved.root.path, last: false),
              io.probe(item.original, nil) == .absent,
              io.probe(item.trashed, item.fingerprint) == .matching,
              let volume = verifiedVolume(offer, index, item), !volume.isEmpty,
              volume == volume.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        self.expires = expires
        name = PhoneCacheDesk.name(item.original, root: saved.scope.root)
        action = Action(operation: UUID(), offer: offer, index: index, item: item, volume: volume)
        source = saved
        self.target = target
        progress = previous
        self.ledger = ledger
        self.io = io
        self.current = current
        self.now = now
        self.verifiedVolume = verifiedVolume
        presented = start
        guard authorized(), now() < expires else { return nil }
    }

    private func authorized() -> Bool {
        current()?.scope(source.scope.root) == source.scope && PhoneCacheOffer.Root(source.scope.root) == source.root
    }

    private func ready() -> Bool {
        let item = action.item
        return authorized() && BuildCaches.inside(item.original, root: source.root.path, last: false)
            && io.probe(item.original, nil) == .absent
            && io.probe(item.trashed, item.fingerprint) == .matching
            && verifiedVolume(action.offer, action.index, item) == action.volume && authorized()
    }

    private func recorded() -> CacheRecord.ReturnProgress? {
        guard let record = try? ledger.read(),
              let saved = PhoneCacheOffer.returnSource(in: record, id: action.offer, target: target,
                  revision: source.scope.revision, registration: source.scope.registration),
              saved == source, authorized() else { return nil }
        return record.phoneReturns?[action.offer.uuidString]
    }

    /// Only the separate question ID from the authenticated registration is an answer.
    /// perform must conditionally act on the exact item and return its operation ID only on confirmed success.
    /// No system implementation is provided. A lost confirmation is terminal and remains unknown.
    public func decide(id: UUID, registration: String, approve: Bool,
                       measure: (Action, Phase) -> Sample?, perform: (Action) -> UUID?) -> Outcome? {
        guard id == self.id, registration == source.scope.registration else { return nil }
        let first = lock.withLock {
            if !approve { cancelled = true }
            defer { answered = true }
            return !answered
        }
        guard authorized() else { return nil }
        if !first { return recorded()?.secondChoices?[id] }

        let answer = now()
        var result = Outcome(decision: id, operation: action.operation, offer: action.offer,
                             index: action.index, volume: action.volume, decidedAt: answer.timeIntervalSince1970,
                             state: .unknown)
        var claim = progress
        claim.generation += 1
        claim.inFlight = [action.index]
        if claim.secondChoices == nil { claim.secondChoices = [:] }
        claim.secondChoices?[id] = result
        guard (try? ledger.commitChoice(offer: action.offer, target: target, source: source,
                                        replacing: progress, with: claim)) != nil else { return nil }

        func sample(_ phase: Phase, since: Date) -> Sample? {
            guard let value = measure(action, phase), value.operation == action.operation,
                  value.offer == action.offer, value.index == action.index,
                  value.volume == action.volume, value.phase == phase, value.bytes >= 0,
                  value.at >= since.timeIntervalSince1970, value.at <= now().timeIntervalSince1970 else { return nil }
            return value
        }

        func check(since lower: TimeInterval) -> Outcome.State? {
            if lock.withLock({ cancelled }) { return .cancelled }
            guard answer >= presented, now() < expires else { return .expired }
            guard recorded() == claim, ready() else { return .blocked }
            let instant = now()
            guard instant.timeIntervalSince1970 >= lower, instant < expires else { return .expired }
            return lock.withLock { cancelled ? .cancelled : nil }
        }

        if let stop = check(since: result.decidedAt) {
            result.state = stop
        } else if let before = sample(.before, since: answer) {
            if let stop = check(since: before.at) {
                result.state = stop
            } else {
                result.before = before
                // Absence without an exact operation confirmation, or a confirmation alone, is ambiguous.
                if perform(action) == action.operation, recorded() == claim,
                   io.probe(action.item.trashed, nil) == .absent, authorized(),
                   BuildCaches.inside(action.item.original, root: source.root.path, last: false),
                   io.probe(action.item.original, nil) == .absent, authorized() {
                    let end = now()
                    if end.timeIntervalSince1970 >= before.at {
                        result.state = .completed
                        result.completedAt = end.timeIntervalSince1970
                        result.after = sample(.after, since: end)
                    }
                }
            }
        } else {
            result.state = .blocked
        }

        var done = claim
        done.inFlight = []
        if result.attempted { done.finished.insert(action.index) }
        done.secondChoices?[id] = result
        guard (try? ledger.commitChoice(offer: action.offer, target: target, source: source,
                                        replacing: claim, with: done)) != nil, authorized() else { return nil }
        return result
    }
}
