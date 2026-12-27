import Foundation
import MacLoungeKit

/// Poll-facing owner of one desk. A receipt is always queryable under the desk's D2 rules.
/// Only the uninterrupted exchange that presented and answered a new offer can invite D3.
public final class PhoneCacheInvitation: @unchecked Sendable {
    private typealias Desk = PhoneCacheDesk
    private let desk: Desk
    private let tools: Desk.Tools
    private let lock = NSLock()
    private let checks = DispatchQueue(label: "org.maclounge.cache-invitation", qos: .utility)
    private var live: Desk.Live?
    private var interrupted: UUID?
    private var shown: UUID?
    private struct Candidate {
        let request: CacheReturnRequest
        let accepted: Date
        let expires: Date
        var readings = [CacheReceipt.Reading]()
        var looking = false
        var checking = false
    }
    // Shared only with the desk's synchronous reading callback, under the same lock.
    private final class Exchange { var candidate: Candidate? }
    private let exchange = Exchange()

    /// Supply the existing conditional handler only when it can verify the exact item at execution.
    public convenience init(tools: PhoneCacheDesk.Tools,
                            performExactItem: ((PhoneCacheSecondChoice.Action) -> UUID?)?) {
        var configured = tools
        let meter = CacheSystemMeasure()
        configured.volume = meter.readVolume
        configured.second = performExactItem.map { perform in
            .init(readVolume: meter.readVolume, measure: meter.measure, perform: perform)
        }
        self.init(tools: configured, eligible: PhoneCacheDesk.eligible)
    }

    init(tools: PhoneCacheDesk.Tools, eligible: @escaping @Sendable (BuildCache) -> Bool) {
        self.tools = tools
        var observed = tools
        if let io = tools.second {
            // respond() can return an existing receipt even for a matching fresh card.
            // Require the original two readings from this move, not just a recent timestamp.
            observed.second = .init(readVolume: { [exchange, lock] path in
                let reading = io.readVolume(path)
                lock.withLock {
                    if let reading, let c = exchange.candidate, !c.checking, c.readings.count < 2 {
                        exchange.candidate?.readings.append(reading)
                    }
                }
                return reading
            }, measure: io.measure, perform: io.perform)
        }
        desk = Desk(tools: observed, eligible: eligible)
    }

    public func update(_ value: PhoneCacheDesk.Live?) {
        lock.withLock { apply(value) }
    }

    private func apply(_ value: Desk.Live?) {
        if live != value {
            exchange.candidate = nil
            shown = nil
            live = value
        }
        desk.update(value)
    }

    public func interruptReturns() {
        lock.withLock {
            interrupted = desk.cacheOffer?.id
            exchange.candidate = nil
            shown = nil
            desk.interruptReturns()
        }
    }

    public func searchIfNeeded() { desk.searchIfNeeded() }
    var receiptOutcome: CacheOutcome? { desk.receiptOutcome }
    public var cacheOutcome: CacheOutcome? { desk.cacheOutcome }
    public var cacheReturn: CacheReturnView? { desk.cacheReturn }
    public var cacheOffer: CacheOffer? {
        lock.withLock {
            let offer = desk.cacheOffer
            shown = offer?.id
            return offer
        }
    }

    /// Call after applying sharing and project changes from the authenticated reply.
    public func receive(_ answer: CacheAnswer?, _ request: CacheReturnRequest?,
                        live value: PhoneCacheDesk.Live?, registration: String) {
        lock.withLock {
            apply(value)
            guard let value, registration == value.registration, !registration.isEmpty else { return }
            if let answer, let card = desk.cacheOffer, answer.offer == card.id {
                exchange.candidate = nil
                if tools.second != nil, shown == card.id, interrupted != card.id, answer.approve,
                   answer.target == card.target, answer.revision == card.revision, card.revision == value.revision {
                    exchange.candidate = Candidate(request: .init(offer: card.id, target: card.target, revision: card.revision),
                                          accepted: tools.now(), expires: card.expires)
                }
            }
            if let current = exchange.candidate {
                if request == current.request {
                    exchange.candidate?.looking = true
                } else if current.looking || request?.offer == current.request.offer || answer?.offer != current.request.offer {
                    // Until the first result, a lost frame repeats the move answer. A reply with
                    // neither that answer nor its lookup is not an invitation to ask later.
                    exchange.candidate = nil
                }
            }
            desk.receive(answer, request, live: value, registration: registration)
        }
    }

    /// Before building the next poll, after the iPhone started looking at this result.
    /// Consume the opportunity even on a failed check. A repeated poll only reads the same question.
    public func prepareInvitation() {
        lock.withLock {
            guard let current = exchange.candidate, current.looking, !current.checking, let live,
                  let outcome = desk.receiptOutcome, outcome.isFinal,
                  let view = desk.cacheReturn, view.offer == current.request.offer else { return }
            exchange.candidate = nil
            let now = tools.now()
            guard current.readings.count == 2,
                  outcome.offer == view.offer, outcome.state == .moved, outcome.planned == 1, outcome.moved == 1,
                  let at = outcome.at, current.accepted <= at, at <= now, now < current.expires,
                  view.generation == 0, !view.inFlight, view.reason == nil, view.question == nil,
                  view.secondResult == nil, view.folders?.count == 1, view.folders?.first?.state == .moved,
                  view.folders == outcome.folders else { return }
            exchange.candidate = current
            exchange.candidate?.checking = true
            checks.async { self.verify(current, live: live, view: view, outcome: outcome, started: now) }
        }
    }

    private func verify(_ current: Candidate, live: Desk.Live, view: CacheReturnView,
                        outcome: CacheOutcome, started: Date) {
        let r = current.request
        func active() -> Bool {
            lock.withLock {
                let now = tools.now()
                return exchange.candidate?.request == r && self.live == live && now >= started && now < current.expires
            }
        }
        defer {
            lock.withLock { if exchange.candidate?.request == r { exchange.candidate = nil } }
        }
        guard active(), let io = tools.second, let record = try? tools.ledger.read(),
              let source = PhoneCacheOffer.returnSource(in: record, id: r.offer, target: r.target,
                                                       revision: r.revision, registration: live.registration),
              source.receipt.moved.count == 1, source.receipt.at == outcome.at,
              let row = source.receipt.measurement(offer: r.offer, index: 0),
              current.readings == [row.before, row.after],
              row.before.freeBytes == outcome.freeBefore, row.after.freeBytes == outcome.freeAfter,
              live.scope(source.scope.root) == source.scope, PhoneCacheOffer.Root(source.scope.root) == source.root,
              active(), tools.confirm(source.scope.root), active(),
              record.currentMoveVolume(offer: r.offer, target: r.target, revision: r.revision,
                                       registration: live.registration, index: 0,
                                       item: source.receipt.moved[0], read: io.readVolume) != nil else { return }
        lock.withLock {
            guard exchange.candidate?.request == r else { return }
            let now = tools.now()
            guard self.live == live, now >= started, now < current.expires,
                  desk.receiptOutcome == outcome, desk.cacheReturn == view else { return }
            // The desk rechecks the live row and volume on its own queue, then owns D2/D3 arbitration.
            desk.askSecond(for: r, on: view, index: 0, expires: current.expires, registration: live.registration)
        }
    }

    func settle() {
        desk.settle()
        checks.sync {}
        desk.settle()
    }
}
