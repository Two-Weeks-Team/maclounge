import Foundation

/// When MacLounge may keep the Mac from going to sleep on its own. Off unless the user picks a mode and then
/// agrees to it. The hold only stops idle sleep: the user can still lock the Mac or put it to sleep, and a
/// closed lid or the power button still win. Nothing is kept across a relaunch.
public enum KeepAwakeMode: Equatable, Codable, Sendable {
    case off
    /// Only while the one task the user picked runs. A pause (waiting for approval or a reply) releases the hold
    /// and a resume takes it again; when that task ends the choice ends with it, so no later task inherits it.
    case task(String)
    /// Until a time the user chose.
    case timed
    /// Until the user stops it or MacLounge quits.
    case untilStopped
}

/// What a running task is doing now. A task missing from the list has ended.
public enum KeepAwakeTask: Equatable, Sendable {
    case running, paused
}

/// What the Mac tells the phone. `id` names this one choice, so a stop the phone sent for an earlier choice never
/// ends a later one.
public struct KeepAwakeStatus: Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String

    public init(id: UUID, text: String) {
        self.id = id
        self.text = text
    }
}

public struct KeepAwakeState: Equatable, Sendable {
    public var mode: KeepAwakeMode = .off
    /// A new value for every choice the user makes, cleared when it stops.
    public var id: UUID?
    public var agreed = false
    public var until: Date?
    /// Holding on battery power is a separate choice, off by default.
    public var onBatteryToo = false
    public var onBattery = false
    public var tasks: [String: KeepAwakeTask] = [:]
    /// Why the hold could not be applied. Not tried again until the user chooses again.
    public var failure: String?

    public init() {}
}

public enum KeepAwakeEvent: Equatable, Sendable {
    case choose(KeepAwakeMode, until: Date? = nil, onBatteryToo: Bool = false)
    case agree
    case stop
    /// A stop for one choice, as the phone sends it. Ignored when that choice is already over.
    case stopChoice(UUID)
    case tasks([String: KeepAwakeTask])
    case tick(Date)
    case power(onBattery: Bool)
    case quit
    case failed(String)
}

public enum KeepAwakePolicy {
    public static let durations: [TimeInterval] = [30 * 60, 60 * 60, 2 * 60 * 60]
    /// The longest custom duration, twelve hours.
    public static let longest: TimeInterval = 12 * 60 * 60

    public static func reduce(_ state: KeepAwakeState, _ event: KeepAwakeEvent) -> KeepAwakeState {
        var next = state
        switch event {
        case let .choose(mode, until, onBatteryToo):
            if mode == .off { return reduce(state, .stop) }
            next.mode = mode
            next.id = UUID()
            next.until = mode == .timed ? until : nil
            next.onBatteryToo = onBatteryToo
            next.agreed = false
            next.failure = nil
        case .agree:
            switch next.mode {
            case .off: next.agreed = false
            case let .task(key): next.agreed = next.tasks[key] != nil
            case .timed: next.agreed = next.until != nil
            case .untilStopped: next.agreed = true
            }
        case let .stopChoice(id):
            return id == next.id ? reduce(next, .stop) : next
        case .stop, .quit:
            let tasks = next.tasks, onBattery = next.onBattery
            next = KeepAwakeState()
            next.tasks = tasks
            next.onBattery = onBattery
        case let .tasks(tasks):
            next.tasks = tasks
            if case let .task(key) = next.mode, tasks[key] == nil { return reduce(next, .stop) }
        case let .tick(now):
            if next.mode == .timed, let until = next.until, until <= now { return reduce(next, .stop) }
        case let .power(onBattery):
            next.onBattery = onBattery
        case let .failed(reason):
            next.failure = reason
            next.agreed = false
        }
        return next
    }

    /// Whether MacLounge should hold its sleep request now. Checked against the clock, not the last tick, so a
    /// slow link loop cannot stretch a timed hold.
    public static func holds(_ state: KeepAwakeState, at now: Date) -> Bool {
        guard state.agreed, state.failure == nil, !state.onBattery || state.onBatteryToo else { return false }
        switch state.mode {
        case .off: return false
        case let .task(key): return state.tasks[key] == .running
        case .timed: return state.until.map { $0 > now } ?? false
        case .untilStopped: return true
        }
    }

    /// Seconds left for a timed hold, rounded up, for the system request's own expiry.
    public static func secondsLeft(_ state: KeepAwakeState, at now: Date) -> Int? {
        guard state.mode == .timed, let until = state.until else { return nil }
        return max(0, Int(until.timeIntervalSince(now).rounded(.up)))
    }

    /// The line with the choice it belongs to, for the phone.
    public static func phoneStatus(_ state: KeepAwakeState, at now: Date) -> KeepAwakeStatus? {
        guard let id = state.id, let text = status(state, at: now) else { return nil }
        return KeepAwakeStatus(id: id, text: text)
    }

    /// One line for the menu, the settings and the phone. Nil while the option is off.
    public static func status(_ state: KeepAwakeState, at now: Date) -> String? {
        if let failure = state.failure { return "Keep Awake failed: \(failure)" }
        guard state.mode != .off else { return nil }
        guard state.agreed else { return "Keep Awake is waiting for your OK" }
        if state.onBattery && !state.onBatteryToo { return "Keep Awake paused: on battery power" }
        switch state.mode {
        case .off: return nil
        case let .task(key):
            return state.tasks[key] == .running ? "Mac stays awake until this task ends"
                                                : "Keep Awake paused while the task waits"
        case .timed:
            let end = state.until.map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
            return "Mac stays awake until \(end)"
        case .untilStopped:
            return "Mac stays awake until you stop it, even while idle"
        }
    }
}

/// Lounge tasks as the ledger reports them on the bridge, one per event: running while the ledger works on it or
/// runs its approved action, paused while it waits for the user, gone once it ends. Every cat state is read here,
/// whatever the cat then shows, so focus mode or a missed link update never changes which task is which.
public struct LoungeTasks: Equatable, Sendable {
    public private(set) var tasks: [String: KeepAwakeTask] = [:]
    private var titles: [String: String] = [:]
    private var started: [String: Date] = [:]
    /// How long the host expects each task to take, from that flow's past runs. Absent without that history.
    public private(set) var estimates: [String: TimeInterval] = [:]

    public init() {}

    public static func key(_ event: String) -> String { "lounge:\(event)" }

    public mutating func catState(
        _ state: String, event: String?, title: String? = nil, estimateMinutes: Double? = nil, at now: Date = Date()
    ) {
        guard let event else { return }
        let key = Self.key(event)
        switch state {
        case "work", "wait":
            tasks[key] = state == "work" ? .running : .paused
            if let title, !title.isEmpty { titles[key] = String(title.prefix(40)) }
            if started[key] == nil { started[key] = now }
            if let estimateMinutes, estimateMinutes > 0 { estimates[key] = estimateMinutes * 60 }
        default:
            tasks[key] = nil
            titles[key] = nil
            started[key] = nil
            estimates[key] = nil
        }
    }

    /// The subject the lounge cards show and when the task began, never its body. Two tasks with the same subject
    /// still read differently by their start time.
    public func title(_ key: String, calendar: Calendar = .current) -> String? {
        guard tasks[key] != nil else { return nil }
        let label = base(key, calendar: calendar)
        // Same subject in the same minute: number them in the order they began, only when they collide.
        let twins = tasks.keys.filter { base($0, calendar: calendar) == label }
            .sorted { (started[$0] ?? .distantPast, $0) < (started[$1] ?? .distantPast, $1) }
        guard twins.count > 1, let place = twins.firstIndex(of: key) else { return label }
        return "\(label) (\(place + 1))"
    }

    private func base(_ key: String, calendar: Calendar) -> String {
        let name = titles[key] ?? "Lounge task"
        guard let since = started[key] else { return name }
        let time = calendar.dateComponents([.hour, .minute], from: since)
        return String(format: "%@ · since %02d:%02d", name, time.hour ?? 0, time.minute ?? 0)
    }
}

/// The cat's one offer to keep the Mac awake for a long lounge task. Only with an estimate the host gave from past
/// runs, only while Keep Awake is off, and once per task: an answer, or the task ending, closes it for good.
public struct KeepAwakeOffer: Equatable, Sendable {
    /// Shorter tasks finish before idle sleep would matter.
    public static let threshold: TimeInterval = 10 * 60
    public private(set) var open: (key: String, minutes: Int)?
    private var asked: Set<String> = []

    public init() {}

    public static func == (a: KeepAwakeOffer, b: KeepAwakeOffer) -> Bool {
        a.open?.key == b.open?.key && a.open?.minutes == b.open?.minutes && a.asked == b.asked
    }

    public var text: String? { text(title: nil) }

    /// The offer naming its task, so two running tasks are never confused.
    public func text(title: String?) -> String? {
        open.map { offer in
            let subject = title.map { "“\($0)”" } ?? "This task"
            return "\(subject) may take about \(offer.minutes) minutes. Keep your Mac awake while it runs?"
        }
    }

    /// The attention item the cat raises for this offer.
    public static func item(_ key: String) -> String { "keep-awake:\(key)" }

    /// A task began or reported again. Returns true when an offer opens now.
    public mutating func consider(key: String, estimate: TimeInterval?, mode: KeepAwakeMode) -> Bool {
        guard open == nil, mode == .off, let estimate, estimate >= Self.threshold, !asked.contains(key) else { return false }
        asked.insert(key)
        open = (key, Int((estimate / 60).rounded()))
        return true
    }

    /// The user answered, Keep Awake was turned on another way, or the task ended.
    public mutating func close(_ key: String? = nil) {
        if key == nil || open?.key == key { open = nil }
    }
}
