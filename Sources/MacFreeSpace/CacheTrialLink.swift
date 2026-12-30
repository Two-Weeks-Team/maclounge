import Foundation
import MacLoungeKit

/// Local to one desk. A host that participates must keep this link installed even
/// while access to its service is interrupted. Only an explicit ordinary status
/// permits C4 alone. Serialize changes of authority with the calls below.
public final class CacheTrialLink: Sendable {
    public enum Enrollment: Sendable { case ordinary, participating }
    public enum Purpose: Sendable { case survey, observe }

    /// Independently verified for this purpose and project. The current keeper
    /// selection, registration alias and committed binding come from the host,
    /// never from the survey response or the phone.
    public struct Access: Sendable, Equatable {
        let live: PhoneCacheDesk.Live
        let project, registrationAlias: String
        let binding: CacheSurvey.Binding

        public init(live: PhoneCacheDesk.Live, project: String, registrationAlias: String,
                    binding: CacheSurvey.Binding) {
            self.live = live
            self.project = project
            self.registrationAlias = registrationAlias
            self.binding = binding
        }
    }

    public enum Hold: Error, Sendable, Equatable {
        case enrollment, authority, projection, incomplete, changed, stamp, storage, unpublished, noCompleteMove
    }

    let directory: URL
    let enrollment: @Sendable (String) -> Enrollment?
    let current: @Sendable (Purpose, String) -> Access?
    let project: @Sendable (Int) -> Data?
    let held: @Sendable (Hold) -> Void

    /// project reads one committed cache_survey.project response at the supplied
    /// whole second. held receives a reason only, including for unreadable storage.
    public init(directory: URL, enrollment: @escaping @Sendable (String) -> Enrollment?,
                current: @escaping @Sendable (Purpose, String) -> Access?,
                project: @escaping @Sendable (Int) -> Data?, held: @escaping @Sendable (Hold) -> Void) {
        self.directory = directory
        self.enrollment = enrollment
        self.current = current
        self.project = project
        self.held = held
    }
}

extension CacheTrialLink {
    /// Reconcile the independent grant, keeper, C6 device and sharing epoch.
    /// No Orca call, trial update or new authority is involved in a survey.
    func authorized(_ purpose: Purpose, project: String, expected: PhoneCacheDesk.Live? = nil,
                    survey: CacheSurvey, at time: Date) -> CacheSurvey.Live? {
        guard let access = current(purpose, project), access.project == project,
              expected == nil || expected == access.live,
              enrollment(access.live.registration) == .participating,
              let path = access.live.folders[project], ReadableProject.id(path: path) == project,
              let scope = access.live.scope(URL(fileURLWithPath: path)),
              access.registrationAlias != scope.registration,
              access.registrationAlias == access.binding.registration,
              [1, 2].contains(access.binding.current), access.binding.sequence > 0,
              [access.registrationAlias, access.binding.proposal, access.binding.evidence].allSatisfy({
                  !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
                      && $0.rangeOfCharacter(from: .controlCharacters) == nil
                      && !$0.contains("/") && !$0.contains("\\") && !$0.contains("@")
              }) else { return nil }
        return survey.liveRule(scope: scope, binding: access.binding, checkedAt: time)
    }

    /// Exists for one synchronous desk look only. Every selected folder must
    /// have a complete check against the same committed projection.
    final class Search {
        private struct Check {
            let scope: PhoneCacheOffer.Scope
            let root: PhoneCacheOffer.Root
            let selection: CacheSurvey.Selection
        }
        let link: CacheTrialLink
        let live: PhoneCacheDesk.Live
        let survey: CacheSurvey
        let now: () -> Date
        let selected: () -> Bool
        private var bytes: Data?
        private var terms: Terms?
        private var checks: [String: Check] = [:]
        private var checked: Date
        private(set) var failure: Hold?

        init(link: CacheTrialLink, live: PhoneCacheDesk.Live, survey: CacheSurvey, at time: Date,
             now: @escaping () -> Date, selected: @escaping () -> Bool) {
            self.link = link
            self.live = live
            self.survey = survey
            self.now = now
            self.selected = selected
            checked = time
        }

        func fail(_ reason: Hold) {
            if failure == nil { failure = reason }
        }

        private func current(_ scope: PhoneCacheOffer.Scope) -> CacheSurvey.Live? {
            let project = ReadableProject.id(path: scope.root.path)
            guard selected(), let value = link.authorized(.survey, project: project, expected: live,
                                                           survey: survey, at: checked),
                  value.scope == scope, selected() else { fail(.authority); return nil }
            let time = now()
            guard time.timeIntervalSince1970.isFinite, time >= checked else { fail(.changed); return nil }
            checked = time
            return (scope, value.binding, time)
        }

        func candidates(scope: PhoneCacheOffer.Scope, root: PhoneCacheOffer.Root, at time: Date,
                        activity: CacheActivity, record: CacheRecord, eligible: (BuildCache) -> Bool,
                        observed: ([CacheCandidate]) -> Void) -> [CacheCandidate]? {
            guard failure == nil, let tick = Int(exactly: time.timeIntervalSince1970.rounded(.down)),
                  let selection = CacheSurvey.candidates(scope: scope, now: time, activity: activity,
                      record: record, eligible: { cache in
                          // A walk can find other projects. A nested project needs its
                          // own selection, and workspace metadata cannot select one.
                          cache.project.utf8.elementsEqual(root.path.utf8) && eligible(cache)
                      }, current: { self.current(scope) }, read: {
                          if self.bytes == nil {
                              guard let data = self.link.project(tick),
                                    let terms = try? JSONDecoder().decode(Terms.self, from: data) else { return nil }
                              self.terms = terms
                              self.bytes = data
                          }
                          return self.bytes
                      }, observed: observed) else { fail(.projection); return nil }
            guard CacheScan.audit?.complete == true, PhoneCacheOffer.Root(scope.root) == root else {
                fail(.incomplete)
                return nil
            }
            checks[ReadableProject.id(path: scope.root.path)] = Check(scope: scope, root: root, selection: selection)
            return selection.rows
        }

        /// The saved C4 proposal and C5 pin precede this fact. Recheck after
        /// local I/O too. Only a complete C4 receipt can later expose an Entry.
        func save(_ proposal: PhoneCacheDesk.Proposal, for offer: PhoneCacheOffer, ledger: CacheLedger) -> Bool {
            let scope = proposal.scope
            guard let terms, let check = checks[ReadableProject.id(path: scope.root.path)],
                  let audit = check.selection.audit(proposal, current: { self.current(scope) }),
                  let grant = current(scope), check.selection.valid(current: { grant }),
                  grant.checkedAt < offer.expires else { fail(.changed); return false }
            do {
                guard try ledger.read().hostSequence == proposal.stamp.sequence else { fail(.stamp); return false }
                let fact = try Fact(audit, proposal: proposal, terms: terms, grant: grant)
                let file = try link.file(proposal.offer)
                let bytes = try JSONEncoder().encode(fact)
                guard try file.read() == nil else { fail(.storage); return false }
                try file.write(bytes, permissions: 0o600)
                guard try file.read() == bytes else { fail(.storage); return false }
                return true
            } catch { fail(.storage); return false }
        }

        func valid(_ offer: PhoneCacheOffer?) -> Bool {
            guard failure == nil, checks.count == live.folders.count, !checks.isEmpty else {
                fail(.incomplete)
                return false
            }
            for check in checks.values {
                guard PhoneCacheOffer.Root(check.scope.root) == check.root,
                      check.selection.valid(current: { self.current(check.scope) }) else {
                    fail(.changed)
                    return false
                }
            }
            guard let offer else { return true }
            guard let chosen = checks[ReadableProject.id(path: offer.scope.root.path)],
                  chosen.selection.valid(current: { self.current(offer.scope) }),
                  PhoneCacheOffer.Root(offer.scope.root) == chosen.root, checked < offer.expires else {
                fail(.changed)
                return false
            }
            return true
        }
    }
}
