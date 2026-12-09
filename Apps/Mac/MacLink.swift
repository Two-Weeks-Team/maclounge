import Foundation
import MacLoungeHost
import MacLoungeKit
import OSLog

@MainActor
final class MacLink: ObservableObject {
    enum Status: Equatable { case waiting, paired, live, disconnected, rejected }

    @Published private(set) var devices: [USBDevice] = []
    @Published private(set) var status: Status = .waiting
    @Published private(set) var activeRoute: ConnectionRoute?
    @Published private(set) var metrics: Metrics?
    @Published private(set) var pollCount = 0
    @Published private(set) var message: String?
    @Published private(set) var pairing = false
    @Published private(set) var folder: URL
    @Published var sharesDiskSpace = UserDefaults.standard.bool(forKey: "sharesDiskSpace") {
        didSet { UserDefaults.standard.set(sharesDiskSpace, forKey: "sharesDiskSpace") }
    }
    private let actions: MacActions
    private let store = RegistrationStore<Registration>(service: "org.maclounge.mac.usb")
    private let logger = Logger(subsystem: "org.maclounge.mac", category: "Connection")
    private let queue = DispatchQueue(label: "org.maclounge.mac.usb")
    private let wifiPeer = WiFiPeer()
    private var registration: Registration?
    private var draft: Registration?
    private var sampler = MetricsSampler()
    private let pressure = MemoryPressureMonitor()
    private var lastSeen: TimeInterval?
    private var updateRun: UpdateRun?
    private var actionSession: ActionSession
    private var visit = MacVisit()
    private let overlay = VisitOverlay()
    private var storageAvailable = true
    private var loadingDevices = false

    private struct UpdateRun {
        let startedAt: TimeInterval
        var count = 0
        var longestGap: TimeInterval = 0
    }

    private struct Registration: Codable, Equatable, Sendable {
        let deviceID: String
        let key: Data
    }

    init() {
        let actions = MacActions()
        self.actions = actions
        actionSession = ActionSession(execute: actions.execute)
        folder = actions.folder
        overlay.onEnded = { [weak self] id in self?.visit.overlayEnded(id) }
        do {
            registration = try store.load()
            if registration != nil { status = .paired }
            restoreVisitHistory()
        } catch {
            storageAvailable = false
            message = "MacLounge could not read the registration from Keychain."
        }
    }

    var needsPairing: Bool { registration == nil }
    var canPair: Bool { storageAvailable && !pairing && registration == nil }

    func run() async {
        while !Task.isCancelled {
            if !pairing { await poll() }
            if let command = visit.tick(now: ProcessInfo.processInfo.systemUptime, lastReply: lastSeen) {
                apply([command])
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func pair(deviceID: String, code: String) async {
        guard canPair, code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) else { return }
        pairing = true
        message = nil
        defer { pairing = false }
        let existing = draft.flatMap { $0.deviceID == deviceID ? $0 : nil }
        let candidate = existing ?? Registration(deviceID: deviceID, key: SessionCipher.makeKey())
        draft = candidate
        do {
            let reply = try await perform {
                guard let device = try USBMux.devices().first(where: { $0.id == deviceID }) else {
                    throw USBMux.Failure.deviceUnavailable
                }
                let (reply, _) = try USBMux.exchange(device: device) { _ in
                    .pair(code: code, key: candidate.key)
                }
                return reply
            }
            guard reply == .paired else {
                message = "Check the code and make sure the iPhone is not already registered to another Mac."
                return
            }
            try store.save(candidate)
            registration = candidate
            draft = nil
            status = .paired
        } catch let error as RegistrationStore<Registration>.Failure {
            logger.error("Could not write pairing to Keychain (\(error.status, privacy: .public)).")
            message = "MacLounge could not save the registration to Keychain."
        } catch {
            message = "Connect the iPhone by USB and leave MacLounge open on it."
        }
    }

    func forgetDevice() {
        guard !pairing else { return }
        do {
            try store.remove()
            registration = nil
            draft = nil
            lastSeen = nil
            updateRun = nil
            pollCount = 0
            actionSession = ActionSession(execute: actions.execute)
            if let command = visit.reset() { apply([command]) }
            UserDefaults.standard.removeObject(forKey: Self.visitHistoryKey)
            status = .waiting
            activeRoute = nil
            wifiPeer.discover(key: nil)
            message = nil
            storageAvailable = true
            sharesDiskSpace = false
        } catch {
            message = "MacLounge could not remove the registration from Keychain."
        }
    }

    func pickFolder() {
        if let chosen = actions.chooseFolder() { folder = chosen }
    }

    func useDownloads() {
        folder = actions.useDownloads()
    }

    private func poll() async {
        guard !loadingDevices else { return }
        loadingDevices = true
        defer { loadingDevices = false }

        let current = registration
        wifiPeer.discover(key: current?.key)
        let metrics = sampler.snapshot(pressure: pressure.current())
        self.metrics = metrics
        let receipt = actionSession.pendingReceipt
        let outboundMetrics = sharesDiskSpace ? metrics : metrics.withoutDiskSpace()
        let request = MacPoll(metrics: outboundMetrics, receipt: receipt, visit: visit.outbound)
        let result = try? await perform {
            let devices = try USBMux.devices()
            guard let current, let device = devices.first(where: { $0.id == current.deviceID }) else {
                return (devices, nil as (PhoneReply, Data)?)
            }
            let exchange = try? USBMux.exchange(device: device) { challenge in
                .poll(try SessionCipher.seal(request, key: current.key, challenge: challenge, direction: .toPhone))
            }
            return (devices, exchange)
        }
        guard !Task.isCancelled else { return }
        let detected = result?.0 ?? []
        if devices != detected { devices = detected }
        guard let current, current == registration else { return }

        let response = await PollResponse.preferred(usb: result?.1) {
            try? await wifiPeer.exchange(request, key: current.key)
        }
        guard !Task.isCancelled, current == registration else { return }

        guard let response else {
            markDisconnected()
            return
        }
        let phoneStatus = try? actionSession.receiveStatus(response.reply, key: current.key,
                                                           context: response.context, acknowledging: receipt)
        guard let phoneStatus else {
            if response.route == .wifi { logger.debug("Discarded a Wi-Fi reply that did not authenticate.") }
            if response.route == .usb, response.reply == .rejected {
                updateRun = nil
                activeRoute = nil
                status = .rejected
            } else if ConnectionStatus.resolve(lastReceivedAt: lastSeen, now: ProcessInfo.processInfo.systemUptime) != .live {
                markDisconnected()
            }
            return
        }

        let time = ProcessInfo.processInfo.systemUptime
        let gap = lastSeen.map { time - $0 } ?? 0
        lastSeen = time
        pollCount += 1
        let route = response.route
        if activeRoute != route {
            logger.notice("\(route.displayName, privacy: .public) updates active. Gap in seconds: \(gap, privacy: .public)")
            activeRoute = route
        }
        recordUpdate(metrics: outboundMetrics, at: time, gap: gap)
        // Checking for full screen and display sleep is needed only when the phone offers a visit.
        let canShow = phoneStatus.visit?.phase == .arrive && VisitOverlay.canShowVisit()
        let handled = visit.history
        let commands = visit.receive(phoneStatus.visit, now: time, canShow: canShow)
        // Save before drawing, so a restarted Mac never draws the same visit again.
        if visit.history != handled { saveVisitHistory(for: current) }
        apply(commands)
        if let cpu = outboundMetrics.cpuPercent, let memory = outboundMetrics.memoryUsed,
           let disk = outboundMetrics.diskFree {
            logger.debug("\(route.displayName, privacy: .public) sample CPU \(cpu, privacy: .public) percent, memory \(memory, privacy: .public)/\(outboundMetrics.memoryTotal, privacy: .public) bytes, disk \(disk, privacy: .public) bytes, pressure \(outboundMetrics.memoryPressure?.rawValue ?? "unavailable", privacy: .public)")
        }
        status = .live
    }

    private struct SavedVisitHistory: Codable {
        let registration: String
        let visits: [MacVisit.Record]
    }

    private static let visitHistoryKey = "catVisitHistory"

    private func saveVisitHistory(for registration: Registration) {
        let saved = SavedVisitHistory(registration: VisitRegistration.tag(for: registration.key), visits: visit.history)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        UserDefaults.standard.set(data, forKey: Self.visitHistoryKey)
    }

    /// Visits an earlier run handled for this registration are never drawn again.
    private func restoreVisitHistory() {
        guard let data = UserDefaults.standard.data(forKey: Self.visitHistoryKey) else { return }
        guard let registration, let saved = try? JSONDecoder().decode(SavedVisitHistory.self, from: data),
              saved.registration == VisitRegistration.tag(for: registration.key) else {
            UserDefaults.standard.removeObject(forKey: Self.visitHistoryKey)
            return
        }
        visit = MacVisit(history: saved.visits)
    }

    private func apply(_ commands: [MacVisit.Command]) {
        for command in commands {
            switch command {
            case let .show(id):
                logger.notice("Cat visit shown: \(id.uuidString, privacy: .public)")
                overlay.show(id)
            case let .dismiss(id):
                logger.notice("Cat visit dismissed: \(id.uuidString, privacy: .public)")
                overlay.dismiss(id)
            }
        }
    }

    private func markDisconnected() {
        updateRun = nil
        if let activeRoute {
            logger.notice("Authenticated \(activeRoute.displayName, privacy: .public) updates interrupted.")
        }
        activeRoute = nil
        status = .disconnected
    }

    private func recordUpdate(metrics: Metrics, at time: TimeInterval, gap: TimeInterval) {
        guard metrics.cpuPercent != nil, metrics.memoryUsed != nil, metrics.diskFree != nil else {
            updateRun = nil
            return
        }
        if gap >= 5 { updateRun = nil }
        var run = updateRun ?? UpdateRun(startedAt: time)
        if run.count > 0 { run.longestGap = max(run.longestGap, gap) }
        run.count += 1
        updateRun = run
        let duration = time - run.startedAt
        if run.count.isMultiple(of: 60) || (duration >= 3600 && duration - gap < 3600) {
            logger.notice("Complete samples: \(run.count, privacy: .public), seconds: \(duration, privacy: .public), longest gap: \(run.longestGap, privacy: .public)")
        }
    }

    private func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }
}
