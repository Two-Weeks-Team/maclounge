import CoreFoundation
import CryptoKit
import Foundation

protocol RoomLookStorage {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension UserDefaults: RoomLookStorage {}

/// The light or dark look a registered Mac last sent, kept so the iPhone opens on the same room before that Mac
/// answers again. It belongs to one registration: another Mac, or none, starts from the iPhone's own setting.
public struct SavedRoomLook {
    private let defaults: any RoomLookStorage
    private static let lookKey = "loungeDarkAppearance"
    private static let legacyOwnerKey = "loungeDarkAppearanceRegistration"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    init(storage: any RoomLookStorage) {
        defaults = storage
    }

    /// The look kept for this registration, or nil when none was kept for it.
    public func look(for registration: Data?) -> Bool? {
        guard let registration, let value = defaults.object(forKey: Self.lookKey) else { return nil }
        let owner = Self.owner(registration)
        if let record = value as? String {
            if record == Self.record(true, owner: owner) { return true }
            if record == Self.record(false, owner: owner) { return false }
            return nil
        }

        // A legacy pair has no generation. Read it without promoting it to a new observation.
        guard let dark = value as? NSNumber, CFGetTypeID(dark) == CFBooleanGetTypeID(),
              defaults.object(forKey: Self.legacyOwnerKey) as? String == owner else { return nil }
        return dark.boolValue
    }

    public func keep(_ dark: Bool, for registration: Data) {
        let record = Self.record(dark, owner: Self.owner(registration))
        // Reuse the old key so an earlier app can still clear the look. It reads only Booleans.
        defaults.set(record, forKey: Self.lookKey)
        // Retire a legacy tag only after observing its replacement in this process.
        if defaults.object(forKey: Self.legacyOwnerKey) != nil,
           defaults.object(forKey: Self.lookKey) as? String == record {
            defaults.removeObject(forKey: Self.legacyOwnerKey)
        }
    }

    private static func record(_ dark: Bool, owner: String) -> String {
        "v1:\(owner):\(dark ? "dark" : "light")"
    }

    public func forget() {
        defaults.removeObject(forKey: Self.lookKey)
        defaults.removeObject(forKey: Self.legacyOwnerKey)
    }

    /// Names the registration without keeping anything that could open a session.
    private static func owner(_ registration: Data) -> String {
        SHA256.hash(data: Data("MacLounge room look".utf8) + registration)
            .prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
