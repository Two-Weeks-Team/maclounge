import Foundation
import MacLoungeKit

/// Owns one uninterrupted Mac exchange. No path-based operation or persisted execution token.
public final class PhoneCacheExactItem: @unchecked Sendable {
    typealias Action = PhoneCacheSecondChoice.Action
    typealias Sample = PhoneCacheSecondChoice.Sample
    typealias Phase = PhoneCacheSecondChoice.Phase
    private typealias Live = PhoneCacheDesk.Live

    struct Verified {
        let action: Action
        let witness: Data
        let decision: UUID
        fileprivate init(_ action: Action, _ witness: Data, _ decision: UUID) {
            self.action = action
            self.witness = witness
            self.decision = decision
        }
    }

    /// Internal boundary only. A provider must prove the complete, eligible tree across
    /// the move (not just its metadata), pin that exact object and exclude replacement
    /// through commit. Check live consent under that protection. No system provider yet.
    struct Provider {
        let witness: (CacheReceipt.Reading) -> Data?
        let commit: (Verified, () -> Bool) -> UUID?
    }

    private struct Move {
        let card: CacheOffer
        let live: Live
        var readings = [CacheReceipt.Reading]()
        var witness: Data?
        var shown: CacheSecondKey?
        var approved: CacheSecondKey?
        var sample: Sample?
        var checking = false
        var spent = false
    }

    private final class Gate {
        let lock = NSLock()
        var live: Live?
        var card: CacheOffer?
        var move: Move?

        func update(_ next: Live?) {
            if live != next {
                live = next
                card = nil
                move = nil
            }
        }

        // Desk reads the source and then the actual URL returned by the Mac mover.
        // A failed proof must not erase the ordinary move receipt or disable D2.
        func observe(_ reading: CacheReceipt.Reading?, provider: Provider) -> CacheReceipt.Reading? {
            guard let snapshot = lock.withLock({ move }) else { return reading }
            if snapshot.checking {
                // Only D3 rechecks require fresh content evidence. Free space may fluctuate.
                guard let reading, let destination = snapshot.readings.last,
                      reading.path.utf8.elementsEqual(destination.path.utf8),
                      reading.volume == destination.volume, reading.fingerprint == destination.fingerprint,
                      let proof = snapshot.witness, provider.witness(reading) == proof else { return nil }
                return reading
            }
            guard snapshot.readings.count < 2 else { return reading }
            let evidence = reading.flatMap(provider.witness)
            lock.withLock {
                guard move?.card.id == snapshot.card.id else { return }
                guard let reading, let evidence, !evidence.isEmpty,
                      move?.witness == nil || move?.witness == evidence else { move = nil; return }
                move?.witness = evidence
                move?.readings.append(reading)
            }
            return reading
        }

        func verifiedRoot(_ action: Action, tools: PhoneCacheDesk.Tools, provider: Provider,
                   read: CacheReceipt.VolumeReader) -> URL? {
            guard let m = lock.withLock({ move }), let key = m.approved, let proof = m.witness,
                  key.offer == m.card.id, key.offer == action.offer, key.index == 0, action.index == 0, key.generation == 0,
                  let record = try? tools.ledger.read(),
                  let source = PhoneCacheOffer.returnSource(in: record, id: action.offer,
                      target: m.card.target, revision: m.card.revision, registration: m.live.registration),
                  source.receipt.moved == [action.item],
                  let row = source.receipt.measurement(offer: action.offer, index: 0),
                  m.readings == [row.before, row.after],
                  m.readings[0].path.utf8.elementsEqual(row.before.path.utf8),
                  m.readings[1].path.utf8.elementsEqual(row.after.path.utf8),
                  row.before.path.utf8.elementsEqual(action.item.original.utf8),
                  row.after.path.utf8.elementsEqual(action.item.trashed.utf8),
                  row.after.volume.uuidString == action.volume,
                  m.live.scope(source.scope.root) == source.scope,
                  PhoneCacheOffer.Root(source.scope.root) == source.root,
                  BuildCaches.inside(action.item.original, root: source.root.path, last: false),
                  let progress = record.phoneReturns?[action.offer.uuidString],
                  progress.generation == 1, progress.inFlight == [0], progress.finished.isEmpty,
                  progress.secondChoices?.count == 1, let claim = progress.secondChoices?[key.decision],
                  claim.decision == key.decision, claim.operation == action.operation,
                  claim.offer == action.offer, claim.index == 0, claim.volume == action.volume,
                  claim.state == .unknown, claim.completedAt == nil, claim.before == nil, claim.after == nil,
                  source.receipt.at.timeIntervalSince1970 <= claim.decidedAt,
                  tools.confirm(source.scope.root),
                  tools.restoreIO.probe(action.item.original, nil) == .absent,
                  tools.restoreIO.probe(action.item.trashed, action.item.fingerprint) == .matching,
                  let current = read(action.item.trashed), current.matches(row.after.path, action.item),
                  current.volume == row.after.volume, provider.witness(current) == proof,
                  (try? tools.ledger.read()) == record else { return nil }
            let now = tools.now()
            guard now < m.card.expires, now.timeIntervalSince1970 >= (m.sample?.at ?? claim.decidedAt),
                  lock.withLock({ live == m.live && move?.approved == key }) else { return nil }
            return source.scope.root
        }

        func perform(_ action: Action, tools: PhoneCacheDesk.Tools, provider: Provider,
                     read: @escaping CacheReceipt.VolumeReader) -> UUID? {
            let item: Verified? = lock.withLock {
                guard let m = move, !m.spent, let approval = m.approved, let witness = m.witness,
                      let sample = m.sample, sample.phase == .before, sample.operation == action.operation,
                      sample.offer == action.offer, sample.index == action.index, sample.volume == action.volume
                else { return nil }
                move?.spent = true
                return Verified(action, witness, approval.decision)
            }
            guard let item else { return nil }
            defer { lock.withLock { if move?.card.id == action.offer { move = nil } } }
            guard let root = verifiedRoot(action, tools: tools, provider: provider, read: read) else { return nil }
            var requested = false, checked = false
            let result = provider.commit(item) {
                guard !requested else { return false }
                requested = true
                checked = verifiedRoot(action, tools: tools, provider: provider, read: read) == root
                return checked
            }
            guard checked, result == action.operation, tools.confirm(root),
                  let m = lock.withLock({ move }), m.approved?.decision == item.decision,
                  tools.now() < m.card.expires else { return nil }
            // Desk still requires a matching claim, current scope and both locations absent.
            return action.operation
        }
    }

    private let gate = Gate()
    private let host: PhoneCacheInvitation

    /// A recursive removal by name cannot ensure the verified tree remains the same.
    /// Keep D3 disabled until a conditional single-item provider is available.
    public convenience init(tools: PhoneCacheDesk.Tools) {
        let meter = CacheSystemMeasure()
        self.init(tools: tools, provider: nil, read: meter.readVolume, measure: meter.measure,
                  eligible: PhoneCacheDesk.eligible)
    }

    init(tools: PhoneCacheDesk.Tools, provider: Provider?, read: @escaping CacheReceipt.VolumeReader,
         measure: @escaping (Action, Phase) -> Sample?, eligible: @escaping @Sendable (BuildCache) -> Bool) {
        var bound = tools
        // Moves keep their same-volume readings whether or not a handler for the separate choice exists.
        bound.volume = read
        bound.second = provider.map { [gate] provider in
            .init(readVolume: { path in
                gate.observe(read(path), provider: provider)
            }, measure: { action, phase in
                guard phase == .before else { return measure(action, phase) }
                guard gate.verifiedRoot(action, tools: tools, provider: provider, read: read) != nil,
                      let sample = measure(action, phase) else { return nil }
                gate.lock.withLock { if gate.move?.card.id == action.offer { gate.move?.sample = sample } }
                return sample
            }, perform: { gate.perform($0, tools: tools, provider: provider, read: read) })
        }
        host = PhoneCacheInvitation(tools: bound, eligible: eligible)
    }

    public func update(_ live: PhoneCacheDesk.Live?) {
        gate.lock.withLock { gate.update(live); host.update(live) }
    }

    public func interruptReturns() {
        gate.lock.withLock {
            gate.move = nil
            gate.card = nil
            host.interruptReturns()
        }
    }

    public func searchIfNeeded() { host.searchIfNeeded() }
    public var cacheOutcome: CacheOutcome? { host.cacheOutcome }
    public var cacheOffer: CacheOffer? {
        gate.lock.withLock {
            gate.card = host.cacheOffer
            return gate.card
        }
    }

    public func prepareInvitation() {
        gate.lock.withLock {
            guard let move = gate.move, move.readings.count == 2,
                  let result = host.receiptOutcome, result.offer == move.card.id,
                  result.state == .moved, result.planned == 1, result.moved == 1 else { return }
            gate.move?.checking = true
            host.prepareInvitation()
        }
    }

    public var cacheReturn: CacheReturnView? {
        gate.lock.withLock {
            let view = host.cacheReturn
            if let key = view?.question?.key, key.offer == gate.move?.card.id { gate.move?.shown = key }
            return view
        }
    }

    public func receive(_ answer: CacheAnswer?, _ request: CacheReturnRequest?,
                        live: PhoneCacheDesk.Live?, registration: String) {
        gate.lock.withLock {
            gate.update(live)
            guard let live, live.registration == registration else { host.update(live); return }
            if let card = gate.card, let answer, answer.offer == card.id {
                gate.card = nil
                if answer.approve, answer.target == card.target, answer.revision == live.revision,
                   card.revision == live.revision {
                    gate.move = Move(card: card, live: live)
                }
            }
            if let m = gate.move, request?.offer == m.card.id {
                if let reply = request?.second, reply.key == m.shown,
                   reply.choice == .approvePermanently, request?.target == m.card.target,
                   request?.revision == m.card.revision, reply.key == host.cacheReturn?.question?.key {
                    gate.move?.approved = reply.key
                } else if request?.choice != nil || request?.second?.choice == .decline {
                    gate.move = nil
                }
            } else if answer == nil {
                gate.move = nil
            }
            host.receive(answer, request, live: live, registration: registration)
        }
    }

    func settle() { host.settle() }
}
