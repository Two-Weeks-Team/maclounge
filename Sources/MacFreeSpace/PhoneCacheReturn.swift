import Foundation
import MacLoungeKit

/// D2. The iPhone names a successful offer and positions in its immutable receipt, never paths.
public struct PhoneCacheReturn: Sendable {
    public struct Choice: Sendable {
        let generation: Int
        let indices: [Int]

        public init(generation: Int, indices: [Int]) {
            self.generation = generation
            self.indices = indices
        }
    }

    public struct Snapshot: Equatable, Sendable {
        public let generation: Int
        public let inFlight: Bool
        /// D3 history keyed by the separate decision, never inferred from a missing folder.
        public let secondChoices: [UUID: PhoneCacheSecondChoice.Outcome]
        /// Only .moved rows of a settled snapshot may be offered for another explicit choice.
        public let folders: [CacheOutcome.Folder]
    }

    private let offer: UUID
    private let target: String
    private let revision: Int

    public init(offer: UUID, target: String, revision: Int) {
        self.offer = offer
        self.target = target
        self.revision = revision
    }

    /// Run off the main thread. Supply the authenticated registration and a synchronized live choice
    /// (nil if either share is off). A nil choice only reads. A nil result grants no authority to retry.
    public func resolve(registration: String, current: @escaping () -> PhoneCacheDesk.Live?, ledger: CacheLedger,
                        io: ResultCleanup.RestoreIO = .exclusive, choice: Choice? = nil,
                        now: () -> Date = Date.init) -> Snapshot? {
        let key = offer.uuidString
        guard !registration.isEmpty, current()?.registration == registration,
              let record = try? ledger.read(),
              let (scope, root, receipt) = PhoneCacheOffer.returnSource(
                in: record, id: offer, target: target, revision: revision, registration: registration
              ) else { return nil }

        func authorized() -> Bool {
            current()?.scope(scope.root) == scope && PhoneCacheOffer.Root(scope.root) == root
        }
        func allowed(_ path: String) -> Bool {
            authorized() && BuildCaches.inside(path, root: root.path, last: false)
        }
        guard authorized() else { return nil }
        let items = receipt.moved
        var progress = record.phoneReturns?[key] ?? .init()
        var failures: [Int: Unrestored.Why] = [:]

        func save(_ next: CacheRecord.ReturnProgress, restored: [Int: Date] = [:]) throws {
            try ledger.commitChoice(offer: offer, target: target, source: (scope, root, receipt),
                                    replacing: progress, with: next, restored: restored)
            progress = next
        }

        func state(_ index: Int) -> PhoneCacheOffer.Recovery.State {
            let item = items[index]
            guard !progress.inFlight.contains(index), allowed(item.original) else { return .unknown(nil) }
            if progress.secondChoices?.values.contains(where: { $0.index == index && $0.attempted }) == true {
                return .unknown(nil)
            }
            let away = io.probe(item.trashed, item.fingerprint)
            guard allowed(item.original) else { return .unknown(nil) }
            switch away {
            case .absent:
                return io.probe(item.original, item.fingerprint) == .matching ? .restored : .unknown(.missing)
            case .different: return .unknown(.replaced)
            case .unknown: return .unknown(nil)
            case .matching:
                guard !progress.finished.contains(index) else { return .unknown(nil) }
                // Occupancy alone blocks the write. Do not walk a new occupant's contents.
                switch io.probe(item.original, nil) {
                case .different, .matching: return .pending(.occupied)
                case .unknown: return .pending(.failed)
                case .absent: return failures[index].map { .pending($0) } ?? .moved
                }
            }
        }

        if let choice {
            let selected = Set(choice.indices)
            guard !selected.isEmpty, selected.count == choice.indices.count,
                  selected.isSubset(of: items.indices), choice.generation >= 0,
                  choice.generation <= progress.generation else { return nil }
            // A generation is single-use across *all* subsets. Old answers only read the latest state.
            let remaining = selected.subtracting(progress.finished)
            if choice.generation == progress.generation, progress.inFlight.isEmpty, !remaining.isEmpty {
                guard progress.generation < Int.max else { return nil }
                var claim = progress
                claim.generation += 1
                claim.inFlight = remaining
                guard (try? save(claim)) != nil else { return nil }
                var done = claim
                done.inFlight = []
                var restored = [Int: Date]()
                for index in remaining.sorted() {
                    let item = items[index]
                    guard allowed(item.original) else { break }
                    let result = Self.restore(item, using: io, allowed: allowed)
                    failures[index] = result.failure
                    if result.stop { done.finished.insert(index) }
                    // Only a put back this Mac wrote and then saw home has a time. One found home has none.
                    if result.wrote, result.failure == nil { restored[index] = now() }
                }
                // An interrupted claim remains unknown and cannot be executed again.
                guard (try? save(done, restored: restored)) != nil else { return nil }
            }
        }

        let folders = items.indices.map { index in
            PhoneCacheDesk.folder(.init(original: items[index].original, move: items[index], state: state(index)),
                                  root: scope.root)
        }
        guard authorized() else { return nil }
        return Snapshot(generation: progress.generation, inFlight: !progress.inFlight.isEmpty,
                        secondChoices: progress.secondChoices ?? [:], folders: folders)
    }

    // A positive writer result consumes this item even if the post-check fails. Only observing the
    // fingerprint back home and the old location empty may label it putBack.
    private static func restore(_ item: ResultReceipt.Moved, using io: ResultCleanup.RestoreIO,
                                allowed: @escaping (String) -> Bool) -> (failure: Unrestored.Why?, stop: Bool, wrote: Bool) {
        var wrote = false
        var guarded = io
        guarded.putBack = { move in
            guard io.probe(move.trashed, move.fingerprint) == .matching, allowed(move.original) else { return false }
            wrote = io.putBack(move)
            return wrote
        }
        let left = ResultCleanup.restore([item], using: guarded, allowed: allowed)
        let alreadyHome = !wrote && allowed(item.original) && io.probe(item.trashed, nil) == .absent && allowed(item.original)
            && io.probe(item.original, item.fingerprint) == .matching
        return (left.first?.why, wrote || alreadyHome, wrote)
    }
}

extension CacheLedger {
    /// D2 and D3 compete for the same generation under the original receipt lock.
    func commitChoice(offer: UUID, target: String, source: PhoneCacheOffer.ReturnSource,
                      replacing old: CacheRecord.ReturnProgress, with next: CacheRecord.ReturnProgress,
                      restored: [Int: Date] = [:]) throws {
        try update { record in
            let key = offer.uuidString
            guard (record.phoneReturns?[key] ?? .init()) == old,
                  let saved = PhoneCacheOffer.returnSource(in: record, id: offer, target: target,
                      revision: source.scope.revision, registration: source.scope.registration),
                  saved == source else { throw CacheLedger.Unreadable() }
            if record.phoneReturns == nil { record.phoneReturns = [:] }
            record.phoneReturns?[key] = next
            // Times go with the finished rows they describe, in one write, in the order the rows went back.
            guard !restored.isEmpty else { return }
            var times = record.hostStamps?[key] ?? CacheHostTimes()
            for (index, at) in restored.sorted(by: { $0.key < $1.key }) where next.finished.contains(index) {
                guard times.restored?[index] == nil else { continue }
                if times.restored == nil { times.restored = [:] }
                times.restored?[index] = CacheHostStamp(at: at, sequence: record.nextSequence())
            }
            if record.hostStamps == nil { record.hostStamps = [:] }
            record.hostStamps?[key] = times
        }
    }
}
