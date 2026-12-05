import CryptoKit
import Foundation

public enum SessionCipher {
    public static let challengeLength = 16
    private static let keyLength = 32

    public enum Direction: UInt8 {
        case toPhone = 1
        case toMac = 2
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
        _ message: Message, key: Data, challenge: Data, direction: Direction, route: ConnectionRoute = .usb
    ) throws -> Data {
        guard isValidKey(key) else { throw Failure.invalidKey }
        let context = try authenticationContext(challenge, direction: direction, route: route)
        let plain = try JSONEncoder().encode(message)
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key), authenticating: context)
        guard let combined = box.combined else { throw Failure.invalidBox }
        return combined
    }

    public static func open<Message: Decodable>(
        _ type: Message.Type, sealed: Data, key: Data, challenge: Data, direction: Direction, route: ConnectionRoute = .usb
    ) throws -> Message {
        guard isValidKey(key) else { throw Failure.invalidKey }
        let context = try authenticationContext(challenge, direction: direction, route: route)
        let box = try AES.GCM.SealedBox(combined: sealed)
        let plain = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: context)
        return try JSONDecoder().decode(type, from: plain)
    }

    private static func authenticationContext(_ challenge: Data, direction: Direction, route: ConnectionRoute) throws -> Data {
        guard challenge.count == challengeLength else { throw Failure.invalidChallenge }
        let label = switch route {
        case .usb: "MacLounge USB 1"
        case .wifi: "MacLounge Wi-Fi 1"
        }
        var context = Data(label.utf8)
        context.append(direction.rawValue)
        context.append(challenge)
        return context
    }
}
