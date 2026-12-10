import Foundation

/// The phone side of storage requests: one request at a time, each settled by the Mac's reply.
/// A reply that arrives after the phone gave up on its request still settles it.
public struct StorageFlow: Equatable, Sendable {
    /// Listing and selecting answer within this long. Moving a large file has no limit while the link stays up.
    public static let quickLimit: TimeInterval = 15

    public enum Step: Equatable, Sendable {
        case idle
        case waiting(StorageRequest)
        /// The phone stopped waiting before the Mac answered.
        case unconfirmed(StorageRequest)
    }

    public private(set) var notice: StorageNotice?
    public private(set) var step: Step = .idle
    /// The latest folder listing.
    public private(set) var listing: StorageReply?
    /// The file Finder confirmed as selected, which is the only file a move can name.
    public private(set) var revealed: StorageFile?
    /// The latest reply other than a listing, shown as the result of the last step.
    public private(set) var result: StorageReply?
    /// A move the phone stopped waiting for before starting another step. Its late reply still settles it.
    public private(set) var lostMove: StorageRequest?
    private var delivered = false
    private var expiresAt: TimeInterval?
    private var acknowledge: UUID?

    public init() {}

    public var isWaiting: Bool {
        if case .waiting = step { return true }
        return false
    }

    public var openSuggestion: StorageNotice? { notice.flatMap { $0.resolved ? nil : $0 } }

    @discardableResult
    public mutating func submit(_ kind: StorageRequest.Kind, now: TimeInterval) -> StorageRequest? {
        guard !isWaiting else { return nil }
        if case let .move(file, _) = kind, revealed?.id != file { return nil }
        if case let .unconfirmed(lost) = step, case .move = lost.kind { lostMove = lost }
        let request = StorageRequest(kind: kind)
        step = .waiting(request)
        delivered = false
        if case .move = kind { expiresAt = nil } else { expiresAt = now + Self.quickLimit }
        // A selection confirmed in Finder is good for one move, or until the next listing.
        switch kind {
        case .scan, .move: revealed = nil
        case .reveal: break
        }
        result = nil
        return request
    }

    /// The storage field of the next status to the Mac. A request is sent once.
    public mutating func outbound() -> PhoneStorage? {
        var request: StorageRequest?
        if case let .waiting(waiting) = step, !delivered {
            delivered = true
            request = waiting
        }
        guard request != nil || acknowledge != nil else { return nil }
        return PhoneStorage(request: request, acknowledged: acknowledge)
    }

    public mutating func receive(_ storage: MacStorage?, now: TimeInterval) {
        expire(now: now)
        guard let storage else { return }
        if let notice = storage.notice {
            // A new stretch of low space starts over. A request in flight still gets its reply.
            if let earlier = self.notice, earlier.id != notice.id {
                listing = nil
                revealed = nil
                result = nil
            }
            self.notice = notice
        }
        guard let reply = storage.reply else { return }
        acknowledge = reply.request
        let request: StorageRequest
        switch step {
        case let .waiting(waiting) where waiting.id == reply.request && delivered:
            request = waiting
            step = .idle
            expiresAt = nil
        case let .unconfirmed(lost) where lost.id == reply.request:
            request = lost
            step = .idle
        default:
            guard let lostMove, lostMove.id == reply.request else { return }
            request = lostMove
            self.lostMove = nil
        }
        switch (request.kind, reply.outcome) {
        case (.scan, .listed):
            listing = reply
            revealed = nil
        case (.reveal, .revealed):
            revealed = reply.file
            result = reply
        case (.move, .moved), (.move, .needsAttention):
            revealed = nil
            if let listing, let moved = reply.file {
                self.listing = StorageReply(request: listing.request, outcome: listing.outcome, folder: listing.folder,
                                            files: listing.files?.filter { $0.id != moved.id },
                                            destinations: listing.destinations)
            }
            result = reply
        default:
            if case .reveal = request.kind { revealed = nil }
            result = reply
        }
    }

    public mutating func expire(now: TimeInterval) {
        guard case let .waiting(request) = step, let expiresAt, now >= expiresAt else { return }
        step = .unconfirmed(request)
        self.expiresAt = nil
    }

    /// The link went stale or the app left the foreground. A late reply can still settle the request.
    public mutating func disconnected() {
        guard case let .waiting(request) = step else { return }
        step = .unconfirmed(request)
        expiresAt = nil
    }}
