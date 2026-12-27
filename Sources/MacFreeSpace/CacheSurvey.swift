import CryptoKit
import Foundation
import MacLoungeKit

/// One local cursor per selected project. The existing C4 worker calls begin
/// before its walk, even if that walk later fails. No second search or approval.
public final class CacheSurvey: @unchecked Sendable {
    private struct Book: Codable {
        var device = UUID()
        var epoch = UUID()
        var selection: String?
        var sequences = [String: UInt64]()
    }
    private let lock = NSLock()
    private let file, windows: DurableFile
    private let volume: @Sendable (URL) -> UUID?
    private var book: Book?
    private var live: PhoneCacheDesk.Live?
    private var disk: UUID?
    private var size: UInt64?
    private var notice: WorkNotice?
    private var observed: Date?
    private var disabled = false

    public convenience init(file: DurableFile, windows: DurableFile) {
        self.init(file: file, windows: windows, volume: { CacheSystemMeasure.IO().volume($0) })
    }

    init(file: DurableFile, windows: DurableFile, volume: @escaping @Sendable (URL) -> UUID?) {
        self.file = file
        self.windows = windows
        self.volume = volume
    }

    private static func id(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // The phone receives no paths, fingerprints or registration identifiers.
    public func jobScope(project: String) -> JobStateAdvice.Scope? {
        lock.withLock {
            guard !disabled, let book, let live, let path = live.folders[project],
                  live.scope(URL(fileURLWithPath: path))?.projectBinding != nil else { return nil }
            return .init(deviceID: book.device.uuidString, project: project, grant: book.epoch.uuidString)
        }
    }

    public func current(at time: Date) -> WorkNotice? {
        lock.withLock {
            guard let observed, time >= observed,
                  time.timeIntervalSince(observed) < PhoneCacheDesk.searchPause else { return nil }
            return notice
        }
    }

    public func sample(volume: UUID?, capacity: UInt64?) {
        lock.withLock {
            if disk != volume || size != capacity { notice = nil }
            disk = volume
            size = capacity
        }
    }

    private func persist(_ next: Book) throws {
        try file.write(JSONEncoder().encode(next), permissions: 0o600)
        book = next
    }

    /// Called on an actual change of sharing, not on a transient disconnection.
    func update(_ value: PhoneCacheDesk.Live?) {
        lock.withLock {
            guard !disabled, live != value || book == nil else { return }
            notice = nil
            live = value
            do {
                var next = try book ?? file.read().map { try JSONDecoder().decode(Book.self, from: $0) } ?? Book()
                let selection = value.map { live in
                    let projects = live.folders.values.sorted().map {
                        live.scope(URL(fileURLWithPath: $0))?.projectBinding ?? ""
                    }
                    return Self.id(([live.registration, String(live.revision)] + projects).joined(separator: "|"))
                }
                if next.selection != selection {
                    next.selection = selection
                    next.epoch = UUID()
                    try persist(next)
                } else { book = next }
            } catch { disabled = true }
        }
    }

    struct Ticket: Sendable {
        let project: String
        let selection: PhoneCacheOffer.Scope
        let root: PhoneCacheOffer.Root
        let stamp: CacheCandidateSource.Stamp
        let capacity: UInt64
    }

    func begin(_ scope: PhoneCacheOffer.Scope, at time: Date) -> Ticket? {
        lock.withLock {
            guard !disabled, var next = book, live?.scope(scope.root) == scope,
                  let binding = scope.projectBinding, !binding.isEmpty else { return nil }
            notice = nil
            let project = Self.id(binding)
            let prior = next.sequences[project] ?? 0
            guard prior < UInt64.max else { return nil }
            next.sequences[project] = prior + 1
            do { try persist(next) } catch { disabled = true; return nil }
            guard let disk, let size, size > 0, volume(scope.root) == disk else { return nil }
            // Match C4's real directory (e.g. /private/var) while retaining the
            // user's exact selection for every permission check and phone ID.
            guard let root = PhoneCacheOffer.Root(scope.root) else { return nil }
            let physical = PhoneCacheOffer.Scope(registration: scope.registration,
                root: URL(fileURLWithPath: root.path, isDirectory: true), revision: scope.revision,
                projectBinding: binding)
            let reading = CacheAccumulation.Reading(deviceID: next.device.uuidString, sequence: prior + 1,
                                                     measuredAt: time, scope: physical)
            return Ticket(project: project, selection: scope, root: root, stamp: .init(reading: reading, volume: disk,
                consentEpoch: next.epoch, ruleRevision: "poc-1pct-900s-v1"), capacity: size)
        }
    }

    private func valid(_ ticket: Ticket) -> Bool {
        let stamp = ticket.stamp, reading = stamp.reading
        return !disabled && book?.sequences[ticket.project] == reading.sequence
            && book?.epoch == stamp.consentEpoch && live?.scope(ticket.selection.root) == ticket.selection
            && disk == stamp.volume && size == ticket.capacity
    }

    func finish(_ rows: [CacheCandidate], ticket: Ticket, asked: PhoneCacheOffer?,
                selected: () -> Bool) {
        let stamp = ticket.stamp, reading = stamp.reading
        guard selected(), lock.withLock({ valid(ticket) }), PhoneCacheOffer.Root(ticket.selection.root) == ticket.root,
              volume(reading.scope.root) == stamp.volume else { return }
        let source = CacheCandidateSource(file: windows, current: { [self] _, _ in
            lock.withLock { valid(ticket) ? stamp : nil }
        }, survey: { [volume] _, candidates in
            let reference = "\(stamp.consentEpoch)-\(reading.sequence)"
            let evidence = candidates.map { row in
                let cache = row.cache
                let same = cache.folders.allSatisfy { volume(URL(fileURLWithPath: $0, isDirectory: true)) == stamp.volume }
                // C4 requires a recognized tool signature and a successful activity,
                // open-file and (for downloads) reproducibility check for .ready.
                let id = Self.id(cache.id)
                let ref = Self.id(reference + id + cache.items.map(\.fingerprint).joined())
                return (same ? stamp.volume : nil, CacheAccumulation.Observation(reading: reading, id: id,
                    candidate: row, evidenceRef: ref, idle: row.status == .ready, reproducible: row.status == .ready))
            }
            return .init(stamp: stamp, reference: reference, project: ticket.project, projectPath: reading.scope.root.path,
                         capacity: ticket.capacity, complete: true, rows: evidence)
        })
        _ = try? source.record(rows, for: stamp, asked: asked?.cache, present: { id, summary, overlaps in
            self.lock.withLock {
                guard self.valid(ticket), self.notice == nil else { return }
                self.observed = reading.measuredAt
                self.notice = .init(id: id, project: ReadableProject.id(path: ticket.selection.root.path),
                    detail: .buildFiles(count: summary.items.count,
                    bytes: summary.allocatedBytes, offer: overlaps ? asked?.id : nil))
            }
        }, selected: selected)
    }
}

public enum TeamRuleKey: String, Decodable, CaseIterable, Sendable {
    case minimumIdleDays = "cache.min_idle_days"
}

/// A local, read-only projection of the host's trial for one candidate survey.
/// The host has already checked the current revision. Never pass this filter
/// to the approval or execution path, or cache it across surveys.
struct CacheSurveyRule: Decodable, Sendable {
    let device: String
    let at, days, version: Int

    private struct Field: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: Field.self)
        device = try data.decode(String.self, forKey: Field(stringValue: "device"))
        at = try data.decode(Int.self, forKey: Field(stringValue: "at"))
        days = try data.decode(Int.self, forKey: Field(stringValue: "days"))
        version = try data.decode(Int.self, forKey: Field(stringValue: "version"))
        let key = try data.decode(TeamRuleKey.self, forKey: Field(stringValue: "key"))
        guard data.allKeys.count == 5, !device.isEmpty, key == .minimumIdleDays,
              (version == 1 && days == 7) || (version == 2 && days == 3) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Invalid cache survey"))
        }
    }

    /// Apply after user scope, protection checks and BuildCaches.classify.
    /// An unknown modification time is not evidence of inactivity.
    func includes(device: String, now: Int, ready: Bool, idleSeconds: Int?) -> Bool {
        guard ready, self.device == device, at == now, let idleSeconds else { return false }
        return idleSeconds >= days * 86_400
    }
}

extension CacheSurvey {
    /// Local opaque references from the host. The C7 event sequence and the C4
    /// folder revision are independent. Change grant on any interruption.
    public struct Binding: Decodable, Equatable, Sendable {
        let device, registration, grant, proposal, evidence: String
        let selection, current, sequence: Int

        public init(device: String, registration: String, grant: String, selection: Int,
                    proposal: String, evidence: String, current: Int, sequence: Int) {
            self.device = device
            self.registration = registration
            self.grant = grant
            self.selection = selection
            self.proposal = proposal
            self.evidence = evidence
            self.current = current
            self.sequence = sequence
        }
    }

    public typealias Live = (scope: PhoneCacheOffer.Scope, binding: Binding, checkedAt: Date)

    fileprivate struct Projection: Decodable, Sendable {
        let binding: Binding
        let survey: CacheSurveyRule
        let end: Int?
        let decision: String?

        func valid(at date: Date) -> Bool {
            guard let end else {
                return decision == nil && binding.current == 1 && survey.version == 1
            }
            guard let deadline = Double(exactly: end) else { return false }
            if survey.at < end {
                // Never finish a three-day search after the trial has expired.
                return decision == nil && binding.current == 2 && survey.version == 2
                    && Double(survey.at) >= deadline - 7 * 86_400 && date.timeIntervalSince1970 < deadline
            }
            switch decision {
            case nil: return binding.current == 2 && survey.version == 1
            case "keep": return binding.current == 2 && survey.version == 2
            case "rollback": return binding.current == 1 && survey.version == 1
            default: return false
            }
        }
    }

    /// Reconcile an independently authorized host binding with the same C6
    /// device and sharing epoch, without beginning a second survey. The host
    /// must still verify the current look and the registration alias.
    public func liveRule(scope: PhoneCacheOffer.Scope, binding: Binding, checkedAt: Date) -> Live? {
        lock.withLock {
            guard !disabled, let book, scope.projectBinding?.isEmpty == false,
                  live?.scope(scope.root) == scope, scope.revision == binding.selection,
                  book.device.uuidString == binding.device,
                  book.epoch.uuidString == binding.grant else { return nil }
            return (scope, binding, checkedAt)
        }
    }

    /// The original candidate as it was proposed, correlated locally with
    /// the saved C4 offer. No paths, contents, fingerprint or access grant.
    public struct Audit: Encodable, Sendable {
        let offer: UUID
        let selectionRevision, proposedAt, proposalSeq, version: Int
        let allocatedBytes: Int64
        let idleSeconds: Int
    }

    /// Keep only for this look. Recheck at publication even when other
    /// selected folders were scanned after the winning candidate.
    public struct Selection: Sendable {
        public let rows: [CacheCandidate]
        fileprivate let scope: PhoneCacheOffer.Scope
        fileprivate let proof: Projection
        fileprivate let now, checked: Date

        public func valid(current: () -> Live?) -> Bool {
            guard let latest = current(), latest.scope == scope, latest.binding == proof.binding,
                  latest.checkedAt.timeIntervalSince1970.isFinite, latest.checkedAt >= checked else { return false }
            return latest.checkedAt.timeIntervalSince(now) < PhoneCacheDesk.searchPause
                && proof.valid(at: latest.checkedAt)
        }

        public func audit(_ proposal: PhoneCacheDesk.Proposal, current: () -> Live?) -> Audit? {
            guard proposal.scope == scope, !proposal.target.isEmpty, proposal.stamp.at == now,
                  proposal.stamp.sequence > 0, rows.contains(where: { $0.cache == proposal.cache }),
                  let age = CacheSurvey.age(of: proposal.cache, at: now), valid(current: current) else { return nil }
            return Audit(offer: proposal.offer, selectionRevision: scope.revision, proposedAt: proof.survey.at,
                         proposalSeq: proposal.stamp.sequence, version: proof.survey.version,
                         allocatedBytes: proposal.cache.allocated, idleSeconds: age)
        }
    }

    private static func age(of cache: BuildCache, at time: Date) -> Int? {
        guard !cache.items.isEmpty, cache.items.count == cache.folders.count,
              cache.items.allSatisfy({ $0.modified > .distantPast && $0.modified <= time }) else { return nil }
        return Int(exactly: time.timeIntervalSince(cache.modified).rounded(.down))
    }

    /// Read only a committed cache_survey.project response. Supply current from
    /// the live local host, never from that response. nil means withhold this
    /// survey. Keep the original eligibility closure for approval and execution.
    public static func candidates(scope: PhoneCacheOffer.Scope, now: Date,
                                  activity: CacheActivity, record: CacheRecord, eligible: (BuildCache) -> Bool,
                                  current: () -> Live?, read: () -> Data?,
                                  observed: ([CacheCandidate]) -> Void) -> Selection? {
        var original: [CacheCandidate]?
        let choice = candidates(scope: scope, now: now, current: current, read: read) { selected, at in
            let rows = CacheReview.candidates(in: selected.root, now: at, activity: activity,
                                              record: record, eligible: eligible)
            original = rows
            return rows
        }
        guard let choice, let original else { return nil }
        observed(original) // C6 keeps the original classification, including all keep reasons.
        return choice.valid(current: current) ? choice : nil
    }

    static func candidates(scope: PhoneCacheOffer.Scope, now: Date,
                           current: () -> Live?, read: () -> Data?,
                           classify: (PhoneCacheOffer.Scope, Date) -> [CacheCandidate]) -> Selection? {
        guard scope.root.isFileURL, !scope.registration.isEmpty, scope.revision >= 0,
              scope.projectBinding?.isEmpty == false,
              let first = current(), first.scope == scope, first.binding.selection == scope.revision,
              now.timeIntervalSince1970.isFinite, first.checkedAt.timeIntervalSince1970.isFinite,
              first.checkedAt >= now else { return nil }
        let b = first.binding
        guard b.sequence > 0, [b.device, b.registration, b.grant, b.proposal, b.evidence].allSatisfy({
            !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }), let bytes = read(), let proof = try? JSONDecoder().decode(Projection.self, from: bytes),
              proof.binding == b, proof.survey.device == b.device,
              let tick = Double(exactly: proof.survey.at),
              tick <= now.timeIntervalSince1970, now.timeIntervalSince1970 < tick + 1 else { return nil }

        func check(after time: Date) -> Date? {
            guard let live = current(), live.scope == scope, live.binding == b,
                  live.checkedAt.timeIntervalSince1970.isFinite, live.checkedAt >= time,
                  live.checkedAt.timeIntervalSince(now) < PhoneCacheDesk.searchPause,
                  proof.valid(at: live.checkedAt) else { return nil }
            return live.checkedAt
        }
        guard let checked = check(after: first.checkedAt) else { return nil }
        let rows = classify(scope, now).filter { row in
            guard row.status == .ready, let age = Self.age(of: row.cache, at: now) else { return false }
            return proof.survey.includes(device: b.device, now: proof.survey.at, ready: true, idleSeconds: age)
        }
        guard let final = check(after: checked) else { return nil }
        return Selection(rows: rows, scope: scope, proof: proof, now: now, checked: final)
    }
}
