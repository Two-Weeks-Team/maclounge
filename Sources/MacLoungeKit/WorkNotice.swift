import Foundation

/// A read-only cue. No reply, control token, local path or process command.
public struct WorkNotice: Codable, Equatable, Sendable, Identifiable {
    public enum Detail: Codable, Equatable, Sendable {
        case buildFiles(count: Int, bytes: Int64, offer: UUID?)
        case parent(children: Int, since: Int64)
        case runner
    }

    public let id: UUID
    public let project: String
    public let detail: Detail

    public init(id: UUID, project: String, detail: Detail) {
        self.id = id
        self.detail = detail
        self.project = project
    }
}
