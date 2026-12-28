import CryptoKit
import Darwin
import Foundation
import MacLoungeKit

/// One private, read-only C8 lookup for one original C4 answer. The owner authenticates both
/// sources separately and serializes each call with changes to the ledger and revocation.
/// No type here is a wire message. A CacheOutcome, current folder or request ID is not a grant.
public final class CacheFirstAnswer {
    public struct Binding: Equatable, Sendable {
        public var device, registration, phone, grant, user, tag, role, purpose, timer, issuer: String
        public var selection: Int
        public var originMS: Int64

        public init(device: String, registration: String, phone: String, grant: String, user: String,
                    tag: String, role: String, purpose: String, timer: String, issuer: String,
                    selection: Int, originMS: Int64) {
            self.device = device
            self.registration = registration
            self.phone = phone
            self.grant = grant
            self.user = user
            self.tag = tag
            self.role = role
            self.purpose = purpose
            self.timer = timer
            self.issuer = issuer
            self.selection = selection
            self.originMS = originMS
        }
    }

    public struct Card: Equatable, Sendable {
        public var binding: Binding
        public var offer: UUID
        public var target, proposal, id, generation, digest, edition: String

        public init(binding: Binding, offer: UUID, target: String, proposal: String,
                    id: String, generation: String, digest: String, edition: String) {
            self.binding = binding
            self.offer = offer
            self.target = target
            self.proposal = proposal
            self.id = id
            self.generation = generation
            self.digest = digest
            self.edition = edition
        }
    }

    /// The original host publication. It is independent of both the phone and today's receipt.
    public struct Publication: Equatable, Sendable {
        public var card: Card
        public var source: String
        public var proposedAt, seq, expiresMS: Int64

        public init(card: Card, source: String, proposedAt: Int64, seq: Int64, expiresMS: Int64) {
            self.card = card
            self.source = source
            self.proposedAt = proposedAt
            self.seq = seq
            self.expiresMS = expiresMS
        }
    }

    /// The authenticated, saved first answer. The owner must retain the original association,
    /// never attach today's card to an unbound CacheAnswer found during a retry.
    public struct Submission: Equatable, Sendable {
        public var card: Card
        public var source: String
        public var answer: CacheAnswer

        public init(card: Card, source: String, answer: CacheAnswer) {
            self.card = card
            self.source = source
            self.answer = answer
        }
    }

    /// Independent evidence for this exact completed week. rowSHA256 is the trusted owner's
    /// SHA-256 of this offer's original Saved bytes as of the cutoff. Saved alone contains
    /// neither the cutoff nor the time the user chose. Never derive the pin from a live retry.
    public struct Access: Equatable, Sendable {
        var original: Publication
        var phone: Submission
        var request: String
        var rowSHA256: Data
        var scope: PhoneCacheOffer.Scope
        var fromUTC, asOfUTC, through: Int64
        var authorizedFromMS, authorizedUntilMS, retainedUntilMS: Int64
        var active, shared, cacheShared, mayDecide, mayMeasure, mayRetain, complete: Bool

        public init?(original: Publication, phone: Submission, request: String, rowSHA256: Data,
                     live: PhoneCacheDesk.Live?, root: URL, fromUTC: Int64, asOfUTC: Int64, through: Int64,
                     authorizedFromMS: Int64, authorizedUntilMS: Int64, retainedUntilMS: Int64,
                     active: Bool, shared: Bool, cacheShared: Bool, mayDecide: Bool, mayMeasure: Bool,
                     mayRetain: Bool, complete: Bool) {
            guard root.isFileURL, let scope = live?.scope(root), scope.projectBinding?.isEmpty == false else { return nil }
            self.original = original
            self.phone = phone
            self.request = request
            self.rowSHA256 = rowSHA256
            self.scope = scope
            self.fromUTC = fromUTC
            self.asOfUTC = asOfUTC
            self.through = through
            self.authorizedFromMS = authorizedFromMS
            self.authorizedUntilMS = authorizedUntilMS
            self.retainedUntilMS = retainedUntilMS
            self.active = active
            self.shared = shared
            self.cacheShared = cacheShared
            self.mayDecide = mayDecide
            self.mayMeasure = mayMeasure
            self.mayRetain = mayRetain
            self.complete = complete
        }

        fileprivate var valid: Bool {
            let c = original.card, b = c.binding, answer = phone.answer
            let aliases = [b.device, b.registration, b.phone, b.grant, b.user, b.tag, b.role, b.timer,
                           b.issuer, c.proposal, c.id, c.generation, c.digest, c.edition, original.source, request]
            guard active, shared, cacheShared, mayDecide, mayMeasure, mayRetain, complete,
                  b.purpose == "weekly", b.selection >= 0, b.selection < Int.max,
                  aliases.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy {
                      (33...126).contains($0) && $0 != 47 && $0 != 92 && $0 != 64
                  }}),
                  let raw = Data(base64Encoded: c.target), raw.count == 32, raw.base64EncodedString() == c.target,
                  rowSHA256.count == 32, scope.registration == b.tag, scope.revision == b.selection,
                  scope.projectBinding?.isEmpty == false, phone.card == c, phone.source == original.source,
                  answer.offer == c.offer, answer.target == c.target, answer.revision == b.selection,
                  [b.originMS, authorizedFromMS, authorizedUntilMS, retainedUntilMS, original.expiresMS, through]
                    .allSatisfy({ $0 >= 0 && $0 < Int64.max }),
                  fromUTC >= 0, fromUTC <= Int64.max / 1_000 - 604_800,
                  asOfUTC >= fromUTC + 604_800, asOfUTC <= Int64.max / 1_000,
                  authorizedFromMS <= asOfUTC * 1_000,
                  asOfUTC * 1_000 < min(authorizedUntilMS, retainedUntilMS),
                  original.seq > 0, original.seq <= through, original.proposedAt >= 0,
                  original.proposedAt <= asOfUTC, original.proposedAt * 1_000 < original.expiresMS else { return false }
            return true
        }

        fileprivate func agrees(_ observed: Observation) -> Bool {
            let b = original.card.binding
            func valid(_ p: Point) -> Bool {
                p.timer == b.timer && p.utcMS >= b.originMS && p.utcMS - b.originMS == p.uptimeMS
                    && p.utcMS >= max(original.proposedAt * 1_000, authorizedFromMS)
                    && p.utcMS < original.expiresMS && p.seq > original.seq && p.seq <= through
            }
            guard observed.card == original.card, observed.source == original.source,
                  observed.rejected != phone.answer.approve, valid(observed.saved),
                  (fromUTC * 1_000..<(fromUTC + 604_800) * 1_000).contains(observed.saved.utcMS) else { return false }
            guard let first = observed.first else { return true }
            return valid(first) && first.seq < observed.saved.seq && first.utcMS <= observed.saved.utcMS
        }
    }

    public struct Point: Equatable, Sendable {
        public var timer: String
        public var utcMS, uptimeMS, seq: Int64

        public init(timer: String, utcMS: Int64, uptimeMS: Int64, seq: Int64) {
            self.timer = timer
            self.utcMS = utcMS
            self.uptimeMS = uptimeMS
            self.seq = seq
        }
    }

    public struct Observation: Equatable, Sendable {
        public var card: Card
        public var source: String
        public var first: Point?
        public var saved: Point
        public var rejected: Bool

        public init(card: Card, source: String, first: Point?, saved: Point, rejected: Bool) {
            self.card = card
            self.source = source
            self.first = first
            self.saved = saved
            self.rejected = rejected
        }
    }

    /// Only the first explicit choice. No move, remaining state, space gained or decision time.
    public struct Confirmation: Equatable, Sendable {
        public enum Result: Sendable { case kept, accepted }
        public let card: Card
        public let source: String
        public let asOfUTC: Int64
        public let original: CacheAnswer
        public let result: Result
    }

    private var expected: Access?
    private var observation: Observation?
    private var lastMS: Int64?
    private var reading = false

    public init?(expected: Access?) {
        guard let expected, expected.valid else { return nil }
        self.expected = expected
    }

    /// The owner also calls this on withdrawal, replacement or expiry without another read.
    public func invalidate() {
        expected = nil
        observation = nil
        lastMS = nil
    }

    /// First supply the Mac confirmation to PhoneCacheTime.read. That call itself must verify
    /// the same answer twice before it can yield the phone's original display and save points.
    public func read(ledger: CacheLedger, current: () -> Access?, clock: () -> Int64?) -> Confirmation? {
        verify(observation, ledger: ledger, current: current, clock: clock)
    }

    /// Reopen and check the same original against the independently authenticated phone points.
    /// Missing display time stays missing. This method neither creates a point nor adds a duration.
    public func match(_ phone: Observation?, ledger: CacheLedger, current: () -> Access?,
                      clock: () -> Int64?) -> Confirmation? {
        guard let phone, observation == nil || observation == phone else { invalidate(); return nil }
        guard let result = verify(phone, ledger: ledger, current: current, clock: clock) else { return nil }
        observation = phone
        return result
    }

    // Only the original opaque bytes are needed here. Private Saved decoding stays in C4.
    private struct Rows: Decodable { let phoneResults: [String: Data] }

    // Also reject a replaced or rewritten ledger whose contents appear unchanged at the end.
    // These local file attributes are never used as a source ID, a timestamp or an authorization.
    private struct FileVersion: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let changed, nanos: Int

        init?(_ location: URL) {
            var info = stat()
            guard lstat(location.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            changed = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    private func verify(_ phone: Observation?, ledger: CacheLedger, current: () -> Access?,
                        clock: () -> Int64?) -> Confirmation? {
        guard !reading, let pinned = expected, ledger.url.isFileURL else { invalidate(); return nil }
        reading = true
        var confirmed = false
        defer {
            reading = false
            if !confirmed { invalidate() }
        }
        var version: FileVersion?
        func currentTime() -> Bool {
            guard expected != nil, let now = clock(), now >= max(lastMS ?? 0, pinned.asOfUTC * 1_000),
                  now < min(pinned.authorizedUntilMS, pinned.retainedUntilMS), expected != nil else { return false }
            lastMS = now
            return true
        }
        func authorized() -> Bool {
            guard currentTime(), current() == pinned, expected != nil else { return false }
            if let version, FileVersion(ledger.url) != version { return false }
            return true
        }
        let answer = pinned.phone.answer, key = answer.offer.uuidString
        guard phone.map(pinned.agrees) ?? true, authorized(),
              let original = FileVersion(ledger.url),
              let root = PhoneCacheOffer.Root(pinned.scope.root) else { return nil }
        version = original
        guard let bytes = try? Data(contentsOf: ledger.url),
              let row = (try? JSONDecoder().decode(Rows.self, from: bytes))?.phoneResults[key],
              Data(SHA256.hash(data: row)) == pinned.rowSHA256, authorized(),
              let record = try? ledger.read(), authorized() else { return nil }

        var recovery = false
        let replay = PhoneCacheOffer.replay(id: answer.offer, target: answer.target,
            registration: pinned.scope.registration, revision: answer.revision, approve: answer.approve,
            current: { authorized() ? pinned.scope : nil }, ledger: ledger, recovery: { _ in recovery = true })
        guard !recovery, authorized() else { return nil }
        let result: Confirmation.Result
        switch replay {
        case .success(nil)?:
            guard !answer.approve, record.hostStamps?[key] == nil, record.phoneReturns?[key] == nil,
                  PhoneCacheOffer.recordedPlan(in: record, id: answer.offer) == nil else { return nil }
            result = .kept
        case let .success(receipt?)?:
            guard answer.approve, let saved = PhoneCacheOffer.returnSource(in: record, id: answer.offer,
                    target: answer.target, revision: answer.revision, registration: pinned.scope.registration),
                  saved.scope == pinned.scope, saved.receipt == receipt,
                  Self.consistent(receipt, in: record, access: pinned, saved: phone?.saved) else { return nil }
            // D2 returns and D3 choices do not rewrite the original affirmative answer.
            result = .accepted
        case .failure?, nil:
            return nil
        }
        guard authorized(), let after = try? Data(contentsOf: ledger.url), bytes == after,
              currentTime(), FileVersion(ledger.url) == original,
              PhoneCacheOffer.Root(pinned.scope.root) == root else { return nil }
        confirmed = true
        return Confirmation(card: pinned.original.card, source: pinned.original.source,
                            asOfUTC: pinned.asOfUTC, original: answer, result: result)
    }

    private static func consistent(_ receipt: CacheReceipt, in record: CacheRecord, access: Access,
                                   saved: Point?) -> Bool {
        let p = access.original, at = receipt.at.timeIntervalSince1970
        guard !receipt.cache.isEmpty, receipt.allocated >= 0,
              receipt.moved.allSatisfy({ !$0.original.isEmpty && !$0.trashed.isEmpty
                  && $0.original != $0.trashed && !$0.fingerprint.isEmpty }),
              at.isFinite, at >= Double(p.proposedAt), at <= Double(access.asOfUTC),
              saved.map({ Double($0.utcMS) / 1_000 <= at }) ?? true else { return false }
        // The independent publication and cutoff pin are mandatory. Optional C4 host stamps
        // may corroborate them, but cannot backfill the phone's missing time or sequence.
        guard let stamps = record.hostStamps?[p.card.offer.uuidString] else { return true }
        if let proposal = stamps.proposed {
            guard proposal.sequence == p.seq, Int64(exactly: proposal.at.timeIntervalSince1970) == p.proposedAt,
                  let through = record.hostSequence, proposal.sequence <= through else { return false }
        }
        if let moved = stamps.moved {
            guard let time = Int64(exactly: moved.at.timeIntervalSince1970),
                  time >= p.proposedAt, time <= access.asOfUTC, at < Double(time) + 1,
                  let through = record.hostSequence, moved.sequence <= through,
                  moved.sequence > p.seq, moved.sequence <= access.through else { return false }
            if let saved, saved.seq >= moved.sequence || saved.utcMS > time * 1_000 { return false }
        }
        return true
    }
}
