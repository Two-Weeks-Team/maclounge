import Foundation

public enum ConnectionRoute: String, Hashable, Sendable {
    case usb, wifi

    public var displayName: String {
        switch self {
        case .usb: "USB"
        case .wifi: "Wi-Fi"
        }
    }
}

public struct PollResponse: Sendable {
    public let reply: PhoneReply
    public let context: SessionCipher.Context

    public var route: ConnectionRoute { context.route }

    @MainActor
    public static func preferred(usb: (PhoneReply, Data)?,
                                 wifi: () async -> (PhoneReply, Data, Data)?) async -> Self? {
        if let (reply, challenge) = usb {
            return Self(reply: reply, context: .usb(challenge))
        }
        guard let (reply, mac, phone) = await wifi() else { return nil }
        return Self(reply: reply, context: .wifi(mac: mac, phone: phone))
    }
}

public enum ConnectionStatus: Equatable {
    case waiting, live, stale

    public static func resolve(lastReceivedAt: TimeInterval?, now: TimeInterval) -> Self {
        guard let lastReceivedAt else { return .waiting }
        return now - lastReceivedAt < 5 ? .live : .stale
    }
}

public struct ActionQueue {
    public enum Feedback: Equatable {
        case sending, result(ActionOutcome), unconfirmed
    }

    /// Keep the accepted action with its feedback after delivery and reconnects.
    public private(set) var lastAction: MacAction?
    public private(set) var feedback: Feedback?
    private var pending: Pending?

    private struct Pending {
        let request: ActionRequest
        let expiresAt: TimeInterval
        var delivered = false
    }

    public init() {}

    public var isPending: Bool { pending != nil }

    @discardableResult
    public mutating func submit(_ action: MacAction, now: TimeInterval) -> ActionRequest? {
        guard pending == nil else { return nil }
        let request = ActionRequest(action: action)
        pending = Pending(request: request, expiresAt: now + 10)
        lastAction = action
        feedback = .sending
        return request
    }

    public mutating func takeForDelivery() -> ActionRequest? {
        guard let item = pending, !item.delivered else { return nil }
        pending?.delivered = true
        return item.request
    }

    public mutating func receive(_ receipt: ActionReceipt) {
        guard let pending, pending.delivered, pending.request.id == receipt.id else { return }
        self.pending = nil
        feedback = .result(receipt.outcome)
    }

    public mutating func expire(now: TimeInterval) {
        guard let pending, now >= pending.expiresAt else { return }
        self.pending = nil
        feedback = .unconfirmed
    }

    public mutating func disconnected() {
        guard pending != nil else { return }
        pending = nil
        feedback = .unconfirmed
    }
}

public struct PairingChallenge {
    public let code: String
    private let expiresAt: TimeInterval
    private var remainingAttempts = 5

    public init(code: String, now: TimeInterval) {
        self.code = code
        expiresAt = now + 120
    }

    public func isAvailable(now: TimeInterval) -> Bool {
        now < expiresAt && remainingAttempts > 0
    }

    public mutating func accept(_ attempt: String, now: TimeInterval) -> Bool {
        guard isAvailable(now: now) else { return false }
        remainingAttempts -= 1
        guard attempt == code else { return false }
        remainingAttempts = 0
        return true
    }
}
