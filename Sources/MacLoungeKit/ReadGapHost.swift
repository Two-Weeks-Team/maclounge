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
        public var volume: UUID
        public var canRead, canPropose, alreadyListed: Bool
        public var validFrom, validUntil: TimeInterval

        public init(phone: ReadGapConsent.Phone, epoch: String, volume: UUID, agent: String, agentMac: String,
                    canRead: Bool, canPropose: Bool, alreadyListed: Bool,
                    validFrom: TimeInterval, validUntil: TimeInterval) {
            self.phone = phone
            self.epoch = epoch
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
                agent == other.agent && agentMac == other.agentMac
        }
    }

    public struct Live: Sendable {
        public var registration: String?
        public var diskShared: Bool
        public var sharing: PhoneSharing
        public var grant: Grant?

        public init(registration: String?, diskShared: Bool, sharing: PhoneSharing, grant: Grant?) {
            self.registration = registration
            self.diskShared = diskShared
            self.sharing = sharing
            self.grant = grant
        }

        fileprivate func verified(at stamp: Time) -> Grant? {
            guard diskShared, sharing.sends, let grant, let registration, registration == grant.phone.registration,
                  grant.agentMac == grant.phone.mac, grant.validFrom.isFinite, grant.validUntil.isFinite,
                  grant.validFrom <= stamp.now, stamp.now < grant.validUntil,
                  [registration, grant.phone.mac, grant.phone.generation, grant.epoch, grant.agent].allSatisfy({
                      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  }) else { return nil }
            return grant
        }
    }

    public struct Frame {
        public let card: ReadGapCard
        public let receipt: SharingReceipt?
        fileprivate let token: UUID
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

    /// Losing a route ends the in-flight answer. Local sampling may still be continuous.
    public func interrupt() {
        receipt = nil
        outstanding = nil
    }

    /// Permission or registration changed between polls. No extra disk measurement.
    public func pause(removing: Bool = false) throws {
        interrupt()
        samples.invalidate()
        firstFailure = nil
        last = nil
        defer { view = nil; ledger = nil; binding = nil; snapshot = nil }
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
        guard clock().follows(stamp), let grant = live.verified(at: stamp) else {
            try pause(removing: live.registration != binding?.phone.registration)
            return nil
        }
        if let old = binding, !old.matches(grant) {
            try pause(removing: true)
        }
        let sameVolume = disk.volumeID == grant.volume
        var c = Gap.Context(mac: grant.phone.mac, volume: disk.volumeID?.uuidString ?? "",
                            agent: grant.agent, agentMac: grant.agentMac, canRead: sameVolume && grant.canRead,
                            canPropose: sameVolume && grant.canPropose, phone: grant.phone,
                            alreadyListed: grant.alreadyListed, requiredFailures: 3, now: stamp.now, samples: [])
        c.comparingIntervals = true
        // Bind the saved decision to the observer and disk even if a provider reuses its epoch ID.
        c.authorityEpoch = try Self.digest([grant.epoch, grant.agent, grant.agentMac, grant.volume.uuidString])
        if ledger == nil {
            // Per registration generation. The phone key and opaque IDs are never filenames.
            let name = try Self.digest([grant.phone.mac, grant.phone.registration, grant.phone.generation])
            let file = DurableFile(url: folder.appendingPathComponent("ReadGap-\(name).json"))
            let store = Gap(file: file, comparingIntervals: true)
            // The first check after launch has no proof of uninterrupted sampling.
            view = try store.update(.check) { c }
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
        view = try ledger.update(event) { refreshed(c, grant: grant, stamp: stamp, live: current()) }
        guard connected, let view else { return nil }
        // Reading or committing the file may have taken time. Recheck the same scope
        // before exposing either the saved decision or the in-flight receipt.
        let sending = current()
        let now = clock()
        guard now.follows(stamp), let scope = sending.verified(at: now), scope.matches(grant),
              scope.canRead == grant.canRead, scope.canPropose == grant.canPropose,
              scope.alreadyListed == grant.alreadyListed,
              view.phase != .pending || now.now < view.proposal.expires else {
            try pause(removing: sending.registration != grant.phone.registration)
            return nil
        }
        let count = view.detection?.samples.first.flatMap { Int(exactly: sequence - $0.sequence + 1) }
        let token = UUID()
        outstanding = token
        return Frame(card: view.card(currentCount: count), receipt: receipt, token: token)
    }

    /// Only called for the authenticated response to this precise poll, after applying sharing changes.
    @discardableResult
    public func receive(_ status: PhoneStatus, from registration: String, for frame: Frame,
                        current: () -> Live) throws -> SharingReceipt? {
        guard outstanding == frame.token, let ledger, let grant = binding, let c = snapshot, let stamp = last,
              registration == grant.phone.registration, let answer = status.readGapAnswer,
              answer.proposal == frame.card.id, answer.revision == frame.card.revision else { return nil }
        let live = current()
        guard let now = live.verified(at: clock()), now.matches(grant) else {
            try pause(removing: live.registration != grant.phone.registration)
            return nil
        }
        guard status.sharingAnswer == nil else { return nil }
        let result = try ledger.receive(status, from: grant.phone, sharing: live.sharing) {
            self.refreshed(c, grant: grant, stamp: stamp, live: current())
        }
        if let result {
            receipt = result
            if result.saved {
                view = try ledger.update(.check) { refreshed(c, grant: grant, stamp: stamp, live: current()) }
            }
        }
        return result
    }

    private func refreshed(_ snapshot: Gap.Context, grant: Grant, stamp: Time, live: Live) -> Gap.Context {
        var c = snapshot
        let time = clock()
        c.now = time.now
        guard time.follows(stamp), let scope = live.verified(at: time), scope.matches(grant) else {
            c.samples = []
            c.canRead = false
            c.canPropose = false
            if live.registration != grant.phone.registration { c.phone = nil }
            return c
        }
        c.canRead = c.canRead && scope.canRead
        c.canPropose = c.canPropose && scope.canPropose
        c.alreadyListed = c.alreadyListed || scope.alreadyListed
        return c
    }
}
