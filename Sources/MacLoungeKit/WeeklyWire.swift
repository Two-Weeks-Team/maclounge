import CryptoKit
import Foundation

/// Local only. Invalidate before notifying the main actor, including during a USB wait.
public final class WeeklyWindow: @unchecked Sendable, Equatable {
    public let deadline: ContinuousClock.Instant
    private let lock = NSLock()
    private var open = true

    public init(until deadline: ContinuousClock.Instant) { self.deadline = deadline }

    public func end() {
        lock.lock()
        open = false
        lock.unlock()
    }

    public var current: Bool {
        lock.lock()
        defer { lock.unlock() }
        return open && .now < deadline
    }

    public static func == (lhs: WeeklyWindow, rhs: WeeklyWindow) -> Bool { lhs === rhs }
}

/// A single local attestation. The two owners must independently establish the
/// same opaque generations, period and publication. Never deserialize a permit.
public struct WeeklyPermit: Equatable, Sendable {
    public var registrationTag: String
    public var device, registration, reader, sharing, selection, connection, publication: UUID
    public var fromUTC, asOfUTC, verifiedThroughUTC: Int64
    public var format: CacheMetricSummary.Format
    public var window: WeeklyWindow
    public var name: String?
    public var zone: TimeZone

    public init(registrationTag: String, device: UUID, registration: UUID, reader: UUID,
                sharing: UUID, selection: UUID, connection: UUID, publication: UUID,
                fromUTC: Int64, asOfUTC: Int64, verifiedThroughUTC: Int64,
                format: CacheMetricSummary.Format = .v1, window: WeeklyWindow,
                name: String? = nil, zone: TimeZone = .gmt) {
        self.registrationTag = registrationTag
        self.device = device
        self.registration = registration
        self.reader = reader
        self.sharing = sharing
        self.selection = selection
        self.connection = connection
        self.publication = publication
        self.fromUTC = fromUTC
        self.asOfUTC = asOfUTC
        self.verifiedThroughUTC = verifiedThroughUTC
        self.format = format
        self.window = window
        self.name = name
        self.zone = zone
    }

    /// A verified local period can be displayed before any summary may be requested.
    public func allowsPeriod(_ tag: String?) -> Bool {
        let (_, overflow) = fromUTC.addingReportingOverflow(604_800)
        return !registrationTag.isEmpty && registrationTag == tag && window.current
            && !overflow && fromUTC >= 0 && fromUTC <= asOfUTC
            && asOfUTC <= verifiedThroughUTC && verifiedThroughUTC < Int64.max
    }

    public func allows(_ tag: String?) -> Bool {
        allowsPeriod(tag) && fromUTC + 604_800 <= asOfUTC
    }

    /// Only a fresh per-read correlation value crosses the already authenticated
    /// channel. Local names, IDs, time zones and the registration tag stay local.
    public func read(id: UUID, step: UInt64, session: WeeklyWindow) -> WeeklyRead {
        let scope = [id, device, registration, reader, sharing, selection, connection, publication]
            .map(\.uuidString).joined(separator: "/")
        let value = "weekly/1/\(scope)/\(fromUTC)/\(asOfUTC)/\(format.rawValue)/\(step)"
        return WeeklyRead(id: id, step: step, binding: Data(SHA256.hash(data: Data(value.utf8))),
                          permit: window, session: session)
    }
}

/// Synchronous checks against an installed local snapshot. No service calls.
/// Rotate generations even across brief withdrawals. End the old window first.
@MainActor public protocol WeeklyOwner: AnyObject {
    var weeklyChanged: (@MainActor () -> Void)? { get set }
    func verifiedWeek() -> WeeklyPermit?
    func selectedFormat(for question: UUID) -> CacheMetricSummary.Format?
}

extension WeeklyOwner {
    public func selectedFormat(for question: UUID) -> CacheMetricSummary.Format? { .v1 }
}

/// One question for the open sheet. Further steps only confirm continued visibility.
public struct WeeklyRead: Codable, Equatable, Sendable {
    public let id: UUID
    public let step: UInt64
    fileprivate let binding: Data
    fileprivate var permit, session: WeeklyWindow?
    private enum CodingKeys: String, CodingKey { case id, step, binding }

    fileprivate var canSend: Bool { permit?.current == true && session?.current == true }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.step == rhs.step && lhs.binding == rhs.binding
    }
}

/// Only step zero carries the original validated summary. Later replies cannot
/// replace it or re-open a previously interrupted read.
public struct WeeklyPage: Codable, Equatable, Sendable {
    public let read: WeeklyRead
    public let data: Data?

    /// A local caller cannot turn arbitrary bytes into a sendable weekly page.
    /// A decoded page has no local windows and cannot be forwarded either.
    public init?(read: WeeklyRead, data: Data?, permit: WeeklyPermit, registration: String?) {
        guard let session = read.session, read.permit === permit.window, read.canSend,
              permit.allows(registration),
              read == permit.read(id: read.id, step: read.step, session: session),
              (read.step == 0) == (data != nil) else { return nil }
        if let data {
            guard CacheMetricSummary.read(data, fromUTC: permit.fromUTC, asOfUTC: permit.asOfUTC,
                                          format: permit.format, current: { read.canSend }) != nil else { return nil }
        }
        self.read = read
        self.data = data
    }
}

extension MacPoll {
    public var allowsWeekly: Bool {
        guard phoneSharing == .receive, sharingStopPending != true, cacheShared == true,
              let storage, storage.withheld != true, sharingRevision != nil, let choice = projectQuestion,
              choice.paused != true, choice.unsaved != true, !choice.reading.isEmpty else { return false }
        let known = Set(choice.projects.map(\.id))
        return choice.reading.allSatisfy { !$0.isEmpty && known.contains($0) }
    }

    /// Fit the room first. A large optional summary never displaces a receipt,
    /// action or room. Send the exact ciphertext that passed the outer limit.
    public func sealedWeeklyPoll(key: Data, context: SessionCipher.Context) throws -> MacRequest {
        if let weekly, allowsWeekly, weekly.read.canSend,
           let box = try? SessionCipher.seal(self, key: key, context: context, direction: .toPhone),
           (try? Wire.encode(MacRequest.poll(box))) != nil, weekly.read.canSend {
            return .poll(box)
        }
        var ordinary = self
        ordinary.weekly = nil
        return .poll(try SessionCipher.seal(ordinary, key: key, context: context, direction: .toPhone))
    }

    public func includingWeekly(_ page: WeeklyPage?) -> Self {
        var copy = self
        copy.weekly = allowsWeekly && page?.read.canSend == true ? page : nil
        return copy
    }
}

extension PhoneStatus {
    public func sealedWeeklyStatus(key: Data, context: SessionCipher.Context, read: WeeklyRead?) throws
        -> (data: Data, included: Bool) {
        var reply = self
        if let read, read.canSend, sharingAnswer == nil, projectAnswer == nil {
            reply.weeklyRead = read
            if let box = try? SessionCipher.seal(reply, key: key, context: context, direction: .toMac),
               (try? Wire.encode(PhoneReply.status(box))) != nil, read.canSend {
                return (box, true)
            }
        }
        reply.weeklyRead = nil
        return (try SessionCipher.seal(reply, key: key, context: context, direction: .toMac), false)
    }
}
