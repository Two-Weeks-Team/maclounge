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
