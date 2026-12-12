import Foundation

/// Visits asked to be drawn while the Mac still looks for what they point at. A visit ended, dismissed or
/// disconnected during the slow lookups stays undrawn: it is pending until the last lookup is done.
@MainActor
public final class PendingVisitDraws {
    private final class Pending {
        var cancel: (() -> Void)?
    }
    private var pending: [UUID: Pending] = [:]

    public init() {}

    public func begin(_ id: UUID) { if pending[id] == nil { pending[id] = Pending() } }

    /// Ends one visit's wait, or every visit's when `id` is nil.
    public func cancel(_ id: UUID?) {
        if let id {
            pending.removeValue(forKey: id)?.cancel?()
        } else {
            for item in pending.values { item.cancel?() }
            pending.removeAll()
        }
    }

    /// A lost connection ends any drawing still waiting for Finder. Record the
    /// skipped visits immediately so reconnecting cannot revive them.
    public func disconnect(skipped: (UUID) -> Void) {
        let waiting = Array(pending.keys)
        cancel(nil)
        for id in waiting { skipped(id) }
    }

    public func isPending(_ id: UUID) -> Bool { pending[id] != nil }

    /// Runs `lookup` while the visit stays pending, and gives its answer only when the visit was not ended
    /// meanwhile. Either way the visit is no longer pending afterwards.
    public func resolve<Answer: Sendable>(_ id: UUID, _ lookup: @escaping @MainActor () async -> Answer) async -> Answer? {
        guard let item = pending[id], item.cancel == nil else { return nil }
        let task = Task { @MainActor () -> Answer? in
            guard !Task.isCancelled else { return nil }
            return await lookup()
        }
        item.cancel = { task.cancel() }
        let answer = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard pending[id] === item else { return nil }
        pending.removeValue(forKey: id)
        return task.isCancelled ? nil : answer
    }
}
