import CryptoKit
import Foundation
import MacLoungeKit

/// Only an authorized local issuer that captured the original completion can
/// supply this journal. Polls, path absence, elapsed time and coalesced file
/// events cannot certify that no cache was created.
public struct CacheTrialWatch: Encodable, Sendable {
    public typealias Source = @Sendable (_ offer: UUID) throws -> Journal?

    /// Compare an already verified live project root with the root held by
    /// the original C4 receipt. Neither reading probes the filesystem here.
    public struct Root: Equatable, Sendable {
        private let device: Int32
        private let inode: UInt64

        public init(device: Int32, inode: UInt64) {
            self.device = device
            self.inode = inode
        }
    }

    /// Opaque correlation only. Capture on completion, before any gap. A later
    /// read of the C4 receipt cannot establish when observation began.
    public struct Target: Equatable, Sendable {
        fileprivate let root: Root
        public let offer, volume: UUID
        public let start, moveSequence: Int
        public let rows: [String]
    }

    public struct Stamp: Equatable, Sendable {
        public var at, sequence: Int
        public var reference: String

        public init(at: Int, sequence: Int, reference: String) {
            self.at = at
            self.sequence = sequence
            self.reference = reference
        }
    }

    public struct Change: Equatable, Sendable {
        public enum Kind: String, Sendable { case created, restored, arrived, uncertain }
        /// The exact opaque row token from the original Target.
        public var row: String
        public var kind: Kind
        public var stamp: Stamp

        public init(row: String, kind: Kind, stamp: Stamp) {
            self.row = row
            self.kind = kind
            self.stamp = stamp
        }
    }

    /// Direct evidence for one row, including an explicitly observed absence.
    public struct Coverage: Equatable, Sendable {
        public var row, reference: String
        public var from, through: Int

        public init(row: String, reference: String, from: Int, through: Int) {
            self.row = row
            self.reference = reference
            self.from = from
            self.through = through
        }
    }

    /// Independently checked by the local issuer. C4's through counter covers
    /// the original move. Later observation events need their own committed
    /// upper bound on the same device clock and sequence.
    public struct Order: Equatable, Sendable {
        public var issuer, device, registration, project, grant: String
        public var selection, moveSequence, movedAt, through: Int
        public init(issuer: String, device: String, registration: String, project: String, grant: String,
                    selection: Int, moveSequence: Int, movedAt: Int, through: Int) {
            self.issuer = issuer
            self.device = device
            self.registration = registration
            self.project = project
            self.grant = grant
            self.selection = selection
            self.moveSequence = moveSequence
            self.movedAt = movedAt
            self.through = through
        }
    }

    /// Each committed batch starts at the preceding seal (initially the move)
    /// and covers every row. The seal is a new event in the common device
    /// order, with a source reference even when changes is empty.
    public struct Batch: Equatable, Sendable {
        public enum Quality: Sendable {
            case complete, pollOnly, coalesced, lost, rootChanged, interrupted, uncommitted
        }
        public var from, after: Int
        public var coverage: [Coverage]
        public var changes: [Change]
        public var seal: Stamp
        public var quality: Quality

        public init(from: Int, after: Int, coverage: [Coverage], changes: [Change], seal: Stamp, quality: Quality) {
            self.from = from
            self.after = after
            self.coverage = coverage
            self.changes = changes
            self.seal = seal
            self.quality = quality
        }
    }

    /// A fresh direct read, never decoded from a phone, a directory scan or the
    /// local checkpoint. The issuer rechecks the current volume, root, purpose,
    /// retention and subscription. A restart must reproduce the full history.
    public struct Journal: Equatable, Sendable {
        public var target: Target
        public var root: Root?
        public var volume: UUID
        public var order: Order?
        public var stream: String
        public var checkedAt, retainedUntil: Int
        public var batches: [Batch]

        public init(target: Target, root: Root?, volume: UUID, order: Order?, stream: String, checkedAt: Int,
                    retainedUntil: Int, batches: [Batch]) {
            self.target = target
            self.root = root
            self.volume = volume
            self.order = order
            self.stream = stream
            self.checkedAt = checkedAt
            self.retainedUntil = retainedUntil
            self.batches = batches
        }
    }

    public let device, registration: String
    public let offer: UUID
    public let moveSequence, rows, start, through, sequence: Int
    public let reference: String
    public let first: Stamp?

    private enum Field: String, CodingKey {
        case device, registration, offer, moveSequence = "move_seq", rows, start, through
        case sequence = "seq", reference = "ref", continuous, first
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Field.self)
        try fields.encode(device, forKey: .device)
        try fields.encode(registration, forKey: .registration)
        try fields.encode(offer, forKey: .offer)
        try fields.encode(moveSequence, forKey: .moveSequence)
        try fields.encode(rows, forKey: .rows)
        try fields.encode(start, forKey: .start)
        try fields.encode(through, forKey: .through)
        try fields.encode(sequence, forKey: .sequence)
        try fields.encode(reference, forKey: .reference)
        try fields.encode(true, forKey: .continuous)
        if let first {
            var tuple = fields.nestedUnkeyedContainer(forKey: .first)
            try tuple.encode(first.at)
            try tuple.encode(first.sequence)
            try tuple.encode(first.reference)
        } else {
            try fields.encodeNil(forKey: .first)
        }
    }

    // The checkpoint can detect substitution and replay. It can never supply
    // a watch. Do not persist paths, contents, source IDs or an event history.
    struct Checkpoint: Codable, Equatable {
        let origin, prefix: String
        let count, checkedAt, retainedUntil, ledgerSequence, issuedThrough: Int
        let blocked: Bool
    }

    private static func digest(_ fields: [String]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return Data(SHA256.hash(data: try encoder.encode(fields))).base64EncodedString()
    }

    static func target(_ record: CacheTrialReceipt, fact: CacheTrialLink.Fact, grant: CacheSurvey.Live,
                       book: CacheRecord) throws -> Target? {
        let sample = record.sample, scope = grant.scope, binding = grant.binding
        guard !sample.interrupted, let project = scope.projectBinding,
              let saved = PhoneCacheOffer.returnSource(in: book, id: sample.offer, target: fact.target,
                  revision: scope.revision, registration: scope.registration), saved.scope == scope,
              let volume = saved.receipt.measurement(offer: sample.offer, index: 0)?.before.volume,
              volume.uuidString != "00000000-0000-0000-0000-000000000000" else { return nil }
        let anchor = try digest([
            binding.device, binding.registration, binding.grant, binding.proposal, binding.evidence,
            scope.registration, project, String(scope.revision), saved.root.path, String(saved.root.device),
            String(saved.root.inode), sample.offer.uuidString, fact.target, String(fact.version),
            String(record.proposed.at), String(record.proposed.seq), String(record.moved.at),
            String(record.moved.seq), volume.uuidString, String(sample.allocatedBytes),
            String(fact.measuredAt.bitPattern), String(fact.checkedAt.bitPattern), String(fact.sequence),
            String(fact.idleSeconds), String(fact.current), fact.decision?.rawValue ?? ""
        ])
        var rows: [String] = []
        for (i, item) in saved.receipt.moved.enumerated() {
            guard saved.receipt.measurement(offer: sample.offer, index: i)?.before.volume == volume else { return nil }
            rows.append(try digest([anchor, String(i), item.original, item.trashed, item.fingerprint]))
        }
        guard rows.count == sample.rows, !rows.isEmpty, Set(rows).count == rows.count else { return nil }
        let root = Root(device: saved.root.device, inode: saved.root.inode)
        return Target(root: root, offer: sample.offer, volume: volume, start: record.moved.at,
                      moveSequence: record.moved.seq, rows: rows)
    }

    private static func alias(_ value: String) -> Bool {
        !value.isEmpty && value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            && value.rangeOfCharacter(from: .controlCharacters) == nil && !value.contains("/")
            && !value.contains("\\") && !value.contains("@")
    }

    /// Numeric device order only. Do not inspect any other receipt's file rows.
    /// An issuer needs committed slots on this clock; it cannot number past
    /// events by appending them after a new scan.
    private static func order(_ book: CacheRecord, through: Int, now: Int) -> [Int: Int]? {
        var times: [Int: Int] = [:]
        guard let history = book.hostStamps else { return nil }
        for stamps in history.values {
            let restored = stamps.restored.map { Array($0.values) } ?? []
            for value in [stamps.proposed, stamps.moved].compactMap({ $0 }) + restored {
                guard value.sequence > 0, value.sequence <= through, times[value.sequence] == nil,
                      let at = Int(exactly: value.at.timeIntervalSince1970), (0...now).contains(at) else { return nil }
                times[value.sequence] = at
            }
        }
        return times
    }

    static func verify(_ journal: Journal, target: Target, project: String, record: CacheTrialReceipt,
                       grant: CacheSurvey.Live, book: CacheRecord, previous: Checkpoint?) throws
        -> (CacheTrialWatch?, Checkpoint?) {
        let now = journal.checkedAt, binding = grant.binding
        guard now >= 0, Int(exactly: grant.checkedAt.timeIntervalSince1970.rounded(.down)) == now,
              journal.target == target, alias(journal.stream),
              let common = journal.order, alias(common.issuer), common.device == binding.device,
              common.registration == binding.registration, common.grant == binding.grant,
              common.project == project, common.selection == binding.selection,
              common.moveSequence == target.moveSequence, common.movedAt == target.start,
              common.through >= record.through,
              var times = order(book, through: record.through, now: now),
              times[target.moveSequence] == target.start else { return (nil, nil) }

        // An authenticated expiry is final, including a shortened deadline.
        // Only a refusal marker is needed if an older view reappears.
        guard previous?.blocked != true else { return (nil, nil) }
        if now >= journal.retainedUntil || previous.map({ now >= $0.retainedUntil }) == true {
            return (nil, Checkpoint(origin: "", prefix: "", count: 0, checkedAt: 0, retainedUntil: 0,
                                    ledgerSequence: 0, issuedThrough: 0, blocked: true))
        }
        let origin = try digest([journal.stream, common.issuer] + target.rows)
        var prefix = origin
        func checkpoint(blocked: Bool) -> Checkpoint {
            .init(origin: origin, prefix: prefix, count: journal.batches.count, checkedAt: now,
                  retainedUntil: journal.retainedUntil, ledgerSequence: record.through,
                  issuedThrough: common.through, blocked: blocked)
        }
        if let previous {
            guard now >= previous.checkedAt,
                  journal.retainedUntil <= previous.retainedUntil, record.through >= previous.ledgerSequence,
                  common.through >= previous.issuedThrough, previous.count > 0 else { return (nil, nil) }
            guard previous.origin == origin else { return (nil, checkpoint(blocked: true)) }
        }

        // A confirmed break is permanent for this receipt, even if a shorter
        // history reports it or the original root later reappears.
        if journal.volume != target.volume || (journal.root != nil && journal.root != target.root)
            || journal.batches.contains(where: { $0.quality != .complete && $0.quality != .uncommitted }) {
            return (nil, checkpoint(blocked: true))
        }
        guard journal.root != nil, !journal.batches.isEmpty,
              journal.batches.count >= (previous?.count ?? 0) else { return (nil, nil) }

        var at = target.start, seq = target.moveSequence
        var first: Stamp?
        var references = Set<String>()
        let rows = Set(target.rows)
        let limit = target.start.addingReportingOverflow(86_400)
        guard !limit.overflow else { return (nil, nil) }
        func append(_ stamp: Stamp) -> Bool {
            guard stamp.at >= at, stamp.at <= now, stamp.sequence > seq, stamp.sequence <= common.through,
                  times[stamp.sequence] == nil, alias(stamp.reference),
                  references.insert(stamp.reference).inserted else { return false }
            times[stamp.sequence] = stamp.at
            at = stamp.at
            seq = stamp.sequence
            return true
        }

        for (index, batch) in journal.batches.enumerated() {
            guard batch.quality != .uncommitted else { return (nil, nil) }
            guard batch.quality == .complete, batch.from == at, batch.after == seq,
                  batch.coverage.count == rows.count, Set(batch.coverage.map(\.row)) == rows,
                  batch.coverage.allSatisfy({ $0.from == batch.from && $0.through == batch.seal.at && alias($0.reference) })
            else { return (nil, checkpoint(blocked: true)) }
            for proof in batch.coverage.sorted(by: { $0.row < $1.row }) {
                prefix = try digest([prefix, proof.row, proof.reference])
            }
            // Seals are inclusive. A later batch cannot insert a creation at
            // or before a previously sealed second. At completion the common
            // order alone can distinguish a creation in that same second.
            if index > 0 && (at >= limit.partialValue || batch.seal.at <= at) { return (nil, nil) }
            for event in batch.changes {
                guard rows.contains(event.row), index == 0 || event.stamp.at > batch.from,
                      append(event.stamp) else { return (nil, nil) }
                guard event.kind == .created else { return (nil, checkpoint(blocked: true)) }
                if first == nil { first = event.stamp }
                prefix = try digest([prefix, event.row, String(at), String(seq), event.stamp.reference])
            }
            guard append(batch.seal) else { return (nil, nil) }
            prefix = try digest([prefix, String(at), String(seq), batch.seal.reference])
            if let previous, previous.count == index + 1, previous.prefix != prefix {
                return (nil, checkpoint(blocked: true))
            }
        }
        let ordered = times.sorted { $0.key < $1.key }
        guard zip(ordered, ordered.dropFirst()).allSatisfy({ $0.value <= $1.value }),
              let seal = journal.batches.last?.seal else { return (nil, nil) }
        let watch = Self(device: binding.device, registration: binding.registration, offer: target.offer,
                         moveSequence: target.moveSequence, rows: target.rows.count, start: target.start,
                         through: seal.at, sequence: seal.sequence, reference: seal.reference, first: first)
        return (watch, checkpoint(blocked: false))
    }
}
