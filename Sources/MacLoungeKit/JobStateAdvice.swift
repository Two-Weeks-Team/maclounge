/// Pure decisions over supplied snapshots. All times and durations use the same
/// nonnegative clock ticks on one Mac. Neither verdict grants authority to act.
public enum JobStateAdvice {
    public struct Sample: Codable, Equatable, Sendable {
        public let deviceID: String
        public let sequence: UInt64
        public let at: Int64

        public init(deviceID: String, sequence: UInt64, at: Int64) {
            self.deviceID = deviceID
            self.sequence = sequence
            self.at = at
        }
    }

    public struct Child: Codable, Equatable, Sendable {
        public var pid: Int
        public var start: Int64
        public var birthMicros: Int64?
        public var parent: Int
        public var zombie: Bool?
        /// Evidence for this PID *and start*, supplied on the later frame.
        public var firstSeen: Int64?
        public var persistent: Bool?

        public init(_ pid: Int, start: Int64, parent: Int, zombie: Bool?,
                    firstSeen: Int64? = nil, persistent: Bool? = nil, birthMicros: Int64? = nil) {
            self.pid = pid
            self.start = start
            self.birthMicros = birthMicros
            self.parent = parent
            self.zombie = zombie
            self.firstSeen = firstSeen
            self.persistent = persistent
        }
    }

    public struct Parent: Codable, Equatable, Sendable {
        public var pid: Int
        public var start: Int64
        public var birthMicros: Int64?
        public var parent: Int
        public var tty: String?
        public var otherActiveSession: Bool?

        public init(_ pid: Int, start: Int64, parent: Int, tty: String?, otherActiveSession: Bool?, birthMicros: Int64? = nil) {
            self.pid = pid
            self.start = start
            self.birthMicros = birthMicros
            self.parent = parent
            self.tty = tty
            self.otherActiveSession = otherActiveSession
        }
    }

    public struct Frame: Codable, Equatable, Sendable {
        public var sample: Sample
        public var children: [Child]?
        public var parents: [Parent]?

        public init(_ sample: Sample, children: [Child]?, parents: [Parent]?) {
            self.sample = sample
            self.children = children
            self.parents = parents
        }
    }

    public struct ParentNote: Codable, Equatable, Sendable {
        public let sample: Sample
        public let parent: Parent
        public let count: Int
        public let oldestObservedPID: Int
        public let firstSeen: Int64
    }

    public enum ZombieVerdict: Equatable, Sendable {
        case informParentOnly([ParentNote])
        case noPersistentChild, identityChanged, unconfirmedParent, insufficientEvidence, notYet
    }

    private static func valid(_ id: String) -> Bool {
        !id.isEmpty && !id.contains(where: \.isWhitespace)
    }

    /// Collapse identical rows. Ambiguous snapshots must not depend on row order.
    private static func index<T: Equatable>(_ rows: [T]?, by pid: KeyPath<T, Int>) -> [Int: T]? {
        guard let rows else { return nil }
        var result = [Int: T]()
        for row in rows {
            let id = row[keyPath: pid]
            guard id > 0 else { return nil }
            if let prior = result.updateValue(row, forKey: id), prior != row { return nil }
        }
        return result
    }

    /// Each stable parent gets one informational note, even when sharing a terminal.
    /// The frame gap alone never establishes the duration of a zombie state.
    public static func zombies(_ before: Frame, _ after: Frame, on deviceID: String) -> ZombieVerdict {
        let a = before.sample, b = after.sample
        guard valid(deviceID), a.deviceID == deviceID, b.deviceID == deviceID,
              a.sequence < b.sequence, a.at >= 0, a.at < b.at,
              let old = index(before.children, by: \.pid), let new = index(after.children, by: \.pid)
        else { return .insufficientEvidence }
        let parents = index(before.parents, by: \.pid), latest = index(after.parents, by: \.pid)
        var groups = [Int: ParentNote]()
        var waiting = false
        for pid in old.keys.sorted() {
            guard let first = old[pid], let last = new[pid] else { continue }
            guard let wasZ = first.zombie, let isZ = last.zombie else { return .insufficientEvidence }
            guard wasZ && isZ else { continue }
            guard first.start == last.start, first.birthMicros == last.birthMicros, first.parent == last.parent else { return .identityChanged }
            guard first.start >= 0, first.start <= a.at, let persistent = last.persistent
            else { return .insufficientEvidence }
            guard persistent else { waiting = true; continue }
            let key = last.parent
            guard key > 1, key != pid, let parent = parents?[key], let current = latest?[key]
            else { return .unconfirmedParent }
            guard let tty = current.tty, valid(tty), let oldTTY = parent.tty, valid(oldTTY),
                  parent.otherActiveSession != nil, current.otherActiveSession != nil
            else { return .unconfirmedParent }
            guard parent == current else { return .identityChanged }
            guard parent.start >= 0, parent.start <= first.start, parent.parent > 0, parent.parent != key
            else { return .unconfirmedParent }
            guard let seen = last.firstSeen, first.start <= seen, seen <= a.at,
                  first.firstSeen == nil || first.firstSeen == seen
            else { return .insufficientEvidence }
            let prior = groups[key]
            let oldest = prior.flatMap { $0.firstSeen <= seen ? $0 : nil }
            groups[key] = ParentNote(sample: b, parent: current, count: (prior?.count ?? 0) + 1,
                                     oldestObservedPID: oldest?.oldestObservedPID ?? pid,
                                     firstSeen: oldest?.firstSeen ?? seen)
        }
        if groups.isEmpty { return waiting ? .notYet : .noPersistentChild }
        return .informParentOnly(groups.values.sorted { $0.parent.pid < $1.parent.pid })
    }

    /// Only a complete inventory may report noneLocal. Other processes include toolcache children.
    public enum Local: Sendable { case unavailable, noneLocal, otherProcess, runner }

    public struct Runner: Equatable, Sendable {
        public var sample: Sample
        public var local: Local
        /// Membership in the selected project, proved by the caller.
        public var owned: Bool?
        public var id: String?
        public var started: Int64?
        public var stable: Bool?
        public var lastJobRunnerID: String?
        public var lastJobEnd: Int64?
        public var running, waiting: Int?
        /// True only for current counts for this runner, project and sample.
        public var queueCurrent: Bool?

        public init(sample: Sample, local: Local, owned: Bool?, id: String?, started: Int64?, stable: Bool?,
                    lastJobRunnerID: String?, lastJobEnd: Int64?, running: Int?, waiting: Int?, queueCurrent: Bool?) {
            self.sample = sample
            self.local = local
            self.owned = owned
            self.id = id
            self.started = started
            self.stable = stable
            self.lastJobRunnerID = lastJobRunnerID
            self.lastJobEnd = lastJobEnd
            self.running = running
            self.waiting = waiting
            self.queueCurrent = queueCurrent
        }
    }

    public enum RunnerVerdict: Equatable, Sendable {
        case askOnly, recent, busy, queued, excluded, notRunner, noneLocal, unknown
    }

    /// Recheck the original snapshot against the latest authorized one before presenting.
    /// When the evidence changes, judge the new snapshot separately. No implicit idle limit.
    public static func runner(_ row: Runner, current: Runner?, on deviceID: String,
                              idleFor: Int64?, inclusive: Bool? = nil) -> RunnerVerdict {
        guard valid(deviceID), row.sample.deviceID == deviceID, row.sample.at >= 0,
              current == row else { return .unknown }
        switch row.local {
        case .unavailable: return .unknown
        case .noneLocal: return .noneLocal
        case .otherProcess: return .notRunner
        case .runner: break
        }
        if row.owned == false { return .excluded }
        guard row.owned == true, row.stable == true, let id = row.id, valid(id),
              row.queueCurrent == true, let running = row.running, running >= 0,
              let waiting = row.waiting, waiting >= 0 else { return .unknown }
        if running > 0 { return .busy }
        if waiting > 0 { return .queued }
        guard row.lastJobRunnerID == id, let start = row.started, start >= 0,
              let end = row.lastJobEnd, start <= end, end <= row.sample.at,
              let limit = idleFor, limit > 0 else { return .unknown }
        let elapsed = row.sample.at - end
        if elapsed == limit {
            guard let inclusive else { return .unknown }
            return inclusive ? .askOnly : .recent
        }
        return elapsed > limit ? .askOnly : .recent
    }
}

extension JobStateAdvice {
    /// Opaque host identifiers. Replace the grant on any permission change.
    public struct Scope: Codable, Equatable, Sendable {
        public let deviceID, project, grant: String

        public init(deviceID: String, project: String, grant: String) {
            self.deviceID = deviceID
            self.project = project
            self.grant = grant
        }
    }

    /// POC only. One scoped stream per project and runner. Times in seconds.
    /// Persist the local cursor before publishing a note, never use it as authority.
    public struct Intervals: Codable, Sendable {
        private let scope: Scope
        private var lastParent, lastRunner: Sample?
        private var previous: Frame?
        private var announced: [Int: Int64] = [:]
        var visibleParents: [ParentNote] { latestParents ?? [] }
        private var latestParents: [ParentNote]?
        private(set) var idleConfirmed: Bool?
        private var asked: [String: Int64] = [:]

        public init(scope: Scope) { self.scope = scope }

        private func permits(_ current: Scope?, _ sample: Sample) -> Bool {
            current == scope && sample.deviceID == scope.deviceID && sample.at >= 0
                && valid(scope.deviceID) && valid(scope.project) && valid(scope.grant)
        }

        /// owned lists parents whose project membership is verified in this exact frame.
        public mutating func parents(_ frame: Frame, owned: Set<Int>?, current: Scope?) -> ZombieVerdict {
            let s = frame.sample
            latestParents = nil
            guard permits(current, s), let owned else {
                previous = nil
                return .insufficientEvidence
            }
            if let lastParent {
                guard s.sequence > lastParent.sequence else { return .insufficientEvidence }
                guard s.at > lastParent.at else {
                    previous = nil
                    return .insufficientEvidence
                }
                if s.sequence - lastParent.sequence != 1 { previous = nil }
            }
            lastParent = s
            let prior = previous
            previous = nil
            guard let children = index(frame.children, by: \.pid),
                  let parents = index(frame.parents, by: \.pid),
                  children.values.allSatisfy({ $0.zombie != nil }) else { return .insufficientEvidence }
            let old = index(prior?.children, by: \.pid)
            let owners = index(prior?.parents, by: \.pid)
            var active = [Child]()
            for var child in children.values where child.zombie == true {
                let pid = child.parent
                guard owned.contains(pid), let p = parents[pid], let tty = p.tty, valid(tty),
                      p.otherActiveSession != nil, p.start >= 0, p.start <= child.start, child.start <= s.at
                else { return .unconfirmedParent }
                let former = old?[child.pid]
                let same = former?.start == child.start && former?.birthMicros == child.birthMicros
                    && former?.parent == pid && owners?[pid] == p
                let since = same ? former?.firstSeen ?? s.at : s.at
                child.firstSeen = since
                child.persistent = s.at - since >= 120
                active.append(child)
            }
            // Only a complete remeasurement can retire a parent's notice.
            let live = Set(active.map(\.parent))
            announced = announced.filter { live.contains($0.key) && (parents[$0.key]?.birthMicros ?? parents[$0.key]?.start) == $0.value }
            var next = Frame(s, children: active, parents: parents.values.filter { live.contains($0.pid) })
            previous = next
            guard !active.isEmpty else { return .noPersistentChild }
            guard let prior else { return .notYet }
            next.children = active.filter { $0.persistent == true }
            guard next.children?.isEmpty == false else { return .notYet }
            let verdict = zombies(prior, next, on: scope.deviceID)
            guard case let .informParentOnly(notes) = verdict else { return verdict }
            latestParents = notes
            let fresh = notes.filter { announced[$0.parent.pid] != ($0.parent.birthMicros ?? $0.parent.start) }
            for note in fresh { announced[note.parent.pid] = note.parent.birthMicros ?? note.parent.start }
            return fresh.isEmpty ? .notYet : .informParentOnly(fresh)
        }

        /// checked is the complete authorized reread at presentation, including the queue.
        public mutating func runner(_ row: Runner, checked: Runner?, current: Scope?) -> RunnerVerdict {
            let s = row.sample
            idleConfirmed = false
            guard permits(current, s),
                  lastRunner.map({ s.sequence > $0.sequence && s.at > $0.at }) ?? true else { return .unknown }
            // A changed reread invalidates this version even if later replayed.
            lastRunner = s
            let result = JobStateAdvice.runner(row, current: checked, on: scope.deviceID,
                                               idleFor: 3 * 3600, inclusive: true)
            guard result == .askOnly, let id = row.id, let end = row.lastJobEnd else { return result }
            idleConfirmed = true
            guard asked[id].map({ end > $0 }) ?? true else { return .unknown }
            asked[id] = end
            return .askOnly
        }
    }
}
