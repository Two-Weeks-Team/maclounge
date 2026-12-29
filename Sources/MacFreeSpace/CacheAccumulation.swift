import Foundation

/// Local projection of one complete, already classified reading. No scan, approval or move.
/// Persist the device cursors with the host's proposals. Never use phone input as evidence.
public struct CacheAccumulation: Codable, Sendable {
    public struct Reading: Equatable, Sendable {
        public let deviceID: String
        public let sequence: UInt64
        public let measuredAt: Date
        public let scope: PhoneCacheOffer.Scope

        public init(deviceID: String, sequence: UInt64, measuredAt: Date, scope: PhoneCacheOffer.Scope) {
            self.deviceID = deviceID
            self.sequence = sequence
            self.measuredAt = measuredAt
            self.scope = scope
        }
    }

    /// Only attach a candidate from CacheReview.candidates with the phone's exclusion check.
    /// For protected or unrecognized material leave it nil. Unknown activity or reproducibility
    /// cannot be inferred from a signature. The reference must attest to this exact observation.
    public struct Observation: Equatable, Sendable {
        let reading: Reading
        let id: String
        let candidate: CacheCandidate?
        let evidenceRef: String?
        let idle, reproducible: Bool?

        public init(reading: Reading, id: String, candidate: CacheCandidate?, evidenceRef: String?,
                    idle: Bool?, reproducible: Bool?) {
            self.reading = reading
            self.id = id
            self.candidate = candidate
            self.evidenceRef = evidenceRef
            self.idle = idle
            self.reproducible = reproducible
        }
    }

    public struct Proposal: Codable, Equatable, Sendable {
        public struct Item: Codable, Equatable, Sendable {
            public let id, evidenceRef: String
            public let tool: BuildCache.Tool
            public let part: BuildCache.Part
            public let allocatedBytes: Int64
        }

        public let deviceID: String
        public let sequence: UInt64
        public let measuredAt: Date
        public let items: [Item]
        /// Current allocation only. This says nothing about reclaimed space.
        public let allocatedBytes: Int64
    }

    private var through: [String: UInt64] = [:]
    public init() {}

    /// Pass nil unless the accumulation rule independently confirmed this reading.
    /// current returns the latest authorized reading or nil after a scope or permission change.
    public mutating func propose(_ rows: [Observation], confirmed: Reading?,
                                 current: () -> Reading?) -> Proposal? {
        guard let stamp = confirmed, Self.alias(stamp.deviceID), stamp.measuredAt.timeIntervalSince1970.isFinite,
              stamp.scope.root.isFileURL, Self.present(stamp.scope.registration), stamp.scope.revision >= 0,
              through[stamp.deviceID].map({ $0 < stamp.sequence }) ?? true,
              current() == stamp, rows.allSatisfy({ $0.reading == stamp }) else { return nil }

        let groups = Dictionary(grouping: rows, by: \.id)
        let excluded = Self.conflicts(groups)
        var items = [Proposal.Item]()
        var total: Int64 = 0
        for id in groups.keys.sorted() where !excluded.contains(id) {
            guard let row = groups[id]?.first, Self.alias(id),
                  row.idle == true, row.reproducible == true,
                  let ref = row.evidenceRef, Self.alias(ref),
                  let candidate = row.candidate, candidate.status == .ready else { continue }
            let cache = candidate.cache
            let root = stamp.scope.root.path
            guard cache.home == root || cache.home.hasPrefix(root + "/"),
                  !cache.items.isEmpty, cache.items.count == cache.folders.count,
                  Set(cache.folders).count == cache.folders.count,
                  cache.folders.allSatisfy({ path in
                      path.hasPrefix(cache.home + "/") && !path.contains("//") &&
                          !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
                  }),
                  Set(cache.items.map(\.fingerprint)).count == cache.items.count,
                  cache.items.allSatisfy({ $0.kind == .other && !$0.shared && $0.allocated >= 0 &&
                      Self.present($0.fingerprint) && $0.modified > .distantPast && $0.modified <= stamp.measuredAt })
            else { continue }
            var bytes: Int64 = 0
            for file in cache.items {
                let (sum, overflow) = bytes.addingReportingOverflow(file.allocated)
                guard !overflow else { return nil }
                bytes = sum
            }
            let (sum, overflow) = total.addingReportingOverflow(bytes)
            guard !overflow else { return nil }
            total = sum
            items.append(.init(id: id, evidenceRef: ref, tool: cache.tool, part: cache.part, allocatedBytes: bytes))
        }
        guard !items.isEmpty, current() == stamp else { return nil }
        through[stamp.deviceID] = stamp.sequence
        return Proposal(deviceID: stamp.deviceID, sequence: stamp.sequence, measuredAt: stamp.measuredAt,
                        items: items, allocatedBytes: total)
    }

    // Check conflicts before filtering. A keep or missing evidence for the same ID
    // must invalidate it even when the ready observation arrived first.
    private static func conflicts(_ groups: [String: [Observation]]) -> Set<String> {
        var excluded = Set<String>()
        var folders = [String: String]()
        var references = [String: String]()
        var fingerprints = [String: String]()
        func bind(_ key: String, _ id: String, in index: inout [String: String]) {
            if let prior = index.updateValue(id, forKey: key), prior != id {
                excluded.formUnion([prior, id])
            }
        }
        for (id, group) in groups {
            if group.contains(where: { $0 != group[0] }) { excluded.insert(id) }
            for row in group {
                if let ref = row.evidenceRef { bind(ref, id, in: &references) }
                guard let cache = row.candidate?.cache else { continue }
                for path in cache.folders { bind(path, id, in: &folders) }
                for item in cache.items { bind(item.fingerprint, id, in: &fingerprints) }
            }
        }
        // A parent and a child would count the same blocks even under distinct aliases.
        for (folder, id) in folders {
            for i in folder.indices where folder[i] == "/" {
                if let prior = folders[String(folder[..<i])] { excluded.formUnion([prior, id]) }
            }
        }

        return excluded
    }

    private static func present(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func alias(_ value: String) -> Bool {
        !value.isEmpty && !value.contains("/") && !value.contains(where: \.isWhitespace)
    }
}
