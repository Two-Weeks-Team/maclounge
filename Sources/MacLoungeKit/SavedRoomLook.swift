import CryptoKit
import Foundation

/// The light or dark look a registered Mac last sent, kept so the iPhone opens on the same room before that Mac
/// answers again. It belongs to one registration: another Mac, or none, starts from the iPhone's own setting.
public struct SavedRoomLook {
    private let defaults: UserDefaults
    private static let lookKey = "loungeDarkAppearance"
    private static let ownerKey = "loungeDarkAppearanceRegistration"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The look kept for this registration, or nil when none was kept for it.
    public func look(for registration: Data?) -> Bool? {
        guard let registration, defaults.string(forKey: Self.ownerKey) == Self.owner(registration) else { return nil }
        return defaults.object(forKey: Self.lookKey) as? Bool
    }

    public func keep(_ dark: Bool, for registration: Data) {
        defaults.set(dark, forKey: Self.lookKey)
        defaults.set(Self.owner(registration), forKey: Self.ownerKey)
    }

    public func forget() {
        defaults.removeObject(forKey: Self.lookKey)
        defaults.removeObject(forKey: Self.ownerKey)
    }

    /// Names the registration without keeping anything that could open a session.
    private static func owner(_ registration: Data) -> String {
        SHA256.hash(data: Data("MacLounge room look".utf8) + registration)
            .prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
