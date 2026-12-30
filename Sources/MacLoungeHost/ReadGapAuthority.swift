import Foundation
import MacLoungeKit

/// In-process boundary for an installed, authenticated owner service. Only that service
/// can supply Source. There is no file, environment, phone or pairing fallback.
@MainActor public final class ReadGapAuthority {
    public typealias Time = ReadGapHost.Time

    /// A live owner subscription must invalidate this token *before* a scope,
    /// consent, list or service change. This also works during a synchronous save.
    /// The service must persist a new epoch for a replacement or withdrawal.
    public final class Validity: @unchecked Sendable, Equatable {
        fileprivate enum State { case current, suspended, revoked }
        private let lock = NSLock()
        private var value: State = .current
        public init() {}
        public static func == (lhs: Validity, rhs: Validity) -> Bool { lhs === rhs }
        public func end(revoked: Bool) {
            lock.lock()
            defer { lock.unlock() }
            if value != .revoked { value = revoked ? .revoked : .suspended }
        }
        fileprivate var state: State {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    public struct Window: Codable, Equatable, Sendable {
        public var from, until: UInt64
        public init(from: UInt64, until: UInt64) { self.from = from; self.until = until }
        fileprivate func contains(_ now: UInt64) -> Bool {
            from <= now && now < until && until <= 9_007_199_254_740_991
        }
    }

    /// Values from the authenticated team.parent.v1 session, including the
    /// trusted time and sequence for this particular query.
    public struct Owner: Equatable, Sendable {
        public enum Clock: Sendable { case unverified, unixSeconds }
        public var id, deviceID, machine, physicalID: String
        public var sequence, now: UInt64
        public var clock: Clock
        public var window: Window
        public init(id: String, deviceID: String, machine: String, physicalID: String,
                    sequence: UInt64, now: UInt64, clock: Clock, window: Window) {
            self.id = id
            self.deviceID = deviceID
            self.machine = machine
            self.physicalID = physicalID
            self.sequence = sequence
            self.now = now
            self.clock = clock
            self.window = window
        }
    }

    /// The owner must independently confirm the current appointment and C6b
    /// assignment. A discovery response alone cannot establish these values.
    public struct Assignment: Codable, Equatable, Sendable {
        public struct Appointment: Codable, Equatable, Sendable {
            public var appointment_id: String
            public var epoch: UInt64
        }
        public var actor: String
        public var epoch: UInt64
        public var appointment: Appointment
        public var window: Window
        public init(actor: String, epoch: UInt64, appointmentID: String, appointmentEpoch: UInt64, window: Window) {
            self.actor = actor
            self.epoch = epoch
            appointment = Appointment(appointment_id: appointmentID, epoch: appointmentEpoch)
            self.window = window
        }
    }

    /// One approved ML purpose for one authenticated registration and observer.
    /// A nil membership means no complete current list for this device.
    public struct Permission: Equatable, Sendable {
        public var phone: ReadGapConsent.Phone
        public var physicalID: String
        public var volume: UUID
        public var actor, signal: String
        public var epoch: UInt64
        public var canRead, canPropose: Bool
        public var alreadyListed: Bool?
        public var validFrom, validUntil: TimeInterval
        public init(phone: ReadGapConsent.Phone, physicalID: String, volume: UUID, actor: String,
                    signal: String, epoch: UInt64, canRead: Bool, canPropose: Bool, alreadyListed: Bool?,
                    validFrom: TimeInterval, validUntil: TimeInterval) {
            self.phone = phone
            self.physicalID = physicalID
            self.volume = volume
            self.actor = actor
            self.signal = signal
            self.epoch = epoch
            self.canRead = canRead
            self.canPropose = canPropose
            self.alreadyListed = alreadyListed
            self.validFrom = validFrom
            self.validUntil = validUntil
        }
    }

    // Intentionally not Decodable. These are live, locally checked facts, not
    // fields taken on trust from the AC reply.
    public struct Source: Equatable, Sendable {
        public var registration: ReadGapConsent.Phone
        public var owner: Owner
        public var assignment: Assignment
        public var permission: Permission
        public var validity: Validity
        public init(registration: ReadGapConsent.Phone, owner: Owner, assignment: Assignment,
                    permission: Permission, validity: Validity) {
            self.registration = registration
            self.owner = owner
            self.assignment = assignment
            self.permission = permission
            self.validity = validity
        }
    }

    /// Recomputed by MacLink from this same sampler and registration.
    public struct Local: Equatable, Sendable {
        public var registration: String?
        public var diskShared: Bool
        public var sharing: PhoneSharing
        public var volume: UUID?
        public init(registration: String?, diskShared: Bool, sharing: PhoneSharing, volume: UUID?) {
            self.registration = registration
            self.diskShared = diskShared
            self.sharing = sharing
            self.volume = volume
        }
    }

    public struct Scope: Codable, Equatable, Sendable {
        let device, physical_id, registration, generation, volume: String
    }

    public struct Context: Encodable, Sendable {
        let scope: Scope
        let window: Window
        let expected_epoch: UInt64
    }

    /// Send command to the ordinary channel. Use this same command as expected,
    /// along with the other fields on the authenticated parent channel only.
    public struct Request: Sendable {
        public let command = #"{"protocol":"cottage.read-gap-authority.v1"}"#
        public let sequence, now: UInt64
        public let sessionID: String
        public let context: Context
        fileprivate let token = UUID()
        fileprivate let source: Source
        fileprivate let time: Time
    }

    private struct Reply: Decodable {
        let session_id, status, signal: String
        let sequence, checked_at: UInt64
        let assignment: Assignment
        let scope: Scope
        let can_read, can_propose: Bool

        // Every field of v1 is mandatory. Count object members, including
        // duplicates discarded by JSONDecoder, to reject expanded authority.
        static func parse(_ data: Data) -> Self? {
            guard let value = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
            var members = 0, quoted = false, escaped = false, digit = false
            for byte in data {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted.toggle() }
                else if !quoted {
                    // JSONDecoder also accepts integral floats and -0 for UInt64.
                    // AC ledger times, sequences and epochs are unsigned integers.
                    if byte == 45 || byte == 46 || (digit && (byte == 69 || byte == 101)) { return nil }
                    if byte == 58 { members += 1 }
                }
                digit = !quoted && (48...57).contains(byte)
            }
            // reply, scope, assignment, appointment and window
            return members == 9 + 5 + 4 + 2 + 2 ? value : nil
        }
    }

    private let host: ReadGapHost
    private var pending: Request?
    private var installed: (request: Request, grant: ReadGapHost.Grant)?
    private var lastTime: Time?
    private var lastSession: String?
    private var lastSequence: UInt64 = 0
    private var closedSessions = Set<String>()
    private var binding: [String]?
    private var retired = Set<[String]>()
    private var needsPause = false
    private var needsRetirement = false

    public init(host: ReadGapHost) { self.host = host }

    private func monotonic(_ time: Time) -> Bool {
        guard time.now.isFinite, time.uptime.isFinite, time.now >= 0, time.uptime >= 0 else { return false }
        if let lastTime, time.now < lastTime.now || time.uptime < lastTime.uptime { return false }
        lastTime = time
        return true
    }

    private static func matches(_ source: Source, _ local: Local, _ time: Time) -> Bool {
        let owner = source.owner, a = source.assignment, p = source.permission
        guard source.validity.state == .current, owner.clock == .unixSeconds,
              owner.sequence > 0, owner.window.contains(owner.now), a.window.contains(owner.now),
              source.registration == p.phone, a.epoch > 0, p.signal == ReadGapConsent.signal, p.alreadyListed != nil,
              owner.deviceID == p.phone.mac, owner.machine == p.phone.mac, owner.physicalID == p.physicalID,
              a.actor == p.actor, local.registration == p.phone.registration, local.diskShared, local.sharing.sends,
              local.volume == p.volume, p.volume.uuidString != "00000000-0000-0000-0000-000000000000",
              p.validFrom.isFinite, p.validUntil.isFinite, p.validFrom >= 0,
              p.validFrom <= Double(owner.now), p.validFrom <= time.now, time.now < p.validUntil,
              time.uptime.isFinite, time.uptime >= 0 else { return false }
        return [owner.id, owner.deviceID, owner.physicalID, a.actor, a.appointment.appointment_id,
                p.phone.registration, p.phone.generation].allSatisfy {
            !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func current(_ r: Request, _ local: Local, _ time: Time) -> Bool {
        matches(r.source, local, time) &&
            (0...StorageLimits.longestSampleGap).contains(time.now - r.time.now) &&
            (0...StorageLimits.longestSampleGap).contains(time.uptime - r.time.uptime) &&
            time.now < Double(min(r.source.owner.window.until, r.source.assignment.window.until))
    }

    private var withdrawn: Bool {
        needsRetirement || installed?.request.source.validity.state == .revoked || pending?.source.validity.state == .revoked
    }

    /// Call outside ledger operations. A failed durable retirement stays pending
    /// and blocks all installations until it can be completed.
    public func pause(removing: Bool = false) throws {
        needsRetirement = removing || withdrawn
        if needsRetirement, let binding { retired.insert(binding) }
        installed = nil
        pending = nil
        needsPause = true
        try host.pause(removing: needsRetirement)
        needsPause = false
        needsRetirement = false
    }

    /// Only a preverified local owner may start a query. Consume its sequence
    /// even on transport failure. A previous session cannot be reopened.
    public func begin(_ source: Source?, local: Local, at time: Time) throws -> Request? {
        if needsPause || pending != nil || installed.map({ !Self.current($0.request, local, time) }) == true {
            try pause()
        }
        guard let source, Self.matches(source, local, time), monotonic(time),
              source.owner.now == UInt64(exactly: time.now.rounded(.down)),
              !closedSessions.contains(source.owner.id) else { try pause(); return nil }
        let o = source.owner, p = source.permission, a = source.assignment
        if lastSession != o.id {
            if let lastSession { closedSessions.insert(lastSession); try pause() }
            lastSession = o.id
            lastSequence = 0
        }
        guard o.sequence > lastSequence else { try pause(); return nil }
        lastSequence = o.sequence
        guard p.canRead else { try pause(removing: true); return nil }
        let scope = Scope(device: o.deviceID, physical_id: o.physicalID, registration: p.phone.registration,
                          generation: p.phone.generation, volume: p.volume.uuidString.lowercased())
        let context = Context(scope: scope, window: a.window, expected_epoch: a.epoch)
        let request = Request(sequence: o.sequence, now: o.now, sessionID: o.id,
                              context: context, source: source, time: time)
        pending = request
        return request
    }

    /// Called once with the direct response and the independently rechecked current
    /// owner and ML inputs. A late completion cannot consume another request.
    @discardableResult
    public func finish(_ response: Data?, for request: Request, current: Source?,
                       local: Local, at time: Time) throws -> Bool {
        guard pending?.token == request.token else { return false }
        let source = request.source, a = source.assignment, p = source.permission
        guard !needsPause, current == source, Self.current(request, local, time), monotonic(time),
              installed?.request.source.validity.state != .revoked,
              let response, let value = Reply.parse(response),
              value.status == "ok", value.signal == ReadGapConsent.signal,
              value.session_id == request.sessionID, value.sequence == request.sequence,
              value.checked_at == request.now, value.scope == request.context.scope, value.assignment == a,
              let listed = p.alreadyListed else { try pause(); return false }
        let provenance = [p.physicalID, a.appointment.appointment_id, String(a.appointment.epoch), String(p.epoch)]
        let identity = [p.phone.mac, p.phone.registration, p.phone.generation, p.volume.uuidString,
                        a.actor, String(a.epoch)] + provenance
        guard !retired.contains(identity) else { try pause(); return false }
        if let binding, binding != identity { try pause(removing: true) }
        binding = identity
        guard value.can_read else { try pause(removing: true); return false }
        let grant = ReadGapHost.Grant(
            phone: p.phone, epoch: String(a.epoch), volume: p.volume, agent: a.actor,
            agentMac: value.scope.device, canRead: value.can_read && p.canRead,
            canPropose: value.can_propose && p.canPropose, alreadyListed: listed,
            validFrom: max(p.validFrom, Double(max(a.window.from, source.owner.window.from))),
            validUntil: min(p.validUntil, Double(min(a.window.until, source.owner.window.until))),
            sourceBinding: provenance)
        if let prior = installed?.grant, (prior.canPropose && !grant.canPropose)
            || (!prior.alreadyListed && grant.alreadyListed) {
            needsPause = true
            try host.stopProposing()
            needsPause = false
        }
        guard source.validity.state == .current else { try pause(); return false }
        installed = (request, grant)
        pending = nil
        return true
    }

    /// Synchronous memory-only check. The ledger can call this while locked.
    /// Any break is sticky until the serial owner records it outside that lock.
    public func live(_ local: Local, at time: Time) -> ReadGapHost.Live {
        var result = ReadGapHost.Live(registration: local.registration, diskShared: local.diskShared,
                                      sharing: local.sharing, grant: nil, authorityRetired: withdrawn)
        guard !needsPause, !result.authorityRetired else { return result }
        guard monotonic(time), pending.map({ Self.current($0, local, time) }) ?? true else {
            needsPause = true
            return result
        }
        guard let installed else { return result }
        if let pending {
            // Only a routine refresh under the very same live subscription
            // may use the old lease. Its original deadline never moves.
            var renewal = installed.request.source
            renewal.owner.sequence = pending.sequence
            renewal.owner.now = pending.now
            guard renewal == pending.source else { return result }
        }
        guard Self.current(installed.request, local, time) else {
            needsPause = true
            return result
        }
        result.grant = installed.grant
        return result
    }
}
