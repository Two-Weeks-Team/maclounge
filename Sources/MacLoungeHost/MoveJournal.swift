import Foundation
import MacLoungeKit

/// The Mac's record of each move, saved to disk before the move changes anything and again as it goes.
/// A restarted app answers the phone from it, and never runs a move a second time.
public final class MoveJournal: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let request: UUID
        public let registration: String
        /// Where the chosen file was. Kept only on this Mac.
        public let source: String
        public let identity: FileIdentity
        public let volumeUUID: String?
        public let volumePath: String
        public let volumeName: String
        public let draft: String
        public let tag: String
        public let file: StorageFile
        public let folder: String
        public let freeBefore: UInt64?
        /// The "MacLounge Moved" folder the move wrote into, saved when it started.
        public var movedFolder: FolderIdentity?
        /// The hidden copy the move created, saved right after creating it. Records from before this
        /// field have none, and their hidden copy is never removed by a later check.
        public var draftFile: FileMark?
        public var phase: MovePhase
        /// The copy's SHA-256, saved once the copy has the file's name.
        public var digest: String?
        public var reply: StorageReply?
        public let startedAt: Date

        public init(request: UUID, registration: String, source: String, identity: FileIdentity, volumeUUID: String?,
                    volumePath: String, volumeName: String, draft: String, tag: String, file: StorageFile,
                    folder: String, freeBefore: UInt64?, phase: MovePhase = .started, digest: String? = nil,
                    reply: StorageReply? = nil, startedAt: Date = Date(), movedFolder: FolderIdentity? = nil,
                    draftFile: FileMark? = nil) {
            self.request = request
            self.registration = registration
            self.source = source
            self.identity = identity
            self.volumeUUID = volumeUUID
            self.volumePath = volumePath
            self.volumeName = volumeName
            self.draft = draft
            self.tag = tag
            self.file = file
            self.folder = folder
            self.freeBefore = freeBefore
            self.phase = phase
            self.digest = digest
            self.reply = reply
            self.startedAt = startedAt
            self.movedFolder = movedFolder
            self.draftFile = draftFile
        }
    }

    public enum Found: Equatable, Sendable {
        case entry(Entry)
        case none
        /// The record exists but cannot be read, so nothing can be said about any move.
        case unreadable
    }

    public static let kept = 32

    private let file: DurableFile
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var loaded = false
    private var readable = true

    public init(file: DurableFile) {
        self.file = file
    }

    public func find(_ request: UUID) -> Found {
        lock.lock()
        defer { lock.unlock() }
        load()
        guard readable else { return .unreadable }
        return entries.last { $0.request == request }.map(Found.entry) ?? .none
    }

    /// Saves a new move. False when it could not be saved, and then the move must not start.
    public func begin(_ entry: Entry) -> Bool {
        change { entries in
            entries.removeAll { $0.request == entry.request }
            entries.append(entry)
            return true
        }
    }

    /// Saves which file the move's hidden copy is. The move stays `started`.
    public func drafted(_ request: UUID, mark: FileMark) -> Bool {
        change { entries in
            guard let index = entries.lastIndex(where: { $0.request == request }) else { return false }
            entries[index].draftFile = mark
            return true
        }
    }

    public func named(_ request: UUID, digest: String) -> Bool {
        change { entries in
            guard let index = entries.lastIndex(where: { $0.request == request }) else { return false }
            entries[index].phase = .named
            entries[index].digest = digest
            return true
        }
    }

    /// Saves the reply. A move that never got as far as `begin` is recorded from `entry`.
    @discardableResult
    public func finish(_ entry: Entry, reply: StorageReply) -> Bool {
        change { entries in
            var finished = entries.last { $0.request == entry.request } ?? entry
            finished.phase = .finished
            finished.reply = reply
            entries.removeAll { $0.request == entry.request }
            entries.append(finished)
            return true
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        do {
            guard let data = try file.read() else { return }
            entries = try JSONDecoder().decode([Entry].self, from: data)
        } catch {
            readable = false
        }
    }

    private func change(_ body: (inout [Entry]) -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        load()
        guard readable else { return false }
        var next = entries
        guard body(&next) else { return false }
        next = Array(next.suffix(Self.kept))
        do {
            try file.write(JSONEncoder().encode(next))
        } catch {
            return false
        }
        entries = next
        return true
    }
}
