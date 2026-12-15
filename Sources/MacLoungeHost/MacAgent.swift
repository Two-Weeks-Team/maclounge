import AppKit
import MacLoungeKit

@MainActor
public final class MacAgent: ObservableObject {
    @Published public var allowPhone = false {
        didSet {
            guard allowPhone != oldValue else { return }
            session = UUID()
            if phoneID != nil { clear() }
        }
    }
    @Published public private(set) var phase = AgentUpdate.Phase.ready
    @Published public private(set) var question = ""
    @Published public private(set) var message = ""
    @Published public private(set) var proposal: AgentPlan?
    /// A new value for every request, so Keep Awake can follow one task and not the next.
    public private(set) var request = UUID()
    public private(set) var phoneID: UUID?
    public var onPhoneRequest: (() -> Void)?
    private var session = UUID()
    private var recent: [UUID] = []
    private(set) var task: Task<Void, Never>?
    public var location: CatLocation = .unknown
    private let plan: (String, CatLocation) async throws -> AgentPlan
    private let execute: (AgentPlan) async throws -> String

    public convenience init() { self.init(plan: AgentTools.plan, execute: AgentTools.execute) }

    init(plan: @escaping (String, CatLocation) async throws -> AgentPlan, execute: @escaping (AgentPlan) async throws -> String) {
        self.plan = plan
        self.execute = execute
    }

    /// This request for Keep Awake: running while Codex plans or the plan runs, paused while it waits for review.
    public var keepAwakeTask: (key: String, state: KeepAwakeTask)? {
        switch phase {
        case .busy, .thinking, .running: ("agent:\(request)", .running)
        case .review: ("agent:\(request)", .paused)
        case .ready, .done, .failed: nil
        }
    }

    public var outbound: AgentUpdate? {
        guard allowPhone else { return nil }
        guard let phoneID else { return AgentUpdate(session: session, phase: phase.available ? .ready : .busy) }
        return AgentUpdate(session: session, id: phoneID, phase: phase, text: message)
    }

    public func receive(_ request: AgentRequest?) {
        guard allowPhone, let request, request.session == session, !recent.contains(request.id),
              !request.prompt.isEmpty, request.prompt.utf8.count <= AgentRequest.limit else { return }
        recent.append(request.id)
        if recent.count > 64 { recent.removeFirst() }
        guard phase.available else { return }
        start(request.prompt, phone: request.id)
        onPhoneRequest?()
    }

    public func ask(_ prompt: String) {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase.available, !text.isEmpty else { return }
        start(text, phone: nil)
    }

    private func start(_ text: String, phone: UUID?) {
        request = UUID()
        phoneID = phone
        question = text
        phase = .thinking
        message = "Asking Codex…"
        proposal = nil
        task = Task { [location] in
            do {
                let result = try await plan(text, location)
                try Task.checkCancellation()
                guard result.valid else { throw AgentTools.Failure.invalid }
                message = result.summary
                if result.action == .answer {
                    phase = .done
                } else {
                    proposal = result
                    phase = .review
                }
            } catch { fail(error) }
        }
    }

    /// Called only by the local review button. Consume the proposal before starting anything.
    public func run() {
        guard phase == .review, let approved = proposal else { return }
        proposal = nil
        phase = .running
        message = "Running on Mac…"
        task = Task {
            do {
                try Task.checkCancellation()
                let output = try await execute(approved)
                try Task.checkCancellation()
                message = output.isEmpty ? "Finished without output. Check the app on your Mac." : output
                phase = .done
            } catch { fail(error) }
        }
    }

    private func fail(_ error: Error) {
        guard !Task.isCancelled else { return }
        message = error.localizedDescription
        phase = .failed
    }

    public func cancel() {
        task?.cancel()
        proposal = nil
        message = phase == .running ? "Stopped waiting. Check the Mac for any changes." : "Cancelled on Mac."
        phase = .failed
    }

    public func clear() {
        cancel()
        question = ""
        message = ""
        phoneID = nil
        phase = .ready
    }
}
