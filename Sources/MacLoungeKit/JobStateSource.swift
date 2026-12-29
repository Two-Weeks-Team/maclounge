import Foundation

/// Local only. Serialize the cursor before presenting advice. A grant identifies
/// one registration, project selection and permission generation on this Mac.
public struct JobStateSource: Codable, Sendable {
    private typealias J = JobStateAdvice

    /// Supplied by an authorized host for this exact read. Only complete local
    /// inventories can report noneLocal. Counts cover the identified runner,
    /// including all assignable work. Missing or partial counts must be nil.
    public enum Local: Equatable, Sendable {
        case unavailable, noneLocal, otherProcess
        case runner(id: String, started: Int64, project: String, last: UUID?, running: Int?, waiting: Int?)
    }

    public struct Reading: Sendable {
        public var scope: JobStateAdvice.Scope
        /// Monotonic read serial within the grant. Revalidation is a new read
        /// of the same poll, never another observation for interval purposes.
        public var read: UInt64
        public var frame: JobStateAdvice.Frame
        /// Host-verified project membership by PID and process birth.
        public var ownedStarts: [Int: Int64]?
        public var jobs: StorageJobs?
        public var local: Local

        public init(scope: JobStateAdvice.Scope, read: UInt64, frame: JobStateAdvice.Frame,
                    ownedStarts: [Int: Int64]?, jobs: StorageJobs?, local: Local) {
            self.scope = scope
            self.read = read
            self.frame = frame
            self.ownedStarts = ownedStarts
            self.jobs = jobs
            self.local = local
        }

        /// The host binds the actual last run to this runner. The ledger by
        /// itself has neither that association nor a complete live queue.
        private func completion(_ last: UUID?, started: Int64) -> Int64? {
            guard let jobs, jobs.version == StorageJobs.format, let last,
                  !jobs.running.contains(where: { $0.key.project == scope.project || $0.id == last }),
                  !jobs.abandoned.contains(where: { $0.id == last }) else { return nil }
            let matches = jobs.done.filter { $0.id == last }
            guard matches.count == 1, let run = matches.first, run.key.project == scope.project,
                  run.end != nil, let begin = run.startedAt, let end = run.endedAt,
                  begin.timeIntervalSince1970 >= Double(started), begin <= end,
                  let seconds = Int64(exactly: end.timeIntervalSince1970.rounded(.up)),
                  seconds <= frame.sample.at else { return nil }
            // A later unaccounted-for run contradicts the claimed last finish.
            for other in jobs.done where other.key.project == scope.project && other.id != last {
                guard let date = other.endedAt, date <= end else { return nil }
            }
            for other in jobs.abandoned where other.key.project == scope.project {
                guard let date = other.startedAt, date < begin else { return nil }
            }
            return seconds
        }

        fileprivate func runner() -> JobStateAdvice.Runner {
            var row = J.Runner(sample: frame.sample, local: .unavailable, owned: nil, id: nil,
                               started: nil, stable: nil, lastJobRunnerID: nil, lastJobEnd: nil,
                               running: nil, waiting: nil, queueCurrent: nil)
            switch local {
            case .unavailable: break
            case .noneLocal: row.local = .noneLocal
            case .otherProcess: row.local = .otherProcess
            case let .runner(id, started, project, last, running, waiting):
                row.local = .runner
                guard !project.isEmpty else { break }
                row.owned = project == scope.project
                guard row.owned == true else { break }
                row.id = id
                row.started = started
                row.running = running
                row.waiting = waiting
                row.queueCurrent = running != nil && waiting != nil
                if let end = completion(last, started: started) {
                    row.lastJobRunnerID = id
                    row.lastJobEnd = end
                }
            }
            return row
        }

        fileprivate func matches(_ other: Reading) -> Bool {
            guard local == other.local else { return false }
            // Do not lose a change to the exact job timestamps when converting
            // Date to whole seconds. Ignore unrelated closed jobs and byte counts.
            if case let .runner(_, _, project, id?, _, _) = local, project == scope.project {
                let a = jobs?.done.first { $0.id == id }
                let b = other.jobs?.done.first { $0.id == id }
                return a?.startedAt == b?.startedAt && a?.endedAt == b?.endedAt
            }
            return true
        }

        fileprivate func owners() -> Set<Int>? {
            guard let ownedStarts, let children = frame.children, let parents = frame.parents,
                  children.allSatisfy({ $0.zombie == false || ownedStarts[$0.pid] == $0.start })
            else { return nil }
            return Set(parents.filter { ownedStarts[$0.pid] == $0.start }.map(\.pid))
        }
    }

    /// One local decision per poll. Do not forward raw process records to the phone.
    public enum Advice: Equatable, Sendable {
        case parents([JobStateAdvice.ParentNote])
        case askRunner(id: String, endedAt: Int64)
        case quiet(JobStateAdvice.RunnerVerdict)
    }

    private let scope: J.Scope
    private var intervals: J.Intervals
    // A level for the existing card is distinct from a new notification.
    public var activeParents: [JobStateAdvice.ParentNote] { intervals.visibleParents }
    public var idleConfirmed: Bool { intervals.idleConfirmed == true }
    private var revoked = false
    private var lastRead, lastPoll: UInt64?

    public init(scope: JobStateAdvice.Scope) {
        self.scope = scope
        intervals = J.Intervals(scope: scope)
    }

    /// Both observations use the poll's Unix seconds, not uptime. Only the host
    /// can authenticate the source and issue a fresh serial after a complete read.
    public mutating func advice(_ first: Reading, current: () -> JobStateAdvice.Scope?,
                                recheck: () -> Reading?) -> Advice {
        guard !revoked, current() == scope,
              [scope.deviceID, scope.project, scope.grant].allSatisfy({
                  !$0.isEmpty && !$0.contains(where: \.isWhitespace)
              }) else {
            revoked = true
            return .quiet(.unknown)
        }
        let sample = first.frame.sample
        guard first.scope == scope, sample.deviceID == scope.deviceID, sample.at >= 0,
              lastPoll.map({ sample.sequence > $0 }) ?? true else { return .quiet(.unknown) }
        lastPoll = sample.sequence
        guard lastRead.map({ first.read > $0 }) ?? true else {
            _ = intervals.parents(first.frame, owned: nil, current: scope)
            return .quiet(.unknown)
        }
        lastRead = first.read
        let fresh = recheck()
        guard current() == scope else {
            revoked = true
            return .quiet(.unknown)
        }
        var row = first.runner()
        guard let fresh, fresh.scope == scope, fresh.frame.sample == sample, fresh.read > first.read else {
            _ = intervals.parents(first.frame, owned: nil, current: scope)
            _ = intervals.runner(row, checked: nil, current: scope)
            return .quiet(.unknown)
        }
        lastRead = fresh.read
        let owned = first.frame == fresh.frame && first.ownedStarts == fresh.ownedStarts ? fresh.owners() : nil
        let parent = intervals.parents(fresh.frame, owned: owned, current: scope)
        if case let .informParentOnly(notes) = parent {
            // Do not consume a runner question that was not shown.
            _ = intervals.runner(row, checked: nil, current: scope)
            return .parents(notes)
        }
        var check = fresh.runner()
        let stable = first.matches(fresh)
        row.stable = stable
        check.stable = stable
        let verdict = intervals.runner(row, checked: stable ? check : nil, current: scope)
        if verdict == .askOnly, let id = row.id, let end = row.lastJobEnd {
            return .askRunner(id: id, endedAt: end)
        }
        return .quiet(verdict)
    }
}
