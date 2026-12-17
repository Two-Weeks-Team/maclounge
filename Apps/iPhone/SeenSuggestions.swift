import Foundation
import MacLoungeKit

/// The low disk space suggestions this registration has already announced, so a relaunch or a reconnect
/// never announces the same one again. The file is written only when a new suggestion arrives.
struct SeenSuggestions {
    enum Mark: Equatable {
        /// First time this registration sees it, and that is now saved.
        case new
        case seen
        /// It could not be saved, so it is not announced: a relaunch would announce it again.
        case unsaved
    }

    private struct Saved: Codable {
        let registration: String
        let ids: [UUID]
    }

    private let file: DurableFile
    private var saved: Saved?
    private var loaded = false
    private var unreadable = false
    /// Suggestions that could not be saved, so each is tried only once in this run.
    private var unsaved: Set<UUID> = []

    init(file: DurableFile) {
        self.file = file
    }

    private mutating func load() {
        guard !loaded else { return }
        loaded = true
        do {
            saved = try file.read().map { try JSONDecoder().decode(Saved.self, from: $0) }
        } catch {
            unreadable = true
        }
    }

    /// True when any of these was already announced to this registration, without marking anything.
    mutating func announcedAny(_ ids: [UUID], registration: String) -> Bool {
        load()
        let earlier = saved?.registration == registration ? saved?.ids ?? [] : []
        return ids.contains { earlier.contains($0) || unsaved.contains($0) }
    }

    mutating func markSeen(_ id: UUID, registration: String) -> Mark {
        load()
        guard !unsaved.contains(id) else { return .seen }
        let earlier = saved?.registration == registration ? saved?.ids ?? [] : []
        guard !earlier.contains(id) else { return .seen }
        // A record that cannot be read may already hold this suggestion.
        guard !unreadable else {
            unsaved.insert(id)
            return .unsaved
        }
        let next = Saved(registration: registration, ids: Array((earlier + [id]).suffix(16)))
        do {
            try file.write(JSONEncoder().encode(next))
        } catch {
            unsaved.insert(id)
            return .unsaved
        }
        saved = next
        return .new
    }

    mutating func forget() {
        saved = nil
        loaded = true
        unreadable = false
        unsaved = []
        try? file.remove()
    }
}

/// The phone's copy of its latest move, so a relaunch asks the Mac about the same move and never sends it again.
struct SavedStorageMove {
    private struct Saved: Codable {
        let registration: String
        let record: StorageMoveRecord
    }

    private let file: DurableFile

    init(file: DurableFile) {
        self.file = file
    }

    func load(registration: String) -> StorageMoveRecord? {
        guard let data = try? file.read(), let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.registration == registration else { return nil }
        return saved.record
    }

    /// Saves the record, or removes it for nil. False when that did not reach storage.
    @discardableResult
    func keep(_ record: StorageMoveRecord?, registration: String) -> Bool {
        do {
            if let record {
                try file.write(JSONEncoder().encode(Saved(registration: registration, record: record)))
            } else {
                try file.remove()
            }
            return true
        } catch {
            return false
        }
    }
}
