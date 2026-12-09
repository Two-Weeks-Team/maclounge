import Foundation
import MacLoungeKit
import OSLog

@MainActor
public final class ActionSession {
    private let execute: @MainActor (MacAction) async -> ActionOutcome
    private let timeout: Duration
    private let logger = Logger(subsystem: "org.maclounge.mac", category: "Connection")
    private var receipts: [ActionReceipt] = []
    private var recentRequests: [UUID] = []
    private var unresolvedActions: Set<MacAction> = []
    private var expiration: Task<Void, Never>?
    private(set) var activeRequest: ActionRequest?

    public init(timeout: Duration = .seconds(8), execute: @escaping @MainActor (MacAction) async -> ActionOutcome) {
        self.timeout = timeout
        self.execute = execute
    }

    public var pendingReceipt: ActionReceipt? { receipts.first }

    public func receive(_ reply: PhoneReply, key: Data, nonce: Data, acknowledging receipt: ActionReceipt?) throws -> Bool {
        try receive(reply, key: key, context: .usb(nonce), acknowledging: receipt)
    }

    public func receive(_ reply: PhoneReply, key: Data, context: SessionCipher.Context,
                        acknowledging receipt: ActionReceipt?) throws -> Bool {
        try receiveStatus(reply, key: key, context: context, acknowledging: receipt) != nil
    }

    /// Opens an authenticated status, handles its action, and returns it for the other fields.
    public func receiveStatus(_ reply: PhoneReply, key: Data, context: SessionCipher.Context,
                              acknowledging receipt: ActionReceipt?) throws -> PhoneStatus? {
        guard case let .status(sealed) = reply else { return nil }
        let status = try SessionCipher.open(PhoneStatus.self, sealed: sealed, key: key,
                                            context: context, direction: .toMac)
        if let receipt, receipts.first == receipt { receipts.removeFirst() }
        if let action = status.action { submit(action, route: context.route) }
        return status
    }

    private func submit(_ request: ActionRequest, route: ConnectionRoute) {
        guard !recentRequests.contains(request.id) else {
            logger.notice("Duplicate action ignored: \(request.id.uuidString, privacy: .public) via \(route.rawValue, privacy: .public)")
            return
        }
        recentRequests.append(request.id)
        if recentRequests.count > 64 { recentRequests.removeFirst() }
        guard activeRequest == nil, unresolvedActions.insert(request.action).inserted else {
            if receipts.count < 8 { receipts.append(ActionReceipt(id: request.id, outcome: .failed)) }
            return
        }
        activeRequest = request
        logger.notice("Action started: \(request.action.rawValue, privacy: .public) \(request.id.uuidString, privacy: .public) via \(route.rawValue, privacy: .public)")
        expiration = Task { [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, finish(request) else { return }
            // The phone already marks a sent request with no receipt as unconfirmed.
            logger.notice("Action \(request.action.rawValue, privacy: .public): unconfirmed \(request.id.uuidString, privacy: .public)")
        }
        Task { [weak self, execute] in
            let outcome = await execute(request.action)
            guard let self else { return }
            unresolvedActions.remove(request.action)
            guard finish(request) else { return }
            receipts.append(ActionReceipt(id: request.id, outcome: outcome))
            logger.notice("Action \(request.action.rawValue, privacy: .public): \(outcome.rawValue, privacy: .public) \(request.id.uuidString, privacy: .public)")
        }
    }

    private func finish(_ request: ActionRequest) -> Bool {
        guard activeRequest?.id == request.id else { return false }
        activeRequest = nil
        expiration?.cancel()
        expiration = nil
        return true
    }
}
