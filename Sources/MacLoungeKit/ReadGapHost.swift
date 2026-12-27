import CryptoKit
import Foundation

/// One serial owner in MacLink. Neither an observation nor a reply supplies the
/// observer's identity or permissions. These come from a current local grant.
public final class ReadGapHost {
    private typealias Gap = ReadGapConsent

    public struct Time: Equatable, Sendable {
        public let now, uptime: TimeInterval
        public init(now: TimeInterval, uptime: TimeInterval) {
            self.now = now
            self.uptime = uptime
        }
        public static var current: Time {
            Time(now: Date().timeIntervalSince1970, uptime: ProcessInfo.processInfo.systemUptime)
        }
        fileprivate func follows(_ earlier: Time) -> Bool {
            earlier.now >= 0 && earlier.uptime >= 0 &&
                (0...StorageLimits.longestSampleGap).contains(now - earlier.now) &&
                (0...StorageLimits.longestSampleGap).contains(uptime - earlier.uptime)
        }
    }

    /// A verified assignment for this device and volume. Replace the epoch on
    /// revocation. An unknown agent, grant or current list supplies no value.
    public struct Grant: Equatable, Sendable {
        public var phone: ReadGapConsent.Phone
        public var epoch, agent, agentMac: String
        // Keep AC's assignment epoch intact. Installed grants additionally bind
        // the durable decision to the physical device, appointment and ML consent.
        public var sourceBinding: [String]
        public var volume: UUID
        public var canRead, canPropose, alreadyListed: Bool
        public var validFrom, validUntil: TimeInterval

        public init(phone: ReadGapConsent.Phone, epoch: String, volume: UUID, agent: String, agentMac: String,
                    canRead: Bool, canPropose: Bool, alreadyListed: Bool,
                    validFrom: TimeInterval, validUntil: TimeInterval, sourceBinding: [String] = []) {
            self.phone = phone
            self.epoch = epoch
            self.sourceBinding = sourceBinding
            self.volume = volume
            self.agent = agent
            self.agentMac = agentMac
            self.canRead = canRead
            self.canPropose = canPropose
            self.alreadyListed = alreadyListed
            self.validFrom = validFrom
            self.validUntil = validUntil
        }
        fileprivate func matches(_ other: Grant) -> Bool {
            phone == other.phone && epoch == other.epoch && volume == other.volume &&
                agent == other.agent && agentMac == other.agentMac && sourceBinding == other.sourceBinding
        }
    }

    public struct Live: Sendable {
        public var registration: String?
        public var diskShared: Bool
        public var sharing: PhoneSharing
        public var grant: Grant?
        /// A confirmed withdrawal can arrive during a ledger write. Loss of a
        /// current snapshot alone does not retire an accepted decision.
        public var authorityRetired: Bool

        public init(registration: String?, diskShared: Bool, sharing: PhoneSharing, grant: Grant?,
                    authorityRetired: Bool = false) {
            self.registration = registration
            self.diskShared = diskShared
            self.sharing = sharing
            self.grant = grant
            self.authorityRetired = authorityRetired
        }

        fileprivate func verified(at stamp: Time) -> Grant? {
            guard !authorityRetired, diskShared, sharing.sends, let grant, let registration, registration == grant.phone.registration,
                  grant.agentMac == grant.phone.mac, grant.validFrom.isFinite, grant.validUntil.isFinite,
                  grant.validFrom <= stamp.now, stamp.now < grant.validUntil,
                  [registration, grant.phone.mac, grant.phone.generation, grant.epoch, grant.agent].allSatisfy({
                      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  }) else { return nil }
            return grant
        }

        // Both grants must cover the entire interval. Renewal does not
        // retroactively authorize an earlier measurement or extend a reply.
        fileprivate func continuing(_ prior: Grant, since stamp: Time, at now: Time) -> Grant? {
            guard now.follows(stamp), now.now < prior.validUntil, let next = verified(at: now),
                  next.matches(prior), next.validFrom <= stamp.now else { return nil }
            return next
        }

        // An unavailable snapshot can suspend an acceptance. A verified new
        // binding must permanently retire the previous one even if A returns.
        fileprivate func replaces(_ prior: Grant, at time: Time) -> Bool {
            if authorityRetired || registration != prior.phone.registration { return true }
            guard let next = verified(at: time) else { return false }
            return !next.matches(prior)
        }
    }

    public struct Frame: Sendable {
        public let card: ReadGapCard
        public let receipt: SharingReceipt?
        fileprivate let token: UUID
    }

    // Reserve a range once per launch or exhaustion rather than committing
    // a counter on every poll. A restart skips unused values. This is a
    // delivery number per registration, not the offset in the sample log.
    private struct Delivery {
        let mac: String
        let registration: String
        var current: UInt64
        let limit: UInt64
    }
    private var delivery: Delivery?

    private func nextDelivery(for phone: Gap.Phone) throws -> UInt64 {
        if var run = delivery, run.mac == phone.mac, run.registration == phone.registration,
           run.current < run.limit {
            run.current += 1
            delivery = run
            return run.current
        }
        let key = try Self.digest([phone.mac, phone.registration])
        let file = DurableFile(url: folder.appendingPathComponent("Delivery-\(key).json"))
        let span: UInt64 = 65_536
        let prior = try file.read().map { try JSONDecoder().decode(UInt64.self, from: $0) } ?? 0
        guard prior.isMultiple(of: span), prior <= UInt64.max - span else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let limit = prior + span
        try file.write(JSONEncoder().encode(limit), permissions: 0o600)
        delivery = Delivery(mac: phone.mac, registration: phone.registration, current: prior + 1, limit: limit)
        return prior + 1
    }

    private let folder: URL
    private let clock: () -> Time
    private var binding: Grant?
    private var ledger: Gap?
    private var view: Gap.View?
    private var snapshot: Gap.Context?
    private var samples = ReadGapSamples(comparingIntervals: true)
    private var sequence: UInt64 = 0
    private var last, firstFailure: Time?
    private var receipt: SharingReceipt?
    private var outstanding: UUID?

    public init(folder: URL, clock: @escaping () -> Time = { .current }) {
        self.folder = folder
        self.clock = clock
    }

    private static func digest(_ fields: [String]) throws -> String {
        let data = try JSONEncoder().encode(fields)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // Keep only the last ledger's digest. A temporary pause can drop all
    // memory, but a later verified replacement must still retire the old file.
    private var selection: DurableFile {
        DurableFile(url: folder.appendingPathComponent("CurrentReadGap"))
    }

    private func name(for phone: Gap.Phone) throws -> String {
        try Self.digest([phone.mac, phone.registration, phone.generation])
    }

    private func store(named name: String) -> Gap {
        let file = DurableFile(url: folder.appendingPathComponent("ReadGap-\(name).json"))
        return Gap(file: file, comparingIntervals: true)
    }

    private func selectedName() throws -> String? {
        guard let data = try selection.read() else { return nil }
        guard data.count == 64, data.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Losing a route ends the in-flight answer. Local sampling may still be continuous.
    public func interrupt() {
        receipt = nil
        outstanding = nil
    }

    // Transport interruption alone does not discard authorized local readings.
    // An observation break also invalidates the poll and its retained evidence.
    private func breakObservation() {
        interrupt()
        samples.invalidate()
        firstFailure = nil
        last = nil
        snapshot?.samples = []
    }

    /// End a pending offer and its evidence even if permission returns before
    /// the next poll. An accepted detector needs only continuing read access.
    public func stopProposing() throws {
        if view?.phase == .accepted { interrupt() }
        else { try pause() }
    }

    /// Permission or registration changed between polls. No extra disk measurement.
    public func pause(removing: Bool = false) throws {
        breakObservation()
        defer { view = nil; ledger = nil; binding = nil; snapshot = nil }
        if removing, let previous = try selectedName() { try store(named: previous).retire() }
        guard let ledger, var c = snapshot else { return }
        c.samples = []
        c.canRead = false
        c.canPropose = false
        if removing { c.phone = nil }
        _ = try ledger.update(.check) { c }
    }

    /// Exactly once per attempted capacity reading, before preparing this poll.
    /// The local scope closure is read-only and may also be called inside the ledger lock.
    public func observe(_ disk: DiskReading, at stamp: Time, connected: Bool,
                        current: () -> Live) throws -> Frame? {
        outstanding = nil
        let live = current()
        let observed = clock()
        guard observed.follows(stamp), let grant = live.verified(at: stamp), observed.now < grant.validUntil else {
            try pause(removing: live.authorityRetired || (binding.map { live.replaces($0, at: observed) } ?? false))
            return nil
        }
        if let old = binding {
            if !old.matches(grant) {
                try pause(removing: true)
            } else if old.validUntil < grant.validFrom {
                // Even with the same epoch the two leases can leave a known gap.
                try pause()
            }
        }
        let sameVolume = disk.volumeID == grant.volume
        var c = Gap.Context(mac: grant.phone.mac, volume: disk.volumeID?.uuidString ?? "",
                            agent: grant.agent, agentMac: grant.agentMac, canRead: sameVolume && grant.canRead,
                            canPropose: sameVolume && grant.canPropose, phone: grant.phone,
                            alreadyListed: grant.alreadyListed, requiredFailures: 3, now: stamp.now, samples: [])
        c.comparingIntervals = true
        // Bind the saved decision to the observer and disk even if a provider reuses its epoch ID.
        c.authorityEpoch = try Self.digest([grant.epoch, grant.agent, grant.agentMac, grant.volume.uuidString] + grant.sourceBinding)
        if ledger == nil {
            // Per registration generation. The phone key and opaque IDs are never filenames.
            let name = try name(for: grant.phone)
            let previous = try selectedName()
            let store = store(named: name)
            if let previous, previous != name {
                try self.store(named: previous).retire()
                try store.retire()
            }
            // The first check after launch has no proof of uninterrupted sampling.
            view = try store.update(.check) { c }
            if previous == nil, view?.phase == .accepted {
                // An existing, still authorized ledger predating this index.
                try selection.write(Data(name.utf8), permissions: 0o600)
            }
            sequence = max(sequence, view?.proposal.finding.samples.last?.sequence ?? 0)
            ledger = store
        }
        binding = grant
        guard let ledger, sequence < UInt64.max else { try pause(); return nil }
        if let last {
            guard stamp.now > last.now, stamp.uptime > last.uptime else { try pause(); return nil }
            if !stamp.follows(last) { samples.invalidate(); firstFailure = nil }
        }
        last = stamp
        sequence += 1
        // The saved acceptance is this detector's only local list entry. A signal
        // already present elsewhere, or a terminal decision, must not build new proof.
        switch view?.phase {
        case .accepted: c.alreadyListed = true
        case .pending, nil: if c.alreadyListed { c.canRead = false }
        case .rejected, .revoked, .withdrawn, .blocked: c.canRead = false
        }
        if disk.result != .failed || !c.canRead || !(c.canPropose || c.alreadyListed) {
            firstFailure = nil
        } else if firstFailure == nil {
            firstFailure = stamp
        }
        // Count no more elapsed time than both clocks have actually covered.
        let measured = firstFailure.map { min(stamp.now, $0.now + (stamp.uptime - $0.uptime)) } ?? stamp.now
        c = samples.record(disk, sequence: sequence, measuredAt: measured, current: c,
                           pending: view?.phase == .pending ? view?.proposal : nil,
                           holdUntilConnected: view == nil)
        snapshot = c
        let discover = view == nil && connected && c.canPropose && !c.alreadyListed &&
            c.samples.count >= 3 && c.samples.first.map { measured - $0.measuredAt >= 120 } == true
        guard discover || view != nil else { return nil }
        let event: Gap.Event = discover ? .discover(expires: stamp.now + 900) : .check
        var stopped = false
        view = try ledger.update(event) {
            let check = refreshed(c, grant: grant, stamp: stamp, live: current())
            stopped = breaksObservation(c, check)
            return check
        }
        // The first discovery may have no record to retire. Drop its proof too.
        // pause can touch the ledger, so call it only after update releases its lock.
        guard !stopped, let view else { try pause(); return nil }
        if discover {
            try selection.write(Data(try name(for: grant.phone).utf8), permissions: 0o600)
        }
        guard connected else { return nil }
        let number = try nextDelivery(for: grant.phone)
        // Reading or committing the file may have taken time. Recheck the same scope
        // before exposing either the saved decision or the in-flight receipt.
        guard try permitsSend(view, grant: grant, stamp: stamp, live: current()) else { return nil }
        let count = view.detection?.samples.first.flatMap { Int(exactly: sequence - $0.sequence + 1) }
        let token = UUID()
        outstanding = token
        let card = view.card(currentCount: count).stamped(sequence: number, measuredAt: stamp.now)
        return Frame(card: card, receipt: receipt, token: token)
    }

    /// Revalidate on the serial owner after each transport receives its
    /// challenge. A failed route cannot lend a stale frame to the next one.
    public func maySend(_ frame: Frame, current: () -> Live) throws -> Bool {
        guard frame.token == outstanding, let grant = binding, let stamp = last, let view,
              frame.card.id == view.proposal.id, frame.card.phase == view.phase,
              frame.receipt == receipt else { return false }
        return try permitsSend(view, grant: grant, stamp: stamp, live: current())
    }

    private func permitsSend(_ view: Gap.View, grant: Grant, stamp: Time, live: Live) throws -> Bool {
        let now = clock()
        guard let scope = live.continuing(grant, since: stamp, at: now),
              scope.canRead == grant.canRead, scope.canPropose == grant.canPropose,
              scope.alreadyListed == grant.alreadyListed,
              view.phase != .pending || now.now < view.proposal.expires else {
            try pause(removing: live.replaces(grant, at: now))
            return false
        }
        return true
    }

    /// Only called for the authenticated response to this precise poll, after applying sharing changes.
    @discardableResult
    public func receive(_ status: PhoneStatus, from registration: String, for frame: Frame,
                        current: () -> Live) throws -> SharingReceipt? {
        guard let ledger, let grant = binding, let c = snapshot, let stamp = last,
              registration == grant.phone.registration else { return nil }
        let live = current()
        let first = refreshed(c, grant: grant, stamp: stamp, live: live)
        var stopped = breaksObservation(c, first)
        // A verified owner can still stop the accepted item while reading is paused.
        // An authenticated status with no choice can also reveal a loss of authority.
        let revoking = view?.phase == .accepted && status.readGapAnswer?.choice == .revoke
        guard first.permitsAnswer, !stopped || revoking,
              outstanding == frame.token, status.sharingAnswer == nil, let answer = status.readGapAnswer,
              answer.proposal == frame.card.id, answer.revision == frame.card.revision else {
            if stopped { try pause(removing: first.phone == nil) }
            return nil
        }
        var interrupted = false
        func latest() -> Gap.Context {
            var check = refreshed(c, grant: grant, stamp: stamp, live: current())
            if breaksObservation(c, check) { stopped = true }
            if !check.permitsAnswer || (stopped && !revoking) { interrupted = true }
            if interrupted { check.permitsAnswer = false }
            return check
        }
        let result = try ledger.receive(status, from: grant.phone, sharing: live.sharing, current: latest)
        if result?.saved == true {
            view = try ledger.update(.check, current: latest)
        }
        if interrupted { try pause(); return nil }
        if stopped { breakObservation() }
        if let result { receipt = result }
        return result
    }

    private func breaksObservation(_ before: Gap.Context, _ check: Gap.Context) -> Bool {
        if !check.permitsAnswer || (before.canRead && !check.canRead) { return true }
        // Proposal permission is needed only until the user has decided.
        guard view == nil || view?.phase == .pending else { return false }
        return before.canPropose && !before.alreadyListed && (!check.canPropose || check.alreadyListed)
    }

    private func refreshed(_ snapshot: Gap.Context, grant: Grant, stamp: Time, live: Live) -> Gap.Context {
        var c = snapshot
        let time = clock()
        c.now = time.now
        guard let scope = live.continuing(grant, since: stamp, at: time) else {
            c.permitsAnswer = false
            c.samples = []
            c.canRead = false
            c.canPropose = false
            if live.replaces(grant, at: time) { c.phone = nil }
            return c
        }
        c.canRead = c.canRead && scope.canRead
        c.canPropose = c.canPropose && scope.canPropose
        c.alreadyListed = c.alreadyListed || scope.alreadyListed
        return c
    }
}
