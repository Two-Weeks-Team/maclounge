import Foundation
import CryptoKit
import MacLoungeKit

/// A passive consumer of one already authorized, complete C4 review per sequence.
/// Opt in only for the first POC comparison. The host supplies facts and live consent. No survey starts here.
public struct CacheCandidateSource: Sendable {
    public struct Stamp: Sendable, Equatable {
        public let reading: CacheAccumulation.Reading
        public let volume, consentEpoch: UUID
        public let ruleRevision: String

        public init(reading: CacheAccumulation.Reading, volume: UUID, consentEpoch: UUID, ruleRevision: String) {
            self.reading = reading
            self.volume = volume
            self.consentEpoch = consentEpoch
            self.ruleRevision = ruleRevision
        }
    }

    /// Facts for one project and volume. project is an opaque ID, projectPath is
    /// the local match for each row. Sequence includes skipped/incomplete reviews.
    /// Unknown item evidence stays nil. Neither a pressure alert nor .ready proves accumulation.
    public struct Survey: Sendable {
        let stamp: Stamp
        let reference, project, projectPath: String
        let capacity: UInt64?
        let complete: Bool
        let rows: [(volume: UUID?, observation: CacheAccumulation.Observation)]

        public init(stamp: Stamp, reference: String, project: String, projectPath: String,
                    capacity: UInt64?, complete: Bool,
                    rows: [(volume: UUID?, observation: CacheAccumulation.Observation)]) {
            self.stamp = stamp
            self.reference = reference
            self.project = project
            self.projectPath = projectPath
            self.capacity = capacity
            self.complete = complete
            self.rows = rows
        }
    }

    private struct Window: Codable {
        let binding: Data
        let sequence: UInt64
        let time: Date
        let reference: String
        let high: Bool?
        let openingReferences: [String]
        let open: Bool
        let incident: UUID?
    }

    // Local aliases only. Never persist paths or registration values.
    private static func digest(_ fields: [String]) throws -> Data {
        Data(SHA256.hash(data: try JSONEncoder().encode(fields)))
    }

    private static let lock = NSLock()
    private let file: DurableFile
    private let current: @Sendable (PhoneCacheOffer.Scope, Date) -> Stamp?
    private let survey: @Sendable (Stamp, [CacheCandidate]) -> Survey?

    /// Use a dedicated file stable across relaunches. Both callbacks read local snapshots
    /// only. Return nil for missing authority, time, revision or evidence. Never mint
    /// another sequence for the same review or reuse an epoch after revocation.
    public init(file: DurableFile, current: @escaping @Sendable (PhoneCacheOffer.Scope, Date) -> Stamp?,
                survey: @escaping @Sendable (Stamp, [CacheCandidate]) -> Survey?) {
        self.file = file
        self.current = current
        self.survey = survey
    }

    func start(_ scope: PhoneCacheOffer.Scope, at time: Date) -> Stamp? {
        guard let s = current(scope, time), s.reading.scope == scope, s.reading.measuredAt == time,
              time.timeIntervalSince1970.isFinite, CacheAccumulation.alias(s.ruleRevision),
              s.volume.uuidString != "00000000-0000-0000-0000-000000000000",
              s.consentEpoch.uuidString != "00000000-0000-0000-0000-000000000000" else { return nil }
        return s
    }

    /// Single Mac process. Never deliver an unsaved proposal or rebuild a broken cursor.
    func record(_ candidates: [CacheCandidate], for stamp: Stamp, asked: BuildCache? = nil,
                present: (UUID, CacheAccumulation.Proposal, Bool) -> Void = { _, _, _ in },
                selected: () -> Bool) throws -> CacheAccumulation.Proposal? {
        let reading = stamp.reading
        func live() -> Bool {
            selected() && start(reading.scope, at: reading.measuredAt) == stamp
        }
        guard live(), let proof = survey(stamp, candidates), proof.stamp == stamp,
              proof.complete, let capacity = proof.capacity, capacity > 0,
              CacheAccumulation.alias(proof.project), CacheAccumulation.alias(proof.reference),
              proof.projectPath.hasPrefix("/"), proof.rows.count == candidates.count, CacheAccumulation.alias(reading.deviceID),
              reading.scope.root.isFileURL, !reading.scope.registration.isEmpty, reading.scope.revision >= 0 else { return nil }

        for (candidate, evidence) in zip(candidates, proof.rows) {
            if case let .keep(reasons) = candidate.status {
                // C4 marks both unknown and busy as activeWork.
                guard !reasons.isEmpty, !reasons.contains(.unchecked),
                      !reasons.contains(.activeWork) || evidence.observation.idle == false else { return nil }
            }
            guard candidate.cache.project == proof.projectPath, evidence.volume == stamp.volume,
                  evidence.observation.reading == reading, evidence.observation.candidate == candidate,
                  PhoneCacheDesk.unprotected(home: candidate.cache.home, project: candidate.cache.project)
            else { return nil }
        }

        // Do not mistake an unproved, conflicting or overflowing ready row for recovery.
        var projection = CacheAccumulation()
        let result = projection.propose(proof.rows.map(\.observation), confirmed: reading,
                                        current: { live() ? reading : nil })
        let ready = proof.rows.filter { $0.observation.candidate?.status == .ready }
        guard Set(ready.map { $0.observation.id }) == Set(result?.items.map(\.id) ?? []) else { return nil }
        let bytes = UInt64(result?.allocatedBytes ?? 0)
        guard bytes <= capacity else { return nil }
        let high = bytes >= capacity / 100 + (capacity % 100 == 0 ? 0 : 1)
        let scope = reading.scope
        let key = try Self.digest([reading.deviceID, proof.project]).base64EncodedString()
        let binding = try Self.digest([stamp.volume.uuidString, stamp.consentEpoch.uuidString,
            stamp.ruleRevision, scope.registration, scope.root.path, proof.projectPath, String(scope.revision)])
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var saved = try file.read().map { try JSONDecoder().decode([String: Window].self, from: $0) } ?? [:]
        let prior = saved[key]
        guard live(), prior.map({ reading.sequence > $0.sequence }) ?? true else { return nil }
        let same = prior?.binding == binding
        var open = same && prior?.open == true
        var incident = open ? prior?.incident : nil
        var references = open ? prior?.openingReferences ?? [] : []
        let time = reading.measuredAt
        let valid = !references.contains(proof.reference)
            && (prior.map { time > $0.time && proof.reference != $0.reference } ?? true)
        var publish = false
        if let prior, same, valid, reading.sequence - prior.sequence == 1, prior.high == high {
            if !high {
                open = false
                incident = nil
                references = []
            } else if !open, time.timeIntervalSince(prior.time) >= PhoneCacheDesk.searchPause {
                open = true
                references = [prior.reference, proof.reference]
                incident = UUID()
                publish = true
            }
        }
        saved[key] = Window(binding: binding, sequence: reading.sequence, time: max(time, prior?.time ?? time),
                            reference: proof.reference, high: valid ? high : nil,
                            openingReferences: references, open: open, incident: incident)
        try file.write(JSONEncoder().encode(saved), permissions: 0o600)
        guard open, valid, let incident, let result, live() else { return nil }
        let overlap = asked.map { item in
            ready.contains { row in
                guard let cache = row.observation.candidate?.cache else { return false }
                return !Set(item.folders).isDisjoint(with: cache.folders)
            }
        } ?? false
        present(incident, result, overlap)
        return publish && !overlap ? result : nil
    }
}
