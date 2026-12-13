import Foundation

/// A phone can ask for a plan. Only the Mac can run it.
public struct AgentRequest: Codable, Equatable, Sendable {
    public let session: UUID
    public let id: UUID
    public let prompt: String
    public static let limit = 1200

    public init(session: UUID, prompt: String) {
        self.session = session
        self.id = UUID()
        self.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct AgentUpdate: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case ready, busy, thinking, review, running, done, failed

        public var available: Bool { self == .ready || self == .done || self == .failed }
    }

    public let session: UUID
    public let id: UUID?
    public let phase: Phase
    public let text: String

    public init(session: UUID, id: UUID? = nil, phase: Phase, text: String = "") {
        self.session = session
        self.id = id
        self.phase = phase
        // Keep room for readings and storage in the same encrypted frame.
        self.text = text.utf8.count <= 900 ? text : String(decoding: text.utf8.prefix(840), as: UTF8.self) + "… See Mac for more."
    }
}
