import Foundation

/// Visits asked to be drawn while the Mac still looks for what they point at. A visit ended, dismissed or
/// disconnected during the slow lookups stays undrawn: it is pending until the last lookup is done.
@MainActor
public final class PendingVisitDraws {
    private var pending: Set<UUID> = []

    public init() {}

    public func begin(_ id: UUID) { pending.insert(id) }

    /// Ends one visit's wait, or every visit's when `id` is nil.
    public func cancel(_ id: UUID?) {
        if let id { pending.remove(id) } else { pending = [] }
    }

    public func isPending(_ id: UUID) -> Bool { pending.contains(id) }

    /// Runs `lookup` while the visit stays pending, and gives its answer only when the visit was not ended
    /// meanwhile. Either way the visit is no longer pending afterwards.
    public func resolve<Answer>(_ id: UUID, _ lookup: () async -> Answer) async -> Answer? {
        let answer = await lookup()
        return pending.remove(id) != nil ? answer : nil
    }
}
