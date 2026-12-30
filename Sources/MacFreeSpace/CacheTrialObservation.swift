import CryptoKit
import Foundation
import MacLoungeKit

extension CacheTrialLink {
    /// Local provenance of the particular survey. Never use a past decision
    /// as a command to start, extend or roll back a trial.
    public struct Original: Sendable {
        public enum Phase: Sendable { case baseline, trial, pending, keep, rollback }
        public let phase: Phase
        public let measuredAt, checkedAt: TimeInterval
        public let proposalSeq, idleSeconds, days, version, current, sequence: Int

        init(_ fact: Fact) {
            switch fact.decision {
            case .keep: phase = .keep
            case .rollback: phase = .rollback
            case nil where fact.current == 1: phase = .baseline
            case nil where fact.version == 1: phase = .pending
            case nil: phase = .trial
            }
            measuredAt = fact.measuredAt
            checkedAt = fact.checkedAt
            proposalSeq = fact.proposalSeq
            idleSeconds = fact.idleSeconds
            days = fact.days
            version = fact.version
            current = fact.current
            sequence = fact.sequence
        }
    }

    /// One local cache_trial_host.Entry. A complete move manifest remains
    /// a separate obligation of the host.
    public struct Entry: Encodable, Sendable {
        /// Available locally only and deliberately omitted from the encoded Entry.
        public let original: Original
        /// Local correlation only. A target obtained later cannot backfill gaps.
        public let watchTarget: CacheTrialWatch.Target?
        public let watch: CacheTrialWatch?
        let device, registration, grant: String
        let audit: CacheSurvey.Audit
        let record: CacheTrialReceipt

        private enum CodingKeys: String, CodingKey { case device, registration, grant, audit, record, watch }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(device, forKey: .device)
            try values.encode(registration, forKey: .registration)
            try values.encode(grant, forKey: .grant)
            try values.encode(audit, forKey: .audit)
            try values.encode(record, forKey: .record)
            try values.encode(watch, forKey: .watch)
        }
    }

    /// Keep nil decisions distinct from missing evidence. CacheSurvey validates
    /// both the decision and the actual survey version against the host binding.
    struct Terms: Decodable {
        enum Decision: String, Codable { case keep, rollback }
        let decision: Decision?
        let days: Int

        private enum Keys: String, CodingKey { case end, decision, survey }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            guard values.contains(.end), values.contains(.decision) else { throw Hold.projection }
            decision = try values.decodeIfPresent(Decision.self, forKey: .decision)
            days = try values.decode(CacheSurveyRule.self, forKey: .survey).days
        }
    }

    /// One local sidecar per original UUID. Only opaque dependencies and
    /// numeric provenance are retained. A saved fact alone is never a sample.
    struct Fact: Codable {
        let offer: UUID
        let target: String
        let selectionRevision, proposedAt, proposalSeq, version, idleSeconds: Int
        let allocatedBytes: Int64
        let measuredAt, checkedAt: TimeInterval
        let days, current, sequence: Int
        let decision: Terms.Decision?
        private var match: String?

        init(_ audit: CacheSurvey.Audit, proposal: PhoneCacheDesk.Proposal,
             terms: Terms, grant: CacheSurvey.Live) throws {
            offer = audit.offer
            target = proposal.target
            selectionRevision = audit.selectionRevision
            proposedAt = audit.proposedAt
            proposalSeq = audit.proposalSeq
            version = audit.version
            idleSeconds = audit.idleSeconds
            allocatedBytes = audit.allocatedBytes
            measuredAt = proposal.stamp.at.timeIntervalSince1970
            checkedAt = grant.checkedAt.timeIntervalSince1970
            days = terms.days
            current = grant.binding.current
            sequence = grant.binding.sequence
            decision = terms.decision
            match = try digest(grant)
        }

        /// Correlation and corruption check only. Authorization is always live.
        /// The service may have advanced since this offer, but the original
        /// selection, epoch, proposal and evidence must still be the same.
        private func digest(_ grant: CacheSurvey.Live) throws -> String {
            let b = grant.binding
            guard let project = grant.scope.projectBinding else { throw Hold.authority }
            let context = [grant.scope.registration, project, b.device, b.registration, b.grant,
                           String(b.selection), b.proposal, b.evidence]
            var copy = self
            copy.match = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let bytes = try encoder.encode(context) + encoder.encode(copy)
            return Data(SHA256.hash(data: bytes)).base64EncodedString()
        }

        func original(_ grant: CacheSurvey.Live, id: UUID) throws -> CacheSurvey.Audit? {
            guard offer == id, selectionRevision == grant.scope.revision,
                  grant.binding.sequence >= sequence,
                  grant.binding.sequence != sequence || grant.binding.current == current,
                  match == (try digest(grant)), checkedAt >= measuredAt,
                  checkedAt <= grant.checkedAt.timeIntervalSince1970,
                  Int(exactly: measuredAt.rounded(.down)) == proposedAt,
                  (version == 1 && days == 7) || (version == 2 && days == 3),
                  idleSeconds >= days * 86_400 else { return nil }
            return .init(offer: offer, selectionRevision: selectionRevision, proposedAt: proposedAt,
                         proposalSeq: proposalSeq, version: version, allocatedBytes: allocatedBytes,
                         idleSeconds: idleSeconds)
        }
    }

    func file(_ id: UUID) throws -> DurableFile {
        guard directory.isFileURL else { throw Hold.storage }
        return DurableFile(url: directory.appendingPathComponent(id.uuidString + ".json"))
    }

    /// Supply this desk's C6 survey, C4 ledger and current host time. Read on
    /// the same serialized host as consent changes. Never use a cached row as
    /// evidence of current authority, a watch or permission to act.
    public func entry(offer: UUID, project: String, survey: CacheSurvey, ledger: CacheLedger,
                      at time: Date) -> Result<Entry, Hold> {
        entry(offer: offer, project: project, survey: survey, ledger: ledger, at: time, watching: nil)
    }

    /// The optional source reads committed, authenticated history for this
    /// exact offer. It never starts a filesystem scan. Serialize with consent.
    public func entry(offer: UUID, project: String, survey: CacheSurvey, ledger: CacheLedger,
                      at time: Date, watching read: CacheTrialWatch.Source?) -> Result<Entry, Hold> {
        guard time.timeIntervalSince1970.isFinite,
              let initial = authorized(.observe, project: project, survey: survey, at: time) else {
            return .failure(.authority)
        }
        var authorizedThroughout = true
        func currentScope() -> PhoneCacheOffer.Scope? {
            guard authorizedThroughout, let latest = authorized(.observe, project: project, survey: survey, at: time),
                  latest.scope == initial.scope, latest.binding == initial.binding else {
                authorizedThroughout = false
                return nil
            }
            return latest.scope
        }
        do {
            let file = try file(offer)
            guard let bytes = try file.read() else { return .failure(.unpublished) }
            let fact = try JSONDecoder().decode(Fact.self, from: bytes)
            guard let audit = try fact.original(initial, id: offer) else { return .failure(.changed) }
            let book = try ledger.read()
            guard let record = book.trialReceipt(offer: offer, target: fact.target, current: currentScope)
            else { return .failure(authorizedThroughout ? .noCompleteMove : .authority) }
            guard record.proposed.seq == audit.proposalSeq, record.proposed.at == audit.proposedAt,
                  record.sample.allocatedBytes == audit.allocatedBytes,
                  Double(record.moved.at) >= fact.checkedAt.rounded(.down),
                  Double(record.moved.at) <= time.timeIntervalSince1970,
                  try ledger.read() == book, try file.read() == bytes else { return .failure(.changed) }
            guard currentScope() != nil else { return .failure(.authority) }
            let target = try CacheTrialWatch.target(record, fact: fact, grant: initial, book: book)
            var watch: CacheTrialWatch?
            if let target, let read {
                let original = try read(offer)
                guard currentScope() != nil else { return .failure(.authority) }
                if let original {
                    let output = DurableFile(url: directory.appendingPathComponent("Watch")
                        .appendingPathComponent(offer.uuidString + ".json"))
                    var expected = try output.read()
                    let prior = try expected.map { try JSONDecoder().decode(CacheTrialWatch.Checkpoint.self, from: $0) }
                    let (value, next) = try CacheTrialWatch.verify(original, target: target, project: project,
                                                                  record: record, grant: initial, book: book,
                                                                  previous: prior)
                    guard try ledger.read() == book, try file.read() == bytes else { return .failure(.changed) }
                    guard currentScope() != nil else { return .failure(.authority) }
                    if let next, prior != next {
                        let data = try JSONEncoder().encode(next)
                        try output.write(data, permissions: 0o600)
                        expected = data
                    }
                    guard try read(offer) == original else { return .failure(.changed) }
                    guard currentScope() != nil else { return .failure(.authority) }
                    guard try output.read() == expected else { return .failure(.storage) }
                    watch = value
                }
                guard currentScope() != nil else { return .failure(.authority) }
                guard try ledger.read() == book, try file.read() == bytes else { return .failure(.changed) }
                guard currentScope() != nil else { return .failure(.authority) }
            }
            let b = initial.binding
            return .success(Entry(original: Original(fact), watchTarget: target, watch: watch, device: b.device,
                                  registration: b.registration, grant: b.grant, audit: audit, record: record))
        } catch { return .failure(.storage) }
    }
}
