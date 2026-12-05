import CryptoKit
import Foundation

public enum SessionCipher {
    public static let challengeLength = 16
    private static let keyLength = 32

    public enum Direction: UInt8 {
        case toPhone = 1
        case toMac = 2
    }

    public enum Context: Equatable, Sendable {
        case usb(Data)
        case wifi(mac: Data, phone: Data)

        public var route: ConnectionRoute {
            switch self {
            case .usb: .usb
            case .wifi: .wifi
            }
        }
    }

    public enum Failure: Error {
        case invalidKey, invalidChallenge, invalidBox
    }

    public static func makeKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    public static func isValidKey(_ key: Data) -> Bool {
        key.count == keyLength
    }

    public static func makeChallenge() -> Data {
        SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    public static func wifiServiceName(key: Data) throws -> String {
        guard isValidKey(key) else { throw Failure.invalidKey }
        let tag = HMAC<SHA256>.authenticationCode(
            for: Data("MacLounge Wi-Fi discovery 1".utf8), using: SymmetricKey(data: key)
        )
        return tag.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    public static func seal<Message: Encodable>(
        _ message: Message, key: Data, challenge: Data, direction: Direction
    ) throws -> Data {
        try seal(message, key: key, context: .usb(challenge), direction: direction)
    }

    public static func seal<Message: Encodable>(
        _ message: Message, key: Data, context: Context, direction: Direction
    ) throws -> Data {
        guard isValidKey(key) else { throw Failure.invalidKey }
        let authenticatedData = try authenticationData(context, direction: direction)
        let plain = try JSONEncoder().encode(message)
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key), authenticating: authenticatedData)
        guard let combined = box.combined else { throw Failure.invalidBox }
        return combined
    }

    public static func open<Message: Decodable>(
        _ type: Message.Type, sealed: Data, key: Data, challenge: Data, direction: Direction
    ) throws -> Message {
        try open(type, sealed: sealed, key: key, context: .usb(challenge), direction: direction)
    }

    public static func open<Message: Decodable>(
        _ type: Message.Type, sealed: Data, key: Data, context: Context, direction: Direction
    ) throws -> Message {
        guard isValidKey(key) else { throw Failure.invalidKey }
        let authenticatedData = try authenticationData(context, direction: direction)
        let box = try AES.GCM.SealedBox(combined: sealed)
        let plain = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: authenticatedData)
        return try JSONDecoder().decode(type, from: plain)
    }

    private static func authenticationData(_ context: Context, direction: Direction) throws -> Data {
        let label: String
        let challenges: [Data]
        switch context {
        case let .usb(phone):
            label = "MacLounge USB 1"
            challenges = [phone]
        case let .wifi(mac, phone):
            label = "MacLounge Wi-Fi 2"
            challenges = [mac, phone]
        }
        guard challenges.allSatisfy({ $0.count == challengeLength }) else { throw Failure.invalidChallenge }
        var data = Data(label.utf8)
        data.append(direction.rawValue)
        for challenge in challenges { data.append(challenge) }
        return data
    }
}
