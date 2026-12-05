import Foundation
import MacLoungeKit
import OSLog

@MainActor
public final class ActionSession {
    private let execute: @MainActor (MacAction) async -> ActionOutcome
    private let logger = Logger(subsystem: "org.maclounge.mac", category: "USB")
    private var receipts: [ActionReceipt] = []
    private var recentRequests: [UUID] = []
    private var running = false

    public init(execute: @escaping @MainActor (MacAction) async -> ActionOutcome) {
        self.execute = execute
    }

    public var pendingReceipt: ActionReceipt? { receipts.first }

    public func receive(_ reply: PhoneReply, key: Data, nonce: Data, acknowledging receipt: ActionReceipt?) throws -> Bool {
        guard case let .status(sealed) = reply else { return false }
        let status = try SessionCipher.open(PhoneStatus.self, sealed: sealed, key: key,
                                            challenge: nonce, direction: .toMac)
        if let receipt, receipts.first == receipt { receipts.removeFirst() }
        if let action = status.action { submit(action) }
        return true
    }

    private func submit(_ request: ActionRequest) {
        guard !recentRequests.contains(request.id) else { return }
        recentRequests.append(request.id)
        if recentRequests.count > 64 { recentRequests.removeFirst() }
        guard !running else {
            if receipts.count < 8 { receipts.append(ActionReceipt(id: request.id, outcome: .failed)) }
            return
        }
        running = true
        logger.notice("Action started: \(request.action.rawValue, privacy: .public)")
        Task { [weak self, execute] in
            let outcome = await execute(request.action)
            guard let self else { return }
            running = false
            receipts.append(ActionReceipt(id: request.id, outcome: outcome))
            logger.notice("Action \(request.action.rawValue, privacy: .public): \(outcome.rawValue, privacy: .public)")
        }
    }
}
