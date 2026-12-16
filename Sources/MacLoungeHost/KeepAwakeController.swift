import Foundation
import IOKit.ps
import MacLoungeKit

/// A running request that keeps the Mac from idle sleep.
public protocol KeepAwakeHold: AnyObject {
    var pid: Int32 { get }
    /// Called once when the request ends without `end()`, with its exit status.
    var onExit: (@Sendable (Int32) -> Void)? { get set }
    func end()
}

/// Holds the sleep request `KeepAwakePolicy` allows, through the built-in `/usr/bin/caffeinate -i`, and nothing else.
/// `-i` stops idle sleep only, so locking, choosing Sleep, closing the lid and the power button still work, and no
/// system setting changes. `-w` ties the request to MacLounge, so it ends if the app dies, and a timed hold also
/// passes `-t` so the system ends it on time even if the app is busy. Other processes' requests are never touched.
@MainActor
public final class KeepAwakeController: ObservableObject {
    public typealias Start = @MainActor (_ seconds: Int?) throws -> KeepAwakeHold

    @Published public private(set) var state = KeepAwakeState()
    @Published public private(set) var hold: KeepAwakeHold?
    /// The cat's one offer to keep the Mac awake for a long task, while it is open.
    @Published public private(set) var offer = KeepAwakeOffer()
    private let start: Start
    private let onBattery: @MainActor () -> Bool
    private var expiry: Timer?

    public init(start: @escaping Start = Caffeinate.start, onBattery: @escaping @MainActor () -> Bool = KeepAwakeController.readBattery) {
        self.start = start
        self.onBattery = onBattery
    }

    public var status: String? { KeepAwakePolicy.status(state, at: Date()) }
    public var phoneStatus: KeepAwakeStatus? { KeepAwakePolicy.phoneStatus(state, at: Date()) }

    public func send(_ event: KeepAwakeEvent, now: Date = Date()) {
        var next = state
        // Reads the power source before the first hold, so agreeing on battery never starts one by accident.
        if case .agree = event { next = KeepAwakePolicy.reduce(next, .power(onBattery: onBattery())) }
        state = KeepAwakePolicy.reduce(next, event)
        apply(at: now)
    }

    /// Called from the link's loop with the tasks running now.
    public func update(tasks: [String: KeepAwakeTask], estimates: [String: TimeInterval] = [:], onBattery: Bool? = nil,
                       now: Date = Date()) {
        var nextOffer = offer
        if let open = nextOffer.open?.key, tasks[open] == nil || state.mode != .off { nextOffer.close(open) }
        for key in tasks.keys.sorted() where tasks[key] == .running {
            _ = nextOffer.consider(key: key, estimate: estimates[key], mode: state.mode)
        }
        if nextOffer != offer { offer = nextOffer }
        var next = KeepAwakePolicy.reduce(state, .tasks(tasks))
        next = KeepAwakePolicy.reduce(next, .power(onBattery: onBattery ?? self.onBattery()))
        next = KeepAwakePolicy.reduce(next, .tick(now))
        if next != state { state = next }
        apply(at: now)
    }

    /// Yes to the offer: Keep Awake for that task only, on power adapter unless the user chooses battery later.
    public func acceptOffer(now: Date = Date()) {
        guard let key = offer.open?.key else { return }
        offer.close(key)
        send(.choose(.task(key)), now: now)
        send(.agree, now: now)
    }

    /// No to the offer. It is not asked again for that task.
    public func declineOffer() { offer.close() }

    private func apply(at now: Date) {
        let wanted = KeepAwakePolicy.holds(state, at: now)
        if wanted, hold == nil {
            do {
                let started = try start(KeepAwakePolicy.secondsLeft(state, at: now))
                started.onExit = { [weak self, weak started] status in
                    Task { @MainActor in self?.exited(started, status: status) }
                }
                hold = started
            } catch {
                state = KeepAwakePolicy.reduce(state, .failed("couldn't start caffeinate"))
            }
        } else if !wanted, let current = hold {
            hold = nil
            current.end()
        }
        expiry?.invalidate()
        expiry = nil
        if hold != nil, let until = state.until {
            // Ends the hold on the clock even when the link loop is waiting on the phone.
            expiry = Timer.scheduledTimer(withTimeInterval: max(0, until.timeIntervalSinceNow), repeats: false) { [weak self] _ in
                Task { @MainActor in self?.send(.tick(Date())) }
            }
        }
    }

    private func exited(_ ended: KeepAwakeHold?, status: Int32) {
        guard let ended, ended === hold else { return }
        hold = nil
        let now = Date()
        if state.mode == .timed, let until = state.until, until.timeIntervalSince(now) < 2 {
            send(.tick(max(now, until)), now: max(now, until))
        } else {
            // The switch being on is not success: a request that is gone is reported as a failure.
            state = KeepAwakePolicy.reduce(state, .failed("caffeinate stopped early (status \(status))"))
        }
    }

    public static func readBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (source as String) == "Battery Power"
    }
}

public final class Caffeinate: KeepAwakeHold, @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var ended = false
    public var onExit: (@Sendable (Int32) -> Void)?

    public var pid: Int32 { process.processIdentifier }

    /// Only the fixed path and checked numbers are passed.
    @MainActor
    public static func start(seconds: Int?) throws -> KeepAwakeHold {
        var arguments = ["-i", "-w", String(ProcessInfo.processInfo.processIdentifier)]
        if let seconds {
            guard seconds > 0, TimeInterval(seconds) <= KeepAwakePolicy.longest + 60 else {
                throw CocoaError(.validationNumberTooLarge)
            }
            arguments += ["-t", String(seconds)]
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let hold = Caffeinate(process)
        process.terminationHandler = { [weak hold] process in hold?.finished(process.terminationStatus) }
        try process.run()
        return hold
    }

    private init(_ process: Process) {
        self.process = process
    }

    public func end() {
        lock.withLock { ended = true }
        if process.isRunning { process.terminate() }
    }

    private func finished(_ status: Int32) {
        let report = lock.withLock { () -> (@Sendable (Int32) -> Void)? in ended ? nil : onExit }
        report?(status)
    }
}
