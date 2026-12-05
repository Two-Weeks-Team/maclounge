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

public struct MacPoll: Codable, Equatable, Sendable {
    public let metrics: Metrics
    public let receipt: ActionReceipt?

    public init(metrics: Metrics, receipt: ActionReceipt?) {
        self.metrics = metrics
        self.receipt = receipt
    }
}

public struct PhoneStatus: Codable, Equatable, Sendable {
    public let action: ActionRequest?

    public init(action: ActionRequest?) {
        self.action = action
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
