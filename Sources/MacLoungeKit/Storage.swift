import Foundation

/// Limits for noticing that the Mac's disk is running out of space.
public enum StorageLimits {
    /// The default alert level: free space below 15 GB.
    public static let defaultThreshold: UInt64 = 15_000_000_000
    /// The alert levels a user can choose, in steps of `thresholdStep`.
    public static let thresholdRange: ClosedRange<UInt64> = 5_000_000_000...100_000_000_000
    public static let thresholdStep: UInt64 = 5_000_000_000
    /// Free space must stay below the alert level this long before a suggestion opens.
    public static let lowDuration: TimeInterval = 120
    /// Readings further apart than this, or a missing reading, start the count again.
    public static let longestSampleGap: TimeInterval = 5
    /// A suggestion older than this when the phone first sees it brings no cat visit, only the card.
    public static let freshSuggestion: TimeInterval = 600
    /// The cat points at a file only this long after Finder confirmed it.
    public static let pointWindow: TimeInterval = 60

    /// An open suggestion resolves only once free space is this high, so a disk that hovers
    /// around the alert level does not open and close suggestions over and over.
    public static func recoveryLevel(for threshold: UInt64) -> UInt64 {
        threshold + max(2_000_000_000, threshold / 10)
    }

    public static func clamped(_ threshold: UInt64) -> UInt64 {
        let steps = (threshold + thresholdStep / 2) / thresholdStep
        return min(max(steps * thresholdStep, thresholdRange.lowerBound), thresholdRange.upperBound)
    }
}

/// Watches the Mac's free disk space and opens one suggestion per stretch of low space.
/// Only the alert level and the latest suggestion are saved; durations restart with the app.
public struct StorageWatch: Codable, Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        case opened(UUID), resolved(UUID)
    }

    public private(set) var threshold: UInt64
    /// The latest suggestion. It stays the same until free space recovers and runs low again.
    public private(set) var notice: StorageNotice?
    private var lowSince: TimeInterval?
    private var lastSampleAt: TimeInterval?

    private enum CodingKeys: String, CodingKey { case threshold, notice }

    public init(threshold: UInt64 = StorageLimits.defaultThreshold, notice: StorageNotice? = nil) {
        self.threshold = StorageLimits.clamped(threshold)
        self.notice = notice
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let threshold = try container.decodeIfPresent(UInt64.self, forKey: .threshold) ?? StorageLimits.defaultThreshold
        self.init(threshold: threshold, notice: try? container.decodeIfPresent(StorageNotice.self, forKey: .notice))
    }

    public var openSuggestion: UUID? { notice.flatMap { $0.resolved ? nil : $0.id } }

    /// Handles one reading of free space. Nil means the reading failed.
    /// `date` is the wall-clock time, saved with a new suggestion so its age survives a restart.
    public mutating func observe(free: UInt64?, now: TimeInterval, date: Date = Date()) -> Change? {
        defer { lastSampleAt = free == nil ? nil : now }
        guard let free else {
            lowSince = nil
            return nil
        }
        if let last = lastSampleAt, now - last > StorageLimits.longestSampleGap { lowSince = nil }
        if let id = openSuggestion {
            guard free >= StorageLimits.recoveryLevel(for: threshold) else { return nil }
            notice = StorageNotice(id: id, threshold: threshold, resolved: true, openedAt: notice?.openedAt)
            lowSince = nil
            return .resolved(id)
        }
        guard free < threshold else {
            lowSince = nil
            return nil
        }
        let since = lowSince ?? now
        lowSince = since
        guard now - since >= StorageLimits.lowDuration else { return nil }
        let id = UUID()
        notice = StorageNotice(id: id, threshold: threshold, resolved: false, openedAt: date)
        lowSince = nil
        return .opened(id)
    }

    /// Changes the alert level. An open suggestion keeps its id and resolves against the new level.
    public mutating func setThreshold(_ value: UInt64) {
        let clamped = StorageLimits.clamped(value)
        guard clamped != threshold else { return }
        threshold = clamped
        lowSince = nil
        if let notice, !notice.resolved {
            self.notice = StorageNotice(id: notice.id, threshold: clamped, resolved: false, openedAt: notice.openedAt)
        }
    }
}

/// Mac to phone: the current storage suggestion. A resolved notice keeps the id it opened with.
public struct StorageNotice: Codable, Equatable, Sendable {
    public let id: UUID
    public let threshold: UInt64
    public let resolved: Bool
    /// When the Mac opened the suggestion, by the Mac's clock. Older saved suggestions have none.
    public let openedAt: Date?

    public init(id: UUID, threshold: UInt64, resolved: Bool, openedAt: Date? = nil) {
        self.id = id
        self.threshold = threshold
        self.resolved = resolved
        self.openedAt = openedAt
    }

    /// The free space at which an open suggestion closes.
    public var recoveryLevel: UInt64 { StorageLimits.recoveryLevel(for: threshold) }
}

/// A file found in the chosen folder. The id stands for the file on the Mac; the path is never sent.
public struct StorageFile: Codable, Equatable, Identifiable, Sendable {
    public static let longestName = 80

    public let id: String
    public let name: String
    public let bytes: UInt64
    /// When the file last changed, so files with similar names can be told apart.
    public let modified: Date?

    public init(id: String, name: String, bytes: UInt64, modified: Date? = nil) {
        self.id = id
        self.name = name.count > Self.longestName ? String(name.prefix(Self.longestName - 1)) + "…" : name
        self.bytes = bytes
        self.modified = modified
    }
}

/// A disk the Mac can move files to. Files go into a "MacLounge Moved" folder on it.
public struct StorageDestination: Codable, Equatable, Identifiable, Sendable {
    public static let folderName = "MacLounge Moved"

    public let id: String
    public let name: String
    public let freeBytes: UInt64?
    /// The disk's format as people know it, such as "APFS" or "ExFAT".
    public let format: String?
    /// Why files cannot move to this disk, or nil when they can.
    public let problem: String?
    /// The disk's size, so two disks with the same name can be told apart.
    public let totalBytes: UInt64?
    /// The name of the disk's mount point, which the Mac keeps different for two disks with the same name.
    public let mountName: String?

    public init(id: String, name: String, freeBytes: UInt64?, format: String? = nil, problem: String? = nil,
                totalBytes: UInt64? = nil, mountName: String? = nil) {
        self.id = id
        self.name = name.count > StorageFile.longestName ? String(name.prefix(StorageFile.longestName - 1)) + "…" : name
        self.freeBytes = freeBytes
        self.format = format
        self.problem = problem
        self.totalBytes = totalBytes
        self.mountName = mountName.map { $0.count > StorageFile.longestName ? String($0.prefix(StorageFile.longestName - 1)) + "…" : $0 }
    }
}

/// Phone to Mac: the visit the phone started for a file Finder confirmed, so only that visit points at it.
public struct StoragePointer: Codable, Equatable, Sendable {
    public let visit: UUID
    public let reveal: UUID

    public init(visit: UUID, reveal: UUID) {
        self.visit = visit
        self.reveal = reveal
    }
}

/// Phone to Mac: one storage step the user asked for.
public struct StorageRequest: Codable, Equatable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        /// List the largest files in the chosen folder.
        case scan
        /// Select the file in Finder and confirm Finder shows it selected.
        case reveal(file: String)
        /// Move the file to the destination the user approved.
        case move(file: String, destination: String)
    }

    public let id: UUID
    public let kind: Kind

    public var isMove: Bool {
        if case .move = kind { return true }
        return false
    }

    public init(id: UUID = UUID(), kind: Kind) {
        self.id = id
        self.kind = kind
    }
}

/// Mac to phone: what happened to one storage request.
public struct StorageReply: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Equatable, Sendable {
        /// The folder was listed. `files` holds the largest files, possibly none.
        case listed
        /// Finder selected the file and its selection was read back.
        case revealed
        /// Finder showed a different selection afterwards.
        case selectionDiffers
        /// MacLounge is not allowed to read Finder's selection.
        case finderNotAllowed
        /// The file is now only on the destination.
        case moved
        /// The destination already has a file with this name. Nothing was moved.
        case conflict
        /// The file changed or disappeared since it was listed. Nothing was moved.
        case sourceChanged
        /// The destination cannot hold the file. Nothing was moved.
        case noRoom
        /// The file was copied but the original could not be removed, so it is on both disks.
        case needsAttention
        /// A restart or a disconnected disk stopped the move before the copy took its name. The original stays.
        case interrupted
        /// The destination cannot keep the file safely, for the reason in `detail`. Nothing was moved.
        case unsupportedDisk
        /// The Mac has no record of the request, so it never started. Nothing was moved.
        case unknown
        /// The Mac does not share disk space, so it did not start the request. Nothing was moved.
        case notShared
        /// Another storage request is still running.
        case busy
        case failed
    }

    public let request: UUID
    public let outcome: Outcome
    public let folder: String?
    public let files: [StorageFile]?
    public let destinations: [StorageDestination]?
    public let file: StorageFile?
    public let destination: String?
    /// Free space on the file's own disk, measured just before and after the move.
    public let freeBefore: UInt64?
    public let freeAfter: UInt64?
    /// A specific reason, in plain words, when the outcome alone does not say what happened.
    public let detail: String?
    /// False when the Mac could not settle a move yet, for example while its disk is not connected or another
    /// file has the original's name, and will check again. Nil, as from earlier Macs, means settled.
    public let settled: Bool?

    public init(request: UUID, outcome: Outcome, folder: String? = nil, files: [StorageFile]? = nil,
                destinations: [StorageDestination]? = nil, file: StorageFile? = nil, destination: String? = nil,
                freeBefore: UInt64? = nil, freeAfter: UInt64? = nil, detail: String? = nil, settled: Bool? = nil) {
        self.request = request
        self.outcome = outcome
        self.folder = folder
        self.files = files
        self.destinations = destinations
        self.file = file
        self.destination = destination
        self.freeBefore = freeBefore
        self.freeAfter = freeAfter
        self.detail = detail
        self.settled = settled
    }

    /// A result the Mac vouches for. "Unknown" and results the Mac will check again are not final.
    public var isFinal: Bool { outcome != .unknown && settled != false }

    /// Space the move actually gave back, measured on the file's disk. Nil when free space did not grow.
    public var freedBytes: UInt64? {
        guard outcome == .moved, let freeBefore, let freeAfter, freeAfter > freeBefore else { return nil }
        return freeAfter - freeBefore
    }

    /// True when free space was measured both before and after.
    public var isMeasured: Bool { freeBefore != nil && freeAfter != nil }

    /// The reply as it may go to a phone that no longer sees disk space: a move keeps only what happened,
    /// and any other step becomes `notShared`.
    public var withheld: StorageReply {
        switch outcome {
        case .moved, .needsAttention, .interrupted, .unsupportedDisk, .conflict, .sourceChanged, .noRoom, .unknown:
            StorageReply(request: request, outcome: outcome, settled: settled)
        case .failed:
            files == nil && folder == nil ? StorageReply(request: request, outcome: .failed)
                : StorageReply(request: request, outcome: .notShared)
        case .listed, .revealed, .selectionDiffers, .finderNotAllowed, .busy, .notShared:
            StorageReply(request: request, outcome: .notShared)
        }
    }
}

/// Mac to phone: the storage part of a poll.
public struct MacStorage: Codable, Equatable, Sendable {
    public let notice: StorageNotice?
    /// Sent again in every poll until the phone acknowledges it.
    public let reply: StorageReply?
    /// The request the Mac is working on right now.
    public let working: UUID?
    /// How long ago the Mac opened `notice`, by the Mac's own clock.
    public let noticeAge: TimeInterval?
    /// True while the Mac does not share disk space: no suggestion, files or selection, only move results.
    public let withheld: Bool?
    /// Identifies a set of file choices, never the folder name or path. Absent on older Macs.
    public let reviewID: UUID?
    /// The disk stage the Mac judged, from caution up, with every reason. Only while disk space is shared; absent on
    /// older Macs.
    public let pressure: StorageAlert?
    /// How long ago the Mac raised that stage, by the Mac's own clock; unknown after the Mac restarted.
    public let pressureAge: TimeInterval?
    /// Test simulators the Mac's Disk Space offers, counted only: no names or paths. Only while disk space is
    /// shared; absent on older Macs or when the Mac could not read its list or job record.
    public let simulators: SimulatorSummary?

    public init(notice: StorageNotice?, reply: StorageReply?, working: UUID? = nil, noticeAge: TimeInterval? = nil,
                withheld: Bool? = nil, reviewID: UUID? = nil, pressure: StorageAlert? = nil,
                pressureAge: TimeInterval? = nil, simulators: SimulatorSummary? = nil) {
        self.simulators = simulators
        self.pressure = pressure
        self.pressureAge = pressureAge
        self.notice = notice
        self.reply = reply
        self.working = working
        self.noticeAge = noticeAge
        self.withheld = withheld
        self.reviewID = reviewID
    }
}

/// How many test simulators may go and how much they hold, and how many stay. Removing one cannot be undone, so the
/// phone only points at the Mac's Disk Space; nothing here can start it.
public struct SimulatorSummary: Codable, Equatable, Sendable {
    public let candidates: Int
    public let candidateBytes: Int64
    public let kept: Int

    public init(candidates: Int, candidateBytes: Int64, kept: Int) {
        self.candidates = candidates
        self.candidateBytes = candidateBytes
        self.kept = kept
    }
}

/// Phone to Mac: the storage part of a status.
public struct PhoneStorage: Codable, Equatable, Sendable {
    public let request: StorageRequest?
    /// The reply the phone has handled, so the Mac stops sending it.
    public let acknowledged: UUID?
    /// A move whose result the phone never received. The Mac answers from its record and never runs it again.
    public let lookup: UUID?
    /// The visit that should point at the file Finder confirmed.
    public let pointAt: StoragePointer?

    public init(request: StorageRequest?, acknowledged: UUID?, lookup: UUID? = nil, pointAt: StoragePointer? = nil) {
        self.request = request
        self.acknowledged = acknowledged
        self.lookup = lookup
        self.pointAt = pointAt
    }
}
