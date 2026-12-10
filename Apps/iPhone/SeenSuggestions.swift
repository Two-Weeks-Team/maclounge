import Foundation
import MacLoungeKit

/// The low disk space suggestions this registration has already announced, so a relaunch or a reconnect
/// never announces the same one again. The file is written only when a new suggestion arrives.
struct SeenSuggestions {
    private struct Saved: Codable {
        let registration: String
        let ids: [UUID]
    }

    private let file: DurableFile
    private var saved: Saved?
    private var loaded = false

    init(file: DurableFile) {
        self.file = file
    }

    /// Records the suggestion. Returns true only the first time this registration sees it.
    /// A suggestion that cannot be recorded is still announced once in this run.
    mutating func markSeen(_ id: UUID, registration: String) -> Bool {
        if !loaded {
            saved = (try? file.read()).flatMap { $0 }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
            loaded = true
        }
        let earlier = saved?.registration == registration ? saved?.ids ?? [] : []
        guard !earlier.contains(id) else { return false }
        let next = Saved(registration: registration, ids: Array((earlier + [id]).suffix(16)))
        saved = next
        try? file.write(JSONEncoder().encode(next))
        return true
    }

    mutating func forget() {
        saved = nil
        loaded = true
        try? file.remove()
    }
}
