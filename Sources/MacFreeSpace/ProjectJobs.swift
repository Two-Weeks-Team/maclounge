import Darwin
import Foundation
import MacLoungeKit

/// Read only direct descendants of an already recorded, still running
/// maclounge-job in the chosen project. No arguments, environments, account
/// names, shell commands or system-wide process enumeration.
struct ProjectJobs {
    struct ProcessInfo {
        let pid, ppid: Int32
        let birth: Int64
        let zombie: Bool
        let terminal: String?
        let otherSession: Bool?
        let isJob: Bool
    }

    var info: (Int32) -> ProcessInfo? = { pid in
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var row = kinfo_proc()
        var size = MemoryLayout.size(ofValue: row)
        guard pid > 1, sysctl(&mib, 4, &row, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.size,
              row.kp_proc.p_pid == pid, row.kp_eproc.e_ucred.cr_uid == geteuid() else { return nil }
        let birth = row.kp_proc.p_un.__p_starttime
        let name = withUnsafeBytes(of: row.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let session = getsid(pid), own = getsid(0)
        return ProcessInfo(pid: pid, ppid: row.kp_eproc.e_ppid,
            birth: Int64(birth.tv_sec) * 1_000_000 + Int64(birth.tv_usec),
            zombie: row.kp_proc.p_stat == SZOMB,
            terminal: row.kp_eproc.e_tdev < 0 ? nil : String(row.kp_eproc.e_tdev),
            otherSession: session > 0 && own > 0 ? session != own : nil, isJob: name == "maclounge-job")
    }
    var children: (Int32) -> [Int32]? = { pid in
        // A full buffer or an error is not evidence of an empty group.
        var ids = [Int32](repeating: 0, count: 256)
        let n = ids.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        guard n >= 0, n < ids.count else { return nil }
        return Array(ids.prefix(Int(n)))
    }

    typealias J = JobStateAdvice
    func snapshot(_ jobs: StorageJobs?, project: String, path: String, sample: J.Sample)
        -> (frame: J.Frame, owners: [Int: Int64]?) {
        let missing = (J.Frame(sample, children: nil, parents: nil), nil as [Int: Int64]?)
        guard let jobs, jobs.version == StorageJobs.format else { return missing }
        var parents = [J.Parent](), exits = [J.Child](), starts = [Int: Int64]()
        for job in jobs.running where job.key.project == project && job.key.path == path {
            guard let pid = job.pid, let start = job.startedAt, let root = info(pid), root.isJob, !root.zombie,
                  root.birth > 0, Double(root.birth / 1_000_000) <= start.timeIntervalSince1970,
                  start.timeIntervalSince1970 <= Double(sample.at), let direct = children(pid) else { return missing }
            for id in direct {
                guard let parent = info(id), parent.ppid == pid, parent.birth >= root.birth,
                      !parent.zombie, let children = children(id) else { return missing }
                for childID in children {
                    guard let child = info(childID), child.ppid == id, child.birth >= parent.birth else { return missing }
                    guard child.zombie else { continue }
                    starts[Int(childID)] = child.birth / 1_000_000
                    exits.append(.init(Int(childID), start: child.birth / 1_000_000, parent: Int(id),
                                       zombie: true, birthMicros: child.birth))
                }
                starts[Int(id)] = parent.birth / 1_000_000
                parents.append(.init(Int(id), start: parent.birth / 1_000_000, parent: Int(pid),
                                     tty: parent.terminal, otherActiveSession: parent.otherSession,
                                     birthMicros: parent.birth))
            }
        }
        return (J.Frame(sample, children: exits, parents: parents), starts)
    }
}

/// Serial owner at the Mac poll boundary. Only a project-specific, complete
/// runner inventory may supply counts. No such queue is implied by StorageJobs.
public final class ProjectJobMonitor {
    public typealias Scope = JobStateAdvice.Scope
    public typealias Inventory = (Scope) -> JobStateSource.Local
    private let file: DurableFile
    private let inventory: Inventory?
    private let processes: ProjectJobs

    private struct Stream: Codable {
        let scope: Scope
        var source: JobStateSource
        var poll: UInt64 = 0
        var at: Int64?
        var parentIDs = [String: UUID]()
        var runnerID: UUID?
        var lastRun: UUID?
    }

    public convenience init(file: DurableFile, inventory: Inventory? = nil) {
        self.init(file: file, inventory: inventory, processes: ProjectJobs())
    }

    init(file: DurableFile, inventory: Inventory?, processes: ProjectJobs) {
        self.file = file
        self.inventory = inventory
        self.processes = processes
    }

    /// Called only for a verified selection. The ledger is the existing local
    /// reading. Reread it at the decision boundary, never reuse the five-second
    /// estimate used by the space forecast.
    public func notice(scope: Scope, path: String, at: Int64, jobs: StorageJobs?,
                       current: () -> Scope?, reread: () -> StorageJobs?) -> WorkNotice? {
        guard current() == scope, at >= 0, !path.isEmpty else { return nil }
        do {
            var records = try file.read().map { try JSONDecoder().decode([String: Stream].self, from: $0) } ?? [:]
            var stream = records[scope.project].flatMap { $0.scope == scope ? $0 : nil }
                ?? Stream(scope: scope, source: .init(scope: scope))
            if inventory == nil, jobs?.running.contains(where: {
                $0.key.project == scope.project && $0.key.path == path
            }) != true {
                if records.removeValue(forKey: scope.project) != nil {
                    try file.write(JSONEncoder().encode(records), permissions: 0o600)
                }
                return nil
            }
            guard stream.poll < UInt64.max / 2 - 2 else { return nil }
            // A missed scheduled sample (or a backwards clock) breaks continuity.
            let gap = stream.at.map { at <= $0 || at - $0 > Int64(StorageLimits.longestSampleGap) } ?? false
            stream.poll += gap ? 2 : 1
            let poll = stream.poll
            let sample = JobStateAdvice.Sample(deviceID: scope.deviceID, sequence: poll, at: at)
            func reading(_ ledger: StorageJobs?, serial: UInt64) -> JobStateSource.Reading {
                let view = processes.snapshot(ledger, project: scope.project, path: path, sample: sample)
                var local = inventory?(scope) ?? .unavailable
                if case let .runner(_, _, _, last?, _, _) = local,
                   ledger?.done.first(where: { $0.id == last })?.key.path != path {
                    local = .unavailable
                }
                return .init(scope: scope, read: serial, frame: view.frame, ownedStarts: view.owners,
                             jobs: ledger, local: local)
            }
            let first = reading(inventory == nil ? jobs : reread(), serial: 2 * poll)
            let verdict = stream.source.advice(first, current: current) {
                guard current() == scope else { return nil }
                return reading(reread(), serial: 2 * poll + 1)
            }
            guard current() == scope else { return nil }
            let forward = stream.at.map { at > $0 } ?? true
            stream.at = max(stream.at ?? at, at)
            // A second parent can appear while the first is still visible.
            // Never change the first parent's ID because of that other episode.
            func identity(_ note: JobStateAdvice.ParentNote) -> String {
                "\(note.parent.pid):\(note.parent.birthMicros ?? note.parent.start)"
            }
            if case let .parents(notes) = verdict {
                for note in notes { stream.parentIDs[identity(note)] = UUID() }
                let visible = Set(stream.source.activeParents.map(identity))
                stream.parentIDs = stream.parentIDs.filter { visible.contains($0.key) }
            }
            if case .askRunner = verdict, case let .runner(_, _, _, last, _, _) = first.local {
                stream.runnerID = UUID()
                stream.lastRun = last
            }
            records[scope.project] = stream
            try file.write(JSONEncoder().encode(records), permissions: 0o600)
            guard current() == scope, forward else { return nil }
            if let parent = stream.source.activeParents.first, let id = stream.parentIDs[identity(parent)] {
                return .init(id: id, project: scope.project, detail: .parent(children: parent.count, since: parent.firstSeen))
            }
            if stream.source.idleConfirmed, let id = stream.runnerID,
               case let .runner(_, _, _, last?, _, _) = first.local, stream.lastRun == last {
                return .init(id: id, project: scope.project, detail: .runner)
            }
        } catch { return nil }
        return nil
    }
}
