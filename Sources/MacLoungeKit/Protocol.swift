import Foundation

public struct Metrics: Codable, Equatable, Sendable {
    public let cpuPercent: Double?
    public let memoryUsed: UInt64?
    public let memoryTotal: UInt64
    public let diskFree: UInt64?
    public let diskTotal: UInt64?
    public let memoryPressure: MemoryPressure?

    public init(cpuPercent: Double?, memoryUsed: UInt64?, memoryTotal: UInt64, diskFree: UInt64?,
                memoryPressure: MemoryPressure? = nil, diskTotal: UInt64? = nil) {
        self.cpuPercent = cpuPercent
        self.memoryUsed = memoryUsed
        self.memoryTotal = memoryTotal
        self.diskFree = diskFree
        self.diskTotal = diskTotal
        self.memoryPressure = memoryPressure
    }

    public func withoutDiskSpace() -> Self {
        Self(cpuPercent: cpuPercent, memoryUsed: memoryUsed, memoryTotal: memoryTotal,
             diskFree: nil, memoryPressure: memoryPressure)
    }
}

public enum MacAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case openFolder, showWindows, captureScreen
    public var id: Self { self }
}

public struct ActionRequest: Codable, Equatable, Sendable {
    public let id: UUID
    public let action: MacAction

    public init(id: UUID = UUID(), action: MacAction) {
        self.id = id
        self.action = action
    }
}

public enum ActionOutcome: String, Codable, Equatable, Sendable {
    case completed, screenRecordingDenied, failed
}

public struct ActionReceipt: Codable, Equatable, Sendable {
    public let id: UUID
    public let outcome: ActionOutcome

    public init(id: UUID, outcome: ActionOutcome) {
        self.id = id
        self.outcome = outcome
    }
}

/// One step of a cat visit. The phone and the Mac each send the phase for the visit they own.
public struct VisitSignal: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// Phone to Mac: the cat has left the cushion and may appear on the Mac.
        case arrive
        /// Phone to Mac: the visit was acknowledged; keep it only while it is already showing.
        case stay
        /// Phone to Mac: dismiss the visit and confirm.
        case recall
        /// Mac to phone: the cat is showing on the Mac.
        case arrived
        /// Mac to phone: the Mac took the visit and is drawing it, but it has not appeared yet.
        /// The Mac owns the cat; the phone must not treat this as a visit or as an empty Mac.
        case drawing
        /// Mac to phone: the Mac showed this visit and nothing for it is showing any more.
        case returned
        /// Mac to phone: the Mac could not show the visit, and nothing is showing.
        case declined
        /// Mac to phone: the Mac never showed this visit and nothing for it is showing.
        case unseen
        /// Mac to phone: the Mac tried to show this visit and could not, and nothing is showing.
        case failed
        /// Mac to phone: an earlier run of the Mac app quit while drawing this visit, so whether it
        /// appeared is unknown. Nothing for it is showing.
        case unconfirmed
    }

    public let id: UUID
    public let phase: Phase
    public let interactive: Bool?

    public init(id: UUID, phase: Phase, interactive: Bool? = nil) {
        self.id = id
        self.phase = phase
        self.interactive = interactive
    }
}

public struct MacPoll: Codable, Equatable, Sendable {
    public let metrics: Metrics
    public let receipt: ActionReceipt?
    public let visit: VisitSignal?
    /// Sent only while the user shares disk space with the phone.
    public let storage: MacStorage?
    /// The room the Mac saved, sent whole with every poll. Earlier apps omit it.
    public let lounge: LoungeRoom?
    public let loungeCard: LoungeCard?
    public let agent: AgentUpdate?
    /// Absent on Macs predating the living room.
    public let darkAppearance: Bool?
    /// What Keep Awake is doing, sent only while the user has it on. Earlier apps omit it.
    public let keepAwake: KeepAwakeStatus?
    /// What this Mac can sync beyond the single card, such as `RoomSync.capability`. Earlier apps omit it.
    public let roomCapabilities: [String]?
    /// One room frame, sent only to a phone that said it reads rooms and while the user shares the lounge.
    public private(set) var room: RoomFrame?
    /// A run this phone approved, waiting for its confirmation after the cancel wait.
    public let loungeConfirm: LoungeConfirm?
    /// Requests the Mac's lounge host refused, said for the phone, while the user shares the lounge. Earlier apps omit it.
    public let loungeRefused: String?
    /// Sources the lounge host could not read for a held item and what each waits on, while the user shares the
    /// lounge. Earlier apps omit it.
    public let loungeAccess: [String]?
    /// What this Mac saved about sending requests and updates to this phone. While it is `notAsked` the phone asks
    /// the user once. Earlier apps omit it.
    public let phoneSharing: PhoneSharing?
    /// What this Mac did with the phone's latest answer, by its ID. The phone stops sending that answer once it is here.
    public let sharingReceipt: SharingReceipt?
    /// Identifies the current setting, so an answer to a prior poll cannot undo a later choice.
    public let sharingRevision: UUID?
    /// Off is in effect but isn't saved, even if this phone doesn't remember the request.
    public let sharingStopPending: Bool?
    /// Which of the Mac's Orca projects MacLounge may read, and the ones not answered yet. Earlier apps omit it.
    public let projectQuestion: ProjectQuestion?
    /// What this Mac did with the phone's latest project answer, by its ID.
    public let projectReceipt: SharingReceipt?
    /// The one line MacLounge asks about now, the lines kept and the lines deleted. Earlier apps omit it.
    public let memory: MemoryView?
    /// What this Mac did with the phone's latest answer about a line, by its ID.
    public let memoryReceipt: SharingReceipt?
    /// The one build cache this Mac offers to move to the Trash, while the user shares disk space and requests with
    /// this phone. Earlier apps omit it.
    public let cacheOffer: CacheOffer?
    /// What this Mac did with the phone's latest cache answer, by its offer.
    public let cacheOutcome: CacheOutcome?
    /// Whether this Mac has a current cache scope. False ends any cache answer or put back
    /// still being sent. Earlier apps omit it.
    public let cacheShared: Bool?
    /// Where the folders of the phone's moved cache are now, for its `cacheReturn` request.
    public let cacheReturn: CacheReturnView?
    /// Optional read-only observation. No corresponding PhoneStatus action.
    public private(set) var workNotice: WorkNotice?
    // Older Macs used cacheShared for disk sharing and receiving together. New Macs
    // also require selected folders for caches, but not for a verified disk frame.
    private var readGapShared: Bool?
    /// A saved suggestion and its current status, never the Mac's observation log.
    public private(set) var readGap: ReadGapCard?
    public private(set) var readGapReceipt: SharingReceipt?
    public internal(set) var weekly: WeeklyPage?

    public init(metrics: Metrics, receipt: ActionReceipt?, visit: VisitSignal? = nil, storage: MacStorage? = nil,
                lounge: LoungeRoom? = nil, agent: AgentUpdate? = nil, loungeCard: LoungeCard? = nil, darkAppearance: Bool? = nil,
                keepAwake: KeepAwakeStatus? = nil, roomCapabilities: [String]? = nil, room: RoomFrame? = nil,
                loungeConfirm: LoungeConfirm? = nil, loungeRefused: String? = nil, loungeAccess: [String]? = nil,
                phoneSharing: PhoneSharing? = nil, sharingReceipt: SharingReceipt? = nil,
                sharingRevision: UUID? = nil, sharingStopPending: Bool? = nil,
                projectQuestion: ProjectQuestion? = nil, projectReceipt: SharingReceipt? = nil, memory: MemoryView? = nil,
                memoryReceipt: SharingReceipt? = nil, cacheOffer: CacheOffer? = nil, cacheOutcome: CacheOutcome? = nil,
                cacheShared: Bool? = nil, cacheReturn: CacheReturnView? = nil, workNotice: WorkNotice? = nil,
                readGap: ReadGapCard? = nil, readGapReceipt: SharingReceipt? = nil) {
        self.metrics = metrics
        self.receipt = receipt
        self.visit = visit
        self.storage = storage
        self.lounge = lounge
        self.agent = agent
        self.loungeCard = loungeCard
        self.darkAppearance = darkAppearance
        self.keepAwake = keepAwake
        self.roomCapabilities = roomCapabilities
        self.room = room
        self.loungeConfirm = loungeConfirm
        self.loungeRefused = loungeRefused
        self.loungeAccess = loungeAccess
        self.phoneSharing = phoneSharing
        self.sharingReceipt = sharingReceipt
        self.sharingRevision = sharingRevision
        self.sharingStopPending = sharingStopPending
        self.projectQuestion = projectQuestion
        self.projectReceipt = projectReceipt
        self.memory = memory
        self.memoryReceipt = memoryReceipt
        self.cacheOffer = cacheOffer
        self.cacheOutcome = cacheOutcome
        self.cacheShared = cacheShared
        self.cacheReturn = cacheReturn
        self.workNotice = workNotice?.checked(shared: cacheShared, sharing: phoneSharing, storage: storage,
                                              selection: projectQuestion, offerID: cacheOffer?.id)
        let allowed = cacheShared == true && Self.sharesDisk(phoneSharing, storage, sharingStopPending)
        self.readGap = allowed ? readGap : nil
        self.readGapReceipt = allowed ? readGapReceipt : nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cacheOffer = try? container.decodeIfPresent(CacheOffer.self, forKey: .cacheOffer)
        cacheOutcome = try? container.decodeIfPresent(CacheOutcome.self, forKey: .cacheOutcome)
        cacheShared = try? container.decodeIfPresent(Bool.self, forKey: .cacheShared)
        cacheReturn = try? container.decodeIfPresent(CacheReturnView.self, forKey: .cacheReturn)
        workNotice = try? container.decodeIfPresent(WorkNotice.self, forKey: .workNotice)
        projectQuestion = try? container.decodeIfPresent(ProjectQuestion.self, forKey: .projectQuestion)
        projectReceipt = try? container.decodeIfPresent(SharingReceipt.self, forKey: .projectReceipt)
        memory = try? container.decodeIfPresent(MemoryView.self, forKey: .memory)
        memoryReceipt = try? container.decodeIfPresent(SharingReceipt.self, forKey: .memoryReceipt)
        // A value from a newer app is not taken for any choice.
        phoneSharing = try? container.decodeIfPresent(PhoneSharing.self, forKey: .phoneSharing)
        sharingRevision = try container.decodeIfPresent(UUID.self, forKey: .sharingRevision)
        sharingStopPending = try container.decodeIfPresent(Bool.self, forKey: .sharingStopPending)
        sharingReceipt = try? container.decodeIfPresent(SharingReceipt.self, forKey: .sharingReceipt)
        roomCapabilities = try? container.decodeIfPresent([String].self, forKey: .roomCapabilities)
        room = try? container.decodeIfPresent(RoomFrame.self, forKey: .room)
        loungeConfirm = try? container.decodeIfPresent(LoungeConfirm.self, forKey: .loungeConfirm)
        loungeRefused = try? container.decodeIfPresent(String.self, forKey: .loungeRefused)
        loungeAccess = try? container.decodeIfPresent([String].self, forKey: .loungeAccess)
        loungeCard = try? container.decodeIfPresent(LoungeCard.self, forKey: .loungeCard)
        darkAppearance = try? container.decodeIfPresent(Bool.self, forKey: .darkAppearance)
        keepAwake = try? container.decodeIfPresent(KeepAwakeStatus.self, forKey: .keepAwake)
        agent = try? container.decodeIfPresent(AgentUpdate.self, forKey: .agent)
        metrics = try container.decode(Metrics.self, forKey: .metrics)
        receipt = try container.decodeIfPresent(ActionReceipt.self, forKey: .receipt)
        // A visit phase from a newer app is ignored instead of discarding the readings.
        visit = try? container.decodeIfPresent(VisitSignal.self, forKey: .visit)
        // Storage fields from a newer app are ignored the same way.
        storage = try? container.decodeIfPresent(MacStorage.self, forKey: .storage)
        // A malformed explicit scope must never fall back to the legacy flag.
        if container.contains(.readGapShared) {
            readGapShared = (try? container.decode(Bool.self, forKey: .readGapShared)) ?? false
        }
        let allowed = (readGapShared ?? cacheShared) == true
            && Self.sharesDisk(phoneSharing, storage, sharingStopPending)
        readGap = allowed ? try? container.decodeIfPresent(ReadGapCard.self, forKey: .readGap) : nil
        readGapReceipt = allowed ? try? container.decodeIfPresent(SharingReceipt.self, forKey: .readGapReceipt) : nil
        // So is a room with a theme or item this app does not know.
        lounge = try? container.decodeIfPresent(LoungeRoom.self, forKey: .lounge)
        weekly = allowsWeekly ? try? container.decodeIfPresent(WeeklyPage.self, forKey: .weekly) : nil
    }

    /// Attach only a frame issued by the disk host. The transport must still
    /// recheck that exact frame at delivery, even for an empty project list.
    public func withReadGap(_ frame: ReadGapHost.Frame?) -> Self {
        var copy = withoutReadGap()
        guard let frame, Self.sharesDisk(phoneSharing, storage, sharingStopPending) else { return copy }
        copy.readGapShared = true
        copy.readGap = frame.card
        copy.readGapReceipt = frame.receipt
        return copy
    }

    /// Preserve every independent poll field if permission for this item
    /// ended while waiting for the phone to supply its challenge.
    public func withoutReadGap() -> Self {
        var copy = self
        copy.readGapShared = nil
        copy.readGap = nil
        copy.readGapReceipt = nil
        return copy
    }

    private static func sharesDisk(_ sharing: PhoneSharing?, _ storage: MacStorage?, _ stopPending: Bool?) -> Bool {
        sharing == .receive && stopPending != true && storage != nil && storage?.withheld != true
    }
}

public struct PhoneStatus: Codable, Equatable, Sendable {
    public let action: ActionRequest?
    public let visit: VisitSignal?
    public let storage: PhoneStorage?
    /// The room revision the phone saved and shows. Earlier apps omit it.
    public let loungeAcknowledgement: LoungeAcknowledgement?
    public let loungeReply: LoungeReply?
    public let agent: AgentRequest?
    public let catStage: PhoneVisit.Stage?
    /// Asks the Mac to stop the Keep Awake choice with this ID. Sent until the Mac reports that choice gone.
    public let keepAwakeStop: UUID?
    /// What this phone can sync beyond the single card. Earlier apps omit it.
    public let roomCapabilities: [String]?
    /// Confirmations of room lines, or something the user wrote in a room.
    public let room: RoomFrame?
    /// The nonce of a run confirmation, sent while this phone still holds the approval it gave in this session.
    public let loungeConfirmed: String?
    /// Optional handoff hint, carried only inside the encrypted USB response.
    public let wifiAddress: String?
    /// The user's answer to sending requests and updates to this phone: only `receive` or `decline`, with its ID. Sent
    /// until the Mac's `sharingReceipt` names that ID. Earlier apps omit it.
    public let sharingAnswer: SharingAnswer?
    /// The projects the user chose to let MacLounge read, for the Mac's question by its ID. Sent until the Mac's
    /// `projectReceipt` names it. Earlier apps omit it.
    public let projectAnswer: ProjectAnswer?
    /// What the user did with a line MacLounge understood. Sent until the Mac's `memoryReceipt` names it.
    public let memoryAnswer: MemoryAnswer?
    /// The user's choice on the Mac's cache offer. Sent until the Mac's final `cacheOutcome` names the offer.
    public let cacheAnswer: CacheAnswer?
    /// Asks where the folders of a moved cache are now, with a choice to put some back until the Mac's look shows it
    /// handled. Earlier apps omit it.
    public let cacheReturn: CacheReturnRequest?
    public let readGapAnswer: ReadGapAnswer?
    public internal(set) var weeklyRead: WeeklyRead?

    public init(action: ActionRequest?, visit: VisitSignal? = nil, storage: PhoneStorage? = nil,
                loungeAcknowledgement: LoungeAcknowledgement? = nil, agent: AgentRequest? = nil, loungeReply: LoungeReply? = nil,
                catStage: PhoneVisit.Stage? = nil, keepAwakeStop: UUID? = nil, roomCapabilities: [String]? = nil,
                room: RoomFrame? = nil, loungeConfirmed: String? = nil, wifiAddress: String? = nil,
                sharingAnswer: SharingAnswer? = nil, projectAnswer: ProjectAnswer? = nil,
                memoryAnswer: MemoryAnswer? = nil, cacheAnswer: CacheAnswer? = nil, cacheReturn: CacheReturnRequest? = nil,
                readGapAnswer: ReadGapAnswer? = nil) {
        self.action = action
        self.visit = visit
        self.storage = storage
        self.loungeAcknowledgement = loungeAcknowledgement
        self.agent = agent
        self.loungeReply = loungeReply
        self.catStage = catStage
        self.keepAwakeStop = keepAwakeStop
        self.roomCapabilities = roomCapabilities
        self.room = room
        self.loungeConfirmed = loungeConfirmed
        self.wifiAddress = wifiAddress
        self.sharingAnswer = sharingAnswer
        self.projectAnswer = projectAnswer
        self.memoryAnswer = memoryAnswer
        self.cacheAnswer = cacheAnswer
        self.readGapAnswer = readGapAnswer
        self.cacheReturn = cacheReturn
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Only a real answer counts; anything else, including a newer app's value, is no answer.
        sharingAnswer = (try? container.decodeIfPresent(SharingAnswer.self, forKey: .sharingAnswer))?
            .flatMap { $0.choice.isAnswer ? $0 : nil }
        projectAnswer = try? container.decodeIfPresent(ProjectAnswer.self, forKey: .projectAnswer)
        memoryAnswer = try? container.decodeIfPresent(MemoryAnswer.self, forKey: .memoryAnswer)
        // A concurrent sharing change takes precedence even if this version cannot decode the new choice.
        readGapAnswer = container.contains(.sharingAnswer) ? nil
            : try? container.decodeIfPresent(ReadGapAnswer.self, forKey: .readGapAnswer)
        weeklyRead = container.contains(.sharingAnswer) || container.contains(.projectAnswer) ? nil
            : try? container.decodeIfPresent(WeeklyRead.self, forKey: .weeklyRead)
        cacheAnswer = try? container.decodeIfPresent(CacheAnswer.self, forKey: .cacheAnswer)
        cacheReturn = try? container.decodeIfPresent(CacheReturnRequest.self, forKey: .cacheReturn)
        roomCapabilities = try? container.decodeIfPresent([String].self, forKey: .roomCapabilities)
        room = try? container.decodeIfPresent(RoomFrame.self, forKey: .room)
        wifiAddress = try? container.decodeIfPresent(String.self, forKey: .wifiAddress)
        loungeConfirmed = try? container.decodeIfPresent(String.self, forKey: .loungeConfirmed)
        agent = try? container.decodeIfPresent(AgentRequest.self, forKey: .agent)
        loungeReply = try? container.decodeIfPresent(LoungeReply.self, forKey: .loungeReply)
        catStage = try? container.decodeIfPresent(PhoneVisit.Stage.self, forKey: .catStage)
        keepAwakeStop = try? container.decodeIfPresent(UUID.self, forKey: .keepAwakeStop)
        action = try container.decodeIfPresent(ActionRequest.self, forKey: .action)
        visit = try? container.decodeIfPresent(VisitSignal.self, forKey: .visit)
        storage = try? container.decodeIfPresent(PhoneStorage.self, forKey: .storage)
        loungeAcknowledgement = try? container.decodeIfPresent(LoungeAcknowledgement.self, forKey: .loungeAcknowledgement)
    }
}

public enum MacRequest: Codable, Equatable, Sendable {
    case pair(code: String, key: Data)
    case poll(Data)
}

public enum PhoneReply: Codable, Equatable, Sendable {
    case paired
    case status(Data)
    case rejected
}

public enum Wire {
    public static let usbPort: UInt16 = 48716
    public static let wifiPort: UInt16 = 48717
    public static let wifiServiceType = "_maclounge-wifi._tcp"
    public static let headerLength = 4
    public static let maximumBodyLength = 16_384
    private static let version = 1

    public enum Error: Swift.Error {
        case invalidLength, unsupportedVersion
    }

    private struct Envelope<Message: Codable>: Codable {
        let version: Int
        let message: Message
    }

    public static func encode<Message: Codable>(_ message: Message) throws -> Data {
        let body = try JSONEncoder().encode(Envelope(version: version, message: message))
        guard body.count <= maximumBodyLength else { throw Error.invalidLength }
        var length = UInt32(body.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(body)
        return frame
    }

    public static func bodyLength(_ header: Data) throws -> Int {
        guard header.count == headerLength else { throw Error.invalidLength }
        let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0, length <= maximumBodyLength else { throw Error.invalidLength }
        return Int(length)
    }

    public static func decode<Message: Codable>(_ type: Message.Type, body: Data) throws -> Message {
        guard !body.isEmpty, body.count <= maximumBodyLength else { throw Error.invalidLength }
        let envelope = try JSONDecoder().decode(Envelope<Message>.self, from: body)
        guard envelope.version == version else { throw Error.unsupportedVersion }
        return envelope.message
    }
}

extension MacPoll {
    /// This poll, or the same poll without its room frame when the frame would push it past what one wire frame
    /// carries once sealed. The frame is sent again on a later poll.
    public func fittingRoom() -> MacPoll {
        guard room != nil, let plain = try? JSONEncoder().encode(self) else { return self }
        // Sealing adds 28 bytes, the request wraps them in base64 and JSON.
        guard (plain.count + 28) * 4 / 3 + 64 > Wire.maximumBodyLength else { return self }
        var trimmed = self
        trimmed.room = nil
        trimmed.workNotice = visibleWork
        return trimmed
    }
}
