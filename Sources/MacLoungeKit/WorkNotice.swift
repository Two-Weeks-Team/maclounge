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

extension WorkNotice {
    func checked(shared: Bool?, sharing: PhoneSharing?, storage: MacStorage?,
                 selection: ProjectQuestion?, offerID: UUID?) -> WorkNotice? {
        let note = self
        guard shared == true, sharing == .receive,
              let storage, storage.withheld != true, let projects = selection,
              projects.unsaved != true, projects.reading.contains(note.project),
              projects.projects.filter({ $0.id == note.project }).count == 1 else { return nil }
        switch note.detail {
        case let .buildFiles(count, bytes, offer):
            guard count > 0, bytes > 0, offer == nil || offerID == offer else { return nil }
        case let .parent(children, since):
            guard children > 0, since > 0 else { return nil }
        case .runner: break
        }
        return note
    }
}

extension MacPoll {
    /// Both ends use the same gate. A missing field on an older peer grants nothing.
    public var visibleWork: WorkNotice? {
        workNotice?.checked(shared: cacheShared, sharing: phoneSharing, storage: storage,
                            selection: projectQuestion, offerID: cacheOffer?.id)
    }
}
