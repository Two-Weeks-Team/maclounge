import CryptoKit
import Foundation
import MacLoungeKit

/// A lookup key, never an authorization. No local paths or pairing secrets cross the bridge.
public final class CacheTeamLink: @unchecked Sendable {
    public struct Key: Encodable, Equatable, Sendable {
        public let offer, selection, binding: String
        public let index, seq: Int
        public let at: Int64

        public init?(_ p: PhoneCacheDesk.Proposal) {
            guard p.cache.folders.count == 1, let project = p.scope.projectBinding, !project.isEmpty,
                  !p.scope.registration.isEmpty, p.stamp.sequence > 0,
                  let instant = Int64(exactly: p.stamp.at.timeIntervalSince1970.rounded(.down) * 1000),
                  instant >= 0 else { return nil }
            offer = p.offer.uuidString.lowercased()
            index = 0
            selection = CacheMoveBridge.selectionKey(offer: p.offer, scope: p.scope, target: p.target, index: 0)
            binding = Self.digest(selection, project)
            seq = p.stamp.sequence
            at = instant
        }
        fileprivate static func digest(_ selection: String, _ project: String) -> String {
            SHA256.hash(data: Data((selection + project).utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    public struct Reply: Decodable, Sendable {
        public let ready: Bool?
        public let row: CacheMoveBridge.PlanRow?
        public let note: CacheTeamNote?
    }

    public typealias Send = @Sendable (String, Key, @escaping @Sendable (Reply?) -> Void) -> Void
    public typealias CheckedSend = @Sendable (String, Key, @escaping @Sendable () -> Bool,
                                              @escaping @Sendable () -> Void, @escaping @Sendable (Reply?) -> Void) -> Void
    private let send: CheckedSend
    private let lock = NSLock()
    private var session = UUID()
    private var key: Key?
    private var ready = false
    private var pending: UUID?
    private var next: CacheTeamNote?
    /// A synchronous sender hands off immediately. A queued sender must recheck on its executor.
    public init(send: @escaping Send) {
        self.send = { action, key, current, finished, reply in
            defer { finished() }
            guard current() else { reply(nil); return }
            send(action, key, reply)
        }
    }

    /// Check current on the sending executor. Always finish the handoff there,
    /// including a refusal, without waiting for the asynchronous reply.
    public init(checkedSend: @escaping CheckedSend) { send = checkedSend }

    public func reset() {
        lock.withLock { session = UUID(); key = nil; ready = false; pending = nil; next = nil }
    }

    public func attach(to tools: inout PhoneCacheDesk.Tools) {
        tools.proposed = { [self] proposal in
            guard let current = proposal.isCurrent else { return }
            let original = lock.withLock { session }
            let id = Key(proposal)
            proposal.onAdoption? { [weak self] finished in
                guard let self else { finished(); return }
                self.propose(id, session: original, current: current, finished: finished)
            }
        }
        tools.closedRow = { [self] offer, scope, target, cache in
            guard let id = active(offer), cache.folders.count == 1,
                  let project = scope.projectBinding, Key.digest(id.selection, project) == id.binding,
                  id.selection == CacheMoveBridge.selectionKey(offer: offer, scope: scope, target: target, index: 0)
            else { return nil }
            // Only the desk's background worker may wait. No retries or late bindings.
            let answer = Answer()
            send("closedRow", id, { [weak self] in self?.active(offer) == id }, {}) { answer.finish($0?.row) }
            guard let row = answer.take(), active(offer) == id, row.offer == offer,
                  row.index == 0, row.selection == id.selection else { return nil }
            return row
        }
        tools.team = { [self] in note($0) }
        tools.resetTeam = { [self] in reset() }
    }

    private func propose(_ id: Key?, session original: UUID, current: @escaping @Sendable () -> Bool,
                         finished: @escaping @Sendable () -> Void) {
        let accepted = lock.withLock {
            guard session == original else { return false }
            key = id
            ready = false
            pending = nil
            next = nil
            return true
        }
        guard accepted, let id else { finished(); return }
        send("proposed", id, { [weak self] in
            guard let self, current() else { return false }
            return self.lock.withLock { self.session == original && self.key == id }
        }, finished) { [weak self] reply in
            guard let self, current() else { return }
            self.lock.withLock {
                if self.session == original && self.key == id { self.ready = reply?.ready == true }
            }
        }
    }

    private func active(_ offer: UUID) -> Key? {
        lock.withLock { ready && key?.offer == offer.uuidString.lowercased() ? key : nil }
    }

    /// Ask before assembling this poll. The local bridge completes on reply, timeout or
    /// disconnect. A result from an earlier poll must never survive revocation or a reset.
    public func refresh() async {
        let request = UUID()
        let current: Key? = lock.withLock {
            next = nil
            guard ready else { return nil }
            pending = request
            return key
        }
        guard let current else { return }
        let reply: Reply? = await withCheckedContinuation { continuation in
            send("team", current, { [weak self] in
                guard let self else { return false }
                return self.lock.withLock { self.pending == request && self.key == current }
            }, {}) { continuation.resume(returning: $0) }
        }
        lock.withLock {
            guard pending == request, key == current else { return }
            pending = nil
            next = reply?.note
        }
    }

    public func note(_ offer: UUID) -> CacheTeamNote? {
        lock.withLock {
            guard ready, key?.offer == offer.uuidString.lowercased() else { return nil }
            defer { next = nil }
            return next
        }
    }

    private final class Answer: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var row: CacheMoveBridge.PlanRow?
        func finish(_ value: CacheMoveBridge.PlanRow?) {
            lock.withLock { row = value }
            done.signal()
        }
        func take() -> CacheMoveBridge.PlanRow? {
            guard done.wait(timeout: .now() + 1) == .success else { return nil }
            return lock.withLock { row }
        }
    }
}
