import Foundation

/// The move the phone asked for most recently, kept until it has a result the Mac vouches for.
/// The phone saves it, so a relaunch asks the Mac about the same move instead of moving again.
public struct StorageMoveRecord: Codable, Equatable, Sendable {
    public let request: StorageRequest
    public let file: StorageFile
    public let destination: String
    public let folder: String?
    /// The Mac's answer. Nil while the result is not confirmed.
    public var reply: StorageReply?
    /// The result came while disk space was not shared, without its file and measurements. The phone asks
    /// for the full result once sharing resumes, also after a relaunch.
    public var fullResultPending: Bool?
    /// The person stopped asking the Mac about a move it could not confirm. `reply` then holds the last
    /// answer, which the Mac did not vouch for.
    public var stoppedChecking: Bool?

    public init(request: StorageRequest, file: StorageFile, destination: String, folder: String?,
                reply: StorageReply? = nil) {
        self.request = request
        self.file = file
        self.destination = destination
        self.folder = folder
        self.reply = reply
    }
}

/// The phone side of storage requests: one request at a time, each settled by the Mac's reply.
/// A reply that arrives after the phone gave up on its request still settles it.
public struct StorageFlow: Equatable, Sendable {
    /// Listing and selecting answer within this long.
    public static let quickLimit: TimeInterval = 15
    /// The Mac reports that it started a move within this long after the move was sent.
    public static let acceptLimit: TimeInterval = 15
    /// A move the Mac stops reporting for this long, without a reply, is no longer awaited.
    /// Moving a large file has no other limit while the Mac keeps reporting it.
    public static let quietLimit: TimeInterval = 10
    /// After the Mac says it cannot tell yet what happened to a move, it is asked again this much later.
    public static let recheckDelay: TimeInterval = 30

    public enum Step: Equatable, Sendable {
        case idle
        case waiting(StorageRequest)
        /// The phone stopped waiting before the Mac answered.
        case unconfirmed(StorageRequest)
    }

    public private(set) var notice: StorageNotice?
    /// How old `notice` was when the Mac last sent it.
    public private(set) var noticeAge: TimeInterval?
    /// The disk stage the Mac judged, from caution up, while disk space is shared.
    public private(set) var pressure: StorageAlert?
    /// How long ago the Mac raised it, when the Mac knows.
    public private(set) var pressureAge: TimeInterval?
    /// Test simulators the Mac's Disk Space offers, counted, while disk space is shared.
    public private(set) var simulators: SimulatorSummary?
    public private(set) var step: Step = .idle
    /// The latest folder listing.
    public private(set) var listing: StorageReply?
    private var reviewID: UUID?
    /// An old list or pending review was withdrawn without turning off disk sharing.
    public private(set) var reviewChanged = false
    /// The file Finder confirmed as selected, which is the only file a move can name.
    public private(set) var revealed: StorageFile?
    /// The latest reply other than a listing, shown as the result of the last step.
    public private(set) var result: StorageReply?
    /// A move rejected locally has a result to show but no durable move to look up.
    private var unsentMoveID: UUID?
    /// The latest move, with its result once the Mac confirms it.
    public private(set) var move: StorageMoveRecord?
    /// True while the Mac does not share disk space. Files, the selection and the suggestion are withdrawn.
    public private(set) var withheld = false
    /// A move picked up after a relaunch shows without its file and disks until the Mac's first answer says
    /// disk space is shared: it may have been withdrawn before the relaunch, or saved by an earlier version.
    private var awaitingSharing = false
    /// File, folder and disk names and free space measurements stay off screen while this is true.
    public var hidesNames: Bool { withheld || awaitingSharing }
    /// Disk space is shared again and the full result of the latest move, which the phone holds only in
    /// general terms, has been asked for but has not come yet.
    public var awaitingFullResult: Bool { refreshWhenShared && !hidesNames }
    private var delivered = false
    private var deliveredAt: TimeInterval?
    private var expiresAt: TimeInterval?
    private var workingAt: TimeInterval?
    private var acknowledge: UUID?
    /// The next lookup waits until then, after an answer that could not settle the move.
    private var lookupAfter: TimeInterval?
    /// The move's result came while disk space was not shared, without its file and measurements.
    /// Once sharing resumes the phone asks for the full result. Saved with the move.
    private var refreshWhenShared: Bool {
        get { move?.fullResultPending == true }
        set { move?.fullResultPending = newValue ? true : nil }
    }

    public init() {}

    /// Picks up a saved move after a relaunch: a confirmed result shows again, and an unconfirmed move is
    /// looked up on the Mac by its id. It is never sent again.
    public init(restoring record: StorageMoveRecord) {
        move = record
        awaitingSharing = true
        if let reply = record.reply {
            result = reply
            if reply.outcome == .notShared { refreshWhenShared = false }
        } else {
            step = .unconfirmed(record.request)
        }
    }

    public var isWaiting: Bool {
        if case .waiting = step { return true }
        return false
    }

    /// A list or Finder request can time out independently of a move that has since succeeded.
    public var unconfirmedReview: StorageRequest? {
        guard case let .unconfirmed(request) = step else { return nil }
        if case .move = request.kind { return nil }
        return request
    }

    public var openSuggestion: StorageNotice? { notice.flatMap { $0.resolved ? nil : $0 } }

    /// A move without a confirmed result. Only one may be unresolved at a time.
    public var unresolvedMove: StorageMoveRecord? { move.flatMap { $0.reply == nil ? $0 : nil } }

    /// The unresolved move the phone is no longer waiting on directly. Its late reply still settles it.
    public var lostMove: StorageRequest? {
        guard let unresolved = unresolvedMove else { return nil }
        if case let .waiting(request) = step, request.id == unresolved.request.id { return nil }
        return unresolved.request
    }

    /// The Mac's latest answer about the unresolved move when that answer could not settle it, such as a
    /// disk that is not connected, another file under the original's name, or no record on the Mac.
    public var pendingCheck: StorageReply? {
        guard let unresolved = unresolvedMove, let result, result.request == unresolved.request.id,
              !result.isFinal else { return nil }
        return result
    }

    /// True when the person stopped asking the Mac about the move whose last answer is shown.
    public var checkingStopped: Bool {
        guard let move, move.stoppedChecking == true, let result else { return false }
        return result.request == move.request.id
    }

    /// True when the person may ask the Mac about a move it could not confirm, now or again after stopping.
    public var canCheckAgain: Bool { !isWaiting && (lostMove != nil || move?.stoppedChecking == true) }

    /// True when the person may stop asking the Mac about a move it could not confirm.
    public var canStopChecking: Bool { !isWaiting && lostMove != nil }

    /// Asks the Mac about the move it could not confirm with the next status, without waiting for the usual
    /// delay. After the person stopped checking, it starts asking again. The move itself is never sent again.
    public mutating func checkAgain() {
        guard canCheckAgain else { return }
        if move?.stoppedChecking == true {
            move?.stoppedChecking = nil
            move?.reply = nil
        }
        lookupAfter = nil
    }

    /// The person stops asking the Mac about a move it could not confirm. The move is never sent again;
    /// its last answer stays, marked as not confirmed, so the person can check the files on the Mac and
    /// choose what to do next, including asking again.
    public mutating func stopChecking() {
        guard canStopChecking, let unresolved = unresolvedMove else { return }
        let last = pendingCheck ?? StorageReply(request: unresolved.request.id, outcome: .unknown)
        move?.reply = last
        move?.stoppedChecking = true
        if case let .unconfirmed(request) = step, request.id == unresolved.request.id { step = .idle }
        lookupAfter = nil
        result = last
    }

    @discardableResult
    public mutating func submit(_ kind: StorageRequest.Kind, now: TimeInterval) -> StorageRequest? {
        guard !isWaiting, !withheld else { return nil }
        var record: StorageMoveRecord?
        if case let .move(fileID, destinationID) = kind {
            // A move names only the file Finder confirmed, and waits until an earlier move is settled.
            guard let file = revealed, file.id == fileID, unresolvedMove == nil,
                  let destination = listing?.destinations?.first(where: { $0.id == destinationID }),
                  destination.problem == nil else { return nil }
            record = StorageMoveRecord(request: StorageRequest(kind: kind), file: file, destination: destination.name,
                                       folder: listing?.folder)
        }
        let request = record?.request ?? StorageRequest(kind: kind)
        reviewChanged = false
        unsentMoveID = nil
        if let record { move = record }
        step = .waiting(request)
        delivered = false
        deliveredAt = nil
        workingAt = nil
        if case .move = kind { expiresAt = nil } else { expiresAt = now + Self.quickLimit }
        // A selection confirmed in Finder is good for one move, or until the next listing.
        switch kind {
        case .scan, .move: revealed = nil
        case .reveal: break
        }
        result = nil
        return request
    }

    /// Takes back a move that never left the phone, for example because it could not be saved first.
    public mutating func withdraw(_ request: StorageRequest, because reply: StorageReply) {
        guard case let .waiting(waiting) = step, waiting.id == request.id, !delivered else { return }
        step = .idle
        expiresAt = nil
        if move?.request.id == request.id {
            unsentMoveID = request.id
            move = nil
        }
        result = reply
    }

    /// The storage field of the next status to the Mac. A request is sent once; an unresolved move is
    /// asked about by its id until the Mac answers.
    public mutating func outbound(now: TimeInterval, pointAt: StoragePointer? = nil,
                                  saveMove: (StorageMoveRecord) -> Bool = { _ in true }) -> PhoneStorage? {
        var request: StorageRequest?
        if case let .waiting(waiting) = step, !delivered {
            // Save only after processing this poll's withdrawals. A cancelled request
            // never leaves an unresolved record, even if saving the cancellation fails.
            let canDeliver = !waiting.isMove || move.map { $0.request.id == waiting.id && saveMove($0) } == true
            if canDeliver {
                delivered = true
                deliveredAt = now
                request = waiting
            } else {
                withdraw(waiting, because: StorageReply(
                    request: waiting.id, outcome: .failed,
                    detail: "MacLounge could not record the move on this iPhone. Nothing was moved."))
            }
        }
        var lookup: UUID?
        if lookupAfter.map({ now >= $0 }) ?? true {
            if let lost = lostMove {
                lookup = lost.id
            } else if refreshWhenShared, !withheld, let move {
                lookup = move.request.id
            }
        }
        guard request != nil || acknowledge != nil || lookup != nil || pointAt != nil else { return nil }
        return PhoneStorage(request: request, acknowledged: acknowledge, lookup: lookup, pointAt: pointAt)
    }

    public mutating func receive(_ storage: MacStorage?, now: TimeInterval) {
        defer { expire(now: now) }
        // A Mac without the storage field, or one that stopped sharing disk space, shows no files.
        guard let storage, storage.withheld != true else {
            withdrawFiles()
            if let storage, let reply = storage.reply {
                let settled = move?.reply
                settle(reply, now: now)
                if move?.reply != settled, move?.request.id == reply.request {
                    // Withheld failures omit the file, even for journalled moves.
                    refreshWhenShared = reply.outcome != .notShared
                }
            }
            if case let .waiting(request) = step, storage?.working == request.id { workingAt = now }
            return
        }
        if withheld {
            // Sharing resumed: ask about the move again right away.
            lookupAfter = nil
        }
        withheld = false
        awaitingSharing = false
        if reviewID != storage.reviewID {
            reviewID = storage.reviewID
            if listing != nil || unconfirmedReview != nil {
                reviewChanged = true
            } else if case let .waiting(request) = step, !request.isMove {
                reviewChanged = true
            }
            clearReview(keepScan: false)
        }
        // The Mac sends its stage with every poll, so an ended episode clears it here too.
        pressure = storage.pressure
        pressureAge = storage.pressureAge
        simulators = storage.simulators
        if let notice = storage.notice {
            // Even the first alert may follow a manual review. A fresh list can still
            // arrive, but a selection from the old list can no longer authorize a move.
            if self.notice?.id != notice.id {
                clearReview(keepScan: true)
            }
            self.notice = notice
            noticeAge = storage.noticeAge
        }
        if case let .waiting(request) = step, storage.working == request.id { workingAt = now }
        settle(storage.reply, now: now)
    }

    /// End an unsent request with a name-free answer. No lookup will be needed.
    private mutating func cancelUnsentMove() {
        guard case let .waiting(request) = step, request.isMove, !delivered else { return }
        let reply = StorageReply(request: request.id, outcome: withheld ? .notShared : .failed)
        move?.reply = reply
        result = reply
        step = .idle
    }

    private mutating func clearReview(keepScan: Bool) {
        cancelUnsentMove()
        // A later reply is acknowledged but cannot restore a discarded review.
        switch step {
        case let .waiting(request), let .unconfirmed(request):
            if case .move = request.kind { break }
            if keepScan && request.kind == .scan { break }
            step = .idle
            expiresAt = nil
        case .idle: break
        }
        listing = nil
        revealed = nil
        if let result, move?.request.id != result.request, unsentMoveID != result.request { self.result = nil }
    }

    private mutating func withdrawFiles() {
        withheld = true
        reviewID = nil
        reviewChanged = false
        unsentMoveID = nil
        clearReview(keepScan: false)
        notice = nil
        noticeAge = nil
        pressure = nil
        pressureAge = nil
        simulators = nil
        // The latest move keeps only what happened: its file, disks and free space measurements leave the phone,
        // also from the saved record. Once sharing resumes the full result is asked for again by the same id.
        // A move the person stopped checking is never asked about again, so its last answer stays as it is
        // and the card hides its names while sharing is off.
        guard let reply = move?.reply, move?.stoppedChecking != true else { return }
        let general = reply.withheld
        if reply != general {
            move?.reply = general
            // A full failure without a file is a refusal before journalling.
            refreshWhenShared = reply.outcome != .failed || reply.file != nil || !reply.isFinal
        }
        if result?.request == reply.request { result = general }
    }

    private mutating func settle(_ reply: StorageReply?, now: TimeInterval) {
        guard let reply else { return }
        acknowledge = reply.request
        // The full result of a move settled while disk space was not shared.
        if refreshWhenShared, !withheld, let move, move.request.id == reply.request, move.reply != nil {
            if move.reply?.outcome == .failed && reply.outcome == .unknown && reply.settled != false {
                // A refusal first seen while sharing was off can only be identified
                // by this lookup. Keep the confirmed failure and stop asking.
                refreshWhenShared = false
                lookupAfter = nil
            } else if !reply.isFinal {
                lookupAfter = now + Self.recheckDelay
            } else {
                self.move?.reply = reply
                refreshWhenShared = false
                if result?.request == reply.request || result == nil { result = reply }
            }
            return
        }
        let request: StorageRequest
        // True when the reply answers the step the phone is on. An answer about an earlier move that comes
        // while a listing or a Finder selection is pending updates that move only.
        var current = true
        switch step {
        case let .waiting(waiting) where waiting.id == reply.request && delivered:
            request = waiting
            step = .idle
            expiresAt = nil
        case let .unconfirmed(lost) where lost.id == reply.request:
            request = lost
            step = .idle
        default:
            // A final answer that comes after the person stopped checking still settles the move.
            if lostMove == nil, reply.isFinal, let move, move.stoppedChecking == true, move.request.id == reply.request {
                self.move?.reply = reply
                self.move?.stoppedChecking = nil
                if result == nil || result?.request == reply.request { result = reply }
                return
            }
            guard let lost = lostMove, lost.id == reply.request else { return }
            request = lost
            current = false
        }
        let shows = current || result == nil || result?.request == reply.request
        // "Unknown", or a result the Mac will check again, is not a result yet: the move stays unresolved,
        // and the phone asks again later instead of concluding what happened.
        if case .move = request.kind, !reply.isFinal {
            if current { step = .unconfirmed(request) }
            if shows { result = reply }
            lookupAfter = now + Self.recheckDelay
            return
        }
        lookupAfter = nil
        if case .move = request.kind, move?.request.id == request.id, move?.reply == nil {
            move?.reply = reply
        }
        guard current else {
            // The earlier move's file is no longer listed once it moved; the current selection stays.
            if reply.outcome == .moved || reply.outcome == .needsAttention, let listing, let moved = move?.file,
               move?.request.id == request.id {
                self.listing = StorageReply(request: listing.request, outcome: listing.outcome, folder: listing.folder,
                                            files: listing.files?.filter { $0.id != moved.id },
                                            destinations: listing.destinations)
                if revealed?.id == moved.id { revealed = nil }
            }
            if shows { result = reply }
            return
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
            if let listing, let moved = move?.file, move?.request.id == request.id {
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
        guard case let .waiting(request) = step, delivered || expiresAt != nil else { return }
        if case .move = request.kind {
            guard delivered, let deliveredAt else { return }
            // The Mac must say it started the move, and keep saying so until it answers.
            let quiet = workingAt.map { now - $0 >= Self.quietLimit } ?? (now - deliveredAt >= Self.acceptLimit)
            guard quiet else { return }
        } else {
            guard let expiresAt, now >= expiresAt else { return }
        }
        step = .unconfirmed(request)
        expiresAt = nil
    }

    /// The link went stale or the app left the foreground. A late reply can still settle the request.
    public mutating func disconnected() {
        cancelUnsentMove()
        // A new connection asks about an unresolved move right away.
        lookupAfter = nil
        guard case let .waiting(request) = step else { return }
        step = .unconfirmed(request)
        expiresAt = nil
    }
}
