import Foundation

/// The room's wall and wainscot colors.
public enum LoungeTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case terracotta, sage

    public var id: Self { self }
    public var title: String { rawValue.capitalized }

    /// The hue the iPhone's living room takes from this theme, as 0...1 RGB.
    public var livingWash: (red: Double, green: Double, blue: Double) {
        switch self {
        case .terracotta: (0.80, 0.44, 0.31)
        case .sage: (0.47, 0.62, 0.49)
        }
    }
}

/// The things that can be placed in the room. Each appears exactly once.
public enum LoungeItem: String, Codable, CaseIterable, Identifiable, Sendable {
    case cushion, box, toy

    public var id: Self { self }

    public var title: String {
        switch self {
        case .cushion: "Cushion"
        case .box: "Paper Box"
        case .toy: "Yarn Ball"
        }
    }
}

/// The three places on the floor, the same on the Mac and the iPhone.
public enum LoungeSpot: Int, Codable, CaseIterable, Identifiable, Comparable, Sendable {
    case left, middle, right

    public var id: Self { self }

    public var title: String {
        switch self {
        case .left: "Left Spot"
        case .middle: "Middle Spot"
        case .right: "Right Spot"
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A theme and one item on each spot.
public struct LoungeLayout: Codable, Equatable, Sendable {
    public var theme: LoungeTheme
    /// The item on each spot, from left to right.
    public private(set) var items: [LoungeItem]

    /// Returns nil unless every item is placed exactly once.
    public init?(theme: LoungeTheme, items: [LoungeItem]) {
        guard Self.isPlacement(items) else { return nil }
        self.theme = theme
        self.items = items
    }

    /// The cushion on the left, the box in the middle and the yarn ball on the right.
    public static func standard(theme: LoungeTheme = .terracotta) -> LoungeLayout {
        LoungeLayout(theme: theme, items: [.cushion, .box, .toy])!
    }

    public func spot(of item: LoungeItem) -> LoungeSpot {
        LoungeSpot(rawValue: items.firstIndex(of: item) ?? 0) ?? .left
    }

    public func item(at spot: LoungeSpot) -> LoungeItem { items[spot.rawValue] }

    /// The edits made from 'base' (a theme change, a new arrangement) applied to 'other' instead. A room that arrives
    /// while someone edits keeps what it has that they did not change.
    public func rebased(from base: LoungeLayout, onto other: LoungeLayout) -> LoungeLayout {
        var result = other
        if theme != base.theme { result.theme = theme }
        if items != base.items { result.items = items }
        return result
    }

    /// Puts the item on the spot. The item already there takes the moved item's old spot.
    public mutating func move(_ item: LoungeItem, to spot: LoungeSpot) {
        let from = self.spot(of: item)
        guard from != spot else { return }
        items.swapAt(from.rawValue, spot.rawValue)
    }

    private static func isPlacement(_ items: [LoungeItem]) -> Bool {
        items.count == LoungeItem.allCases.count && Set(items) == Set(LoungeItem.allCases)
    }

    private enum CodingKeys: String, CodingKey { case theme, items }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let theme = try container.decode(LoungeTheme.self, forKey: .theme)
        let items = try container.decode([LoungeItem].self, forKey: .items)
        guard Self.isPlacement(items) else {
            throw DecodingError.dataCorruptedError(forKey: .items, in: container,
                                                   debugDescription: "Each item must be placed once.")
        }
        self.theme = theme
        self.items = items
    }
}

/// A room the Mac saved, numbered so the phone applies only newer rooms.
public struct LoungeRoom: Codable, Equatable, Sendable {
    /// Revisions stay below 2^52, so every one survives JSON as a number and the next one never overflows.
    public static let revisions = 1...(1 << 52)

    public let revision: Int
    public let layout: LoungeLayout

    public init(revision: Int, layout: LoungeLayout) {
        self.revision = revision
        self.layout = layout
    }

    private enum CodingKeys: String, CodingKey { case revision, layout }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        revision = try container.decode(Int.self, forKey: .revision)
        guard Self.revisions.contains(revision) else {
            throw DecodingError.dataCorruptedError(forKey: .revision, in: container,
                                                   debugDescription: "The revision is out of range.")
        }
        layout = try container.decode(LoungeLayout.self, forKey: .layout)
    }
}

/// The phone's answer about the room, sent with every status.
public struct LoungeAcknowledgement: Codable, Equatable, Sendable {
    /// The revision the phone has saved and shows, or 0 when it has applied none from this Mac.
    public let applied: Int
    /// Sent only when the Mac offered no room: the room the phone shows, so a Mac without a saved room can start
    /// from it. A phone that never received a room offers the theme chosen in an earlier app this way.
    public let candidate: LoungeLayout?
    /// The applied room itself, so two different rooms saved with the same revision are told apart.
    public let layout: LoungeLayout?

    public init(applied: Int, candidate: LoungeLayout? = nil, layout: LoungeLayout? = nil) {
        self.applied = applied
        self.candidate = candidate
        self.layout = layout
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        applied = try container.decode(Int.self, forKey: .applied)
        guard applied == 0 || LoungeRoom.revisions.contains(applied) else {
            throw DecodingError.dataCorruptedError(forKey: .applied, in: container,
                                                   debugDescription: "The revision is out of range.")
        }
        candidate = try? container.decodeIfPresent(LoungeLayout.self, forKey: .candidate)
        // Only a missing key is a legacy acknowledgement. Reject an invalid room with the optional
        // acknowledgement so the rest of the status can still be used.
        layout = container.contains(.layout) ? try container.decode(LoungeLayout.self, forKey: .layout) : nil
    }
}

/// The Mac's saved room and what the phone last confirmed. The Mac keeps its own room across registrations.
public struct MacLoungeKeeper: Sendable {
    public enum Sync: Equatable, Sendable {
        /// Nothing saved on this Mac yet.
        case none
        case waitingForPhone(revision: Int)
        case appliedOnPhone(revision: Int)
    }

    private struct Stored: Codable, Equatable {
        var room: LoungeRoom?
        /// Owns edits and confirmations, including edits made before the first reply.
        var registration: String?
        var phoneApplied: Int
        /// The room the phone said it applied, when it said.
        var phoneLayout: LoungeLayout?
        /// Save past reported revisions. Only a change of registration can release an exhausted counter.
        var highest: Int

        mutating func endRegistration() {
            registration = nil
            phoneApplied = 0
            phoneLayout = nil
            let limit = LoungeRoom.revisions.upperBound
            guard highest == limit || room?.revision == limit else { return }
            highest = 0
            if let saved = room, saved.revision == limit {
                room = LoungeRoom(revision: 1, layout: saved.layout)
            }
        }
    }

    private let file: DurableFile
    private var stored: Stored

    public private(set) var needsWrite = false
    // A failed write may have left an obsolete confirmation on disk. Require a reply in this run.
    private var hasReply = false
    /// An iPhone room that could not yet be saved. Only the editor may use this as its base.
    public private(set) var recoveryDraft: LoungeRoom?

    public init(file: DurableFile) {
        self.file = file
        stored = Stored(room: nil, registration: nil, phoneApplied: 0, phoneLayout: nil, highest: 0)
        do {
            guard let data = try file.read() else { return }
            let saved = try JSONDecoder().decode(Stored.self, from: data)
            guard (0...LoungeRoom.revisions.upperBound).contains(saved.highest),
                  (0...saved.highest).contains(saved.phoneApplied) else {
                problem = .unreadable
                return
            }
            stored = saved
        } catch {
            problem = .unreadable
        }
    }

    public enum Problem: Equatable, Sendable {
        /// A saved room exists but could not be read; saving replaces it.
        case unreadable
    }

    /// Why the saved room could not be used. Nil when there is a room or none was ever saved.
    public private(set) var problem: Problem?

    public enum SaveError: Error { case noRevisionLeft }

    public var room: LoungeRoom? { stored.room }

    /// Applied only when the phone of the current registration confirmed exactly the saved revision. A confirmation
    /// from an earlier registration, or of another revision, leaves the room waiting.
    public func sync(registration: String?) -> Sync {
        guard let room = stored.room else { return .none }
        guard hasReply, let registration, stored.registration == registration, stored.phoneApplied == room.revision,
              stored.phoneLayout == nil || stored.phoneLayout == room.layout else {
            return .waitingForPhone(revision: room.revision)
        }
        return .appliedOnPhone(revision: room.revision)
    }

    /// Saves the layout as the next revision. The room changes only once it is in storage.
    @discardableResult
    public mutating func save(_ layout: LoungeLayout) throws -> LoungeRoom {
        let revision = max(stored.room?.revision ?? 0, stored.highest) + 1
        guard LoungeRoom.revisions.contains(revision) else { throw SaveError.noRevisionLeft }
        let room = LoungeRoom(revision: revision, layout: layout)
        var next = stored
        next.room = room
        try write(next)
        problem = nil
        return room
    }

    /// Takes the phone's acknowledgement from an authenticated status for the given registration.
    /// Returns true when what the Mac shows changed.
    @discardableResult
    public mutating func receive(_ acknowledgement: LoungeAcknowledgement?, registration: String) -> Bool {
        // A missing ACK in an authenticated reply means this version cannot confirm the room.
        // Offline polls never enter this method and keep the last confirmed state.
        guard let acknowledgement else {
            let wasApplied = sync(registration: registration)
            guard stored.registration == registration || (stored.registration == nil && needsWrite) else { return false }
            let hadDraft = recoveryDraft != nil
            clearConfirmation(for: stored.registration)
            return hadDraft || sync(registration: registration) != wasApplied
        }
        guard acknowledgement.applied == 0 || LoungeRoom.revisions.contains(acknowledgement.applied) else { return false }
        let firstReply = !hasReply
        hasReply = true
        var next = stored
        if next.registration != registration { next.endRegistration() }
        next.registration = registration
        next.phoneApplied = acknowledgement.applied
        next.phoneLayout = acknowledgement.layout
        // A higher revision only moves the next save past it; it never marks the saved room as applied.
        next.highest = max(next.highest, acknowledgement.applied)
        if next.room == nil, let candidate = acknowledgement.candidate {
            // Only a Mac without a saved room starts from the phone's room. A room the phone already applied keeps
            // its revision; a theme from an earlier app becomes the first revision.
            next.room = LoungeRoom(revision: max(1, acknowledgement.applied), layout: candidate)
        } else if let room = next.room,
                  acknowledgement.applied > room.revision
                    || (acknowledgement.applied == room.revision && acknowledgement.layout.map { $0 != room.layout } == true),
                  LoungeRoom.revisions.contains(acknowledgement.applied + 1) {
            // The phone keeps a room with this or a later revision that is not this Mac's room, such as one applied
            // before this Mac lost its saved room. The phone ignores revisions it has passed, so offer this Mac's room
            // again after it.
            next.room = LoungeRoom(revision: acknowledgement.applied + 1, layout: room.layout)
        }
        // A saved room that could not be read stays on disk as it is, and nothing is offered in its place: the
        // Mac remembers only what the phone confirmed, so an explicit Save counts past it.
        if problem != nil {
            next.room = stored.room
        }
        let changed = next != stored || recoveryDraft != nil
        guard changed || needsWrite else { return firstReply }
        guard problem == nil else {
            stored = next
            return true
        }
        do {
            try write(next)
        } catch {
            // The confirmation still counts for this run, and a renumbered room is offered for this run; a room
            // adopted from the phone needs storage first.
            if stored.room == nil, let candidate = next.room {
                let draftChanged = recoveryDraft != candidate
                recoveryDraft = candidate
                next.room = nil
                stored = next
                needsWrite = true
                return draftChanged
            }
            recoveryDraft = nil
            stored = next
            needsWrite = true
        }
        return changed
    }

    /// Reconcile the separately persisted Keychain registration before offering a room.
    /// An interrupted unpair can leave the previous phone's exhausted revision on disk.
    public mutating func usePhone(registration: String?) {
        if registration == nil || registration != stored.registration {
            clearConfirmation(for: registration)
        }
    }

    /// Forgets the phone's confirmation when the Mac is removed. The Mac keeps its own room.
    public mutating func forgetPhone() {
        usePhone(registration: nil)
    }

    private mutating func clearConfirmation(for registration: String?) {
        hasReply = false
        recoveryDraft = nil
        var next = stored
        if registration == nil || registration != next.registration {
            next.endRegistration()
            next.registration = registration
        } else {
            next.phoneApplied = 0
            next.phoneLayout = nil
        }
        guard next != stored || needsWrite else { return }
        guard problem == nil else {
            stored = next
            return
        }
        do {
            try write(next)
        } catch {
            stored = next
            needsWrite = true
        }
    }

    private mutating func write(_ next: Stored) throws {
        try file.write(JSONEncoder().encode(next))
        stored = next
        needsWrite = false
        recoveryDraft = nil
    }
}

/// The room the phone applied, saved for the current registration, so it shows offline and after a relaunch.
public struct PhoneLoungeKeeper: Sendable {
    private struct Stored: Codable, Equatable {
        let registration: String
        let room: LoungeRoom
    }

    private let file: DurableFile
    private var stored: Stored?
    private var discardingRoom = false
    private let defaultsProvider: @Sendable () -> UserDefaults?
    private var cleanupDefaults: UserDefaults? { defaultsProvider() }
    public enum StorageProblem: Sendable, Equatable {
        case unreadable, damaged, unsaved
    }

    public private(set) var storageProblem: StorageProblem?
    public var waitingForStorage: Bool { storageProblem != nil }
    private var backup: DurableFile { DurableFile(url: file.url.appendingPathExtension("damaged")) }

    public init(file: DurableFile, cleanupDefaults: @escaping @Sendable () -> UserDefaults? = { nil }) {
        self.file = file
        self.defaultsProvider = cleanupDefaults
        load()
    }

    private mutating func load() {
        do {
            stored = try file.read().map { try JSONDecoder().decode(Stored.self, from: $0) }
            storageProblem = nil
        } catch is DecodingError {
            storageProblem = .damaged
        } catch {
            // Until the file can be read the phone cannot tell which revision it already saved.
            storageProblem = .unreadable
        }
    }

    /// The applied room for this registration. A room applied for another registration does not count.
    public func room(for registration: String) -> LoungeRoom? {
        stored?.registration == registration ? stored?.room : nil
    }

    /// Saves a newer room from the Mac before it is shown. Returns the room when it was applied.
    /// A room with the same or a lower revision, such as a delayed one, leaves the current room.
    @discardableResult
    public mutating func receive(_ room: LoungeRoom?, registration: String,
                                 deliveringAction: Bool = false, deliveringStorage: PhoneStorage? = nil) -> LoungeRoom? {
        // Never put a disk read or flush in the way of a one-shot action.
        // The Mac repeats the offer until we acknowledge a durable revision.
        guard !deliveringAction, deliveringStorage?.request == nil else { return nil }
        if storageProblem == .unreadable { load() }
        // An authenticated poll without a room withdraws the failed offer. A Mac that
        // lost its room can then adopt the last saved layout, never the failed write.
        if storageProblem == .unsaved, room == nil || room == self.room(for: registration) {
            storageProblem = nil
        }
        guard storageProblem != .unreadable, let room,
              room.revision > (self.room(for: registration)?.revision ?? 0) else { return nil }
        let next = Stored(registration: registration, room: room)
        do {
            // Preserve an undecodable file before replacing it with the registered Mac's room.
            if !discardingRoom, storageProblem == .damaged, let bytes = try file.read() {
                try backup.write(bytes)
                cleanupDefaults?.removeObject(forKey: RoomFile.backup.rawValue)
            }
            try file.write(JSONEncoder().encode(next))
            // The old path has been atomically replaced, even if it was impossible
            // to read its identity before pairing. A later backup is independent.
            cleanupDefaults?.removeObject(forKey: RoomFile.room.rawValue)
        } catch {
            if storageProblem != .damaged { storageProblem = .unsaved }
            return nil
        }
        stored = next
        discardingRoom = false
        storageProblem = nil
        return room
    }

    /// What the phone confirms. 'offered' is whether the Mac's poll carried a room.
    public func acknowledgement(registration: String, offered: Bool, earlierTheme: LoungeTheme?) -> LoungeAcknowledgement {
        let applied = room(for: registration)
        let candidate = offered || waitingForStorage ? nil : (applied?.layout ?? earlierTheme.map { LoungeLayout.standard(theme: $0) })
        return LoungeAcknowledgement(applied: applied?.revision ?? 0, candidate: candidate, layout: applied?.layout)
    }

    /// The room to draw: the applied room, or the standard room in the earlier app's theme.
    public func layout(for registration: String?, earlierTheme: LoungeTheme?) -> LoungeLayout {
        registration.flatMap { room(for: $0)?.layout } ?? .standard(theme: earlierTheme ?? .terracotta)
    }

    public enum RoomFile: String, CaseIterable {
        case room = "MacLounge.forgottenRoom"
        case backup = "MacLounge.forgottenRoomBackup"
    }

    public var cleanupPending: Bool {
        guard let defaults = cleanupDefaults else { return false }
        return RoomFile.allCases.contains { defaults.string(forKey: $0.rawValue) != nil }
    }

    /// When paired, only delete a positively identified file. While unpaired
    /// both paths belong to the removed registration and can be retried together.
    public mutating func retryCleanup(paired: Bool) {
        guard let defaults = cleanupDefaults else { return }
        if paired {
            for item in RoomFile.allCases {
                if let token = defaults.string(forKey: item.rawValue),
                   removeForgotten(item, matching: token) {
                    defaults.removeObject(forKey: item.rawValue)
                }
            }
        } else {
            for item in RoomFile.allCases {
                defaults.set(cleanupIdentity(for: item), forKey: item.rawValue)
            }
            _ = forget(recordingIn: defaults)
        }
    }

    /// Both files are replaced atomically. Never follow a retry into a new registration's replacement.
    private func identity(of item: RoomFile) throws -> String? {
        let target = item == .room ? file : backup
        let attributes = try FileManager.default.attributesOfItem(atPath: target.url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let created = attributes[.creationDate] as? Date else { return nil }
        return "\(inode.stringValue)-\(created.timeIntervalSinceReferenceDate.bitPattern)"
    }

    // Only a confirmed absence needs no retry. A failed lookup is never permission
    // to delete whatever the same path contains after another Mac registers.
    private static let unverified = "unverified"

    public func cleanupIdentity(for item: RoomFile) -> String? {
        do { return try identity(of: item) ?? Self.unverified }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch { return Self.unverified }
    }

    public mutating func removeForgotten(_ item: RoomFile, matching token: String) -> Bool {
        if item == .room { discardingRoom = true }
        do {
            guard let current = try identity(of: item), token != Self.unverified else { return false }
            guard current == token else {
                if item == .room { discardingRoom = false }
                return true
            }
            try (item == .room ? file : backup).remove()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // Already removed on a previous attempt.
        } catch {
            return false
        }
        if item == .room {
            discardingRoom = false
            stored = nil
            storageProblem = nil
        }
        return true
    }

    /// Forgets the room when the Mac is removed.
    @discardableResult
    public mutating func forget() -> Bool {
        forget(recordingIn: cleanupDefaults)
    }

    private mutating func forget(recordingIn defaults: UserDefaults?) -> Bool {
        stored = nil
        discardingRoom = true
        storageProblem = nil
        var removed = true
        for item in [RoomFile.backup, .room] {
            do {
                try (item == .room ? file : backup).remove()
                defaults?.removeObject(forKey: item.rawValue)
            } catch {
                removed = false
            }
        }
        if removed { discardingRoom = false }
        return removed
    }
}
