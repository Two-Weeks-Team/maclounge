import Foundation
import MacLoungeKit
import OSLog

@MainActor
final class MacLink: ObservableObject {
    enum Status: Equatable { case waiting, paired, live, disconnected, rejected }

    @Published private(set) var devices: [USBDevice] = []
    @Published private(set) var status: Status = .waiting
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
    private let logger = Logger(subsystem: "org.maclounge.mac", category: "USB")
    private let queue = DispatchQueue(label: "org.maclounge.mac.usb")
    private var registration: Registration?
    private var draft: Registration?
    private var sampler = MetricsSampler()
    private var lastSeen: TimeInterval?
    private var updateRun: UpdateRun?
    private var receipts: [ActionReceipt] = []
    private var executingAction: UUID?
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

    private enum PollResult: Sendable {
        case connected(PhoneStatus), rejected
    }

    init() {
        let actions = MacActions()
        self.actions = actions
        folder = actions.folder
        do {
            registration = try store.load()
            if registration != nil { status = .paired }
        } catch {
            storageAvailable = false
            message = "키체인에서 등록 정보를 읽을 수 없습니다."
        }
    }

    var needsPairing: Bool { registration == nil }
    var canPair: Bool { storageAvailable && !pairing && registration == nil }

    func run() async {
        while !Task.isCancelled {
            if !pairing { await poll() }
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
                message = "등록 코드 또는 iPhone의 기존 등록을 확인하세요."
                return
            }
            try store.save(candidate)
            registration = candidate
            draft = nil
            status = .paired
        } catch let error as RegistrationStore<Registration>.Failure {
            logger.error("Could not write pairing to Keychain (\(error.status, privacy: .public)).")
            message = "키체인에 등록 정보를 저장하지 못했습니다."
        } catch {
            message = "USB에 연결하고 iPhone에서 MacLounge를 열어 두세요."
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
            receipts = []
            status = .waiting
            message = nil
            storageAvailable = true
            sharesDiskSpace = false
        } catch {
            message = "키체인에서 등록 정보를 지우지 못했습니다."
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
        let metrics = sampler.snapshot()
        self.metrics = metrics
        let receipt = receipts.first
        let outboundMetrics = Metrics(cpuPercent: metrics.cpuPercent, memoryUsed: metrics.memoryUsed,
                                      memoryTotal: metrics.memoryTotal, diskFree: sharesDiskSpace ? metrics.diskFree : nil)
        let request = MacPoll(metrics: outboundMetrics, receipt: receipt)
        let result = try? await perform {
            let devices = try USBMux.devices()
            guard let current, let device = devices.first(where: { $0.id == current.deviceID }) else {
                return (devices, nil as PollResult?)
            }
            return (devices, try? Self.exchange(request, key: current.key, device: device))
        }
        guard !Task.isCancelled else { return }
        let detected = result?.0 ?? []
        if devices != detected { devices = detected }
        guard let current, current == registration else { return }

        switch result?.1 {
        case let .connected(statusReply):
            if let receipt, receipts.first == receipt { receipts.removeFirst() }
            let time = ProcessInfo.processInfo.systemUptime
            let gap = lastSeen.map { time - $0 } ?? 0
            lastSeen = time
            pollCount += 1
            if status != .live {
                logger.notice("USB updates active. Gap in seconds: \(gap, privacy: .public)")
            }
            recordUpdate(metrics: outboundMetrics, at: time, gap: gap)
            status = .live
            if let action = statusReply.action { execute(action, for: current) }
        case .rejected:
            updateRun = nil
            status = .rejected
        default:
            updateRun = nil
            if status == .live { logger.notice("Authenticated USB updates interrupted.") }
            status = .disconnected
        }
    }

    private nonisolated static func exchange(_ poll: MacPoll, key: Data, device: USBDevice) throws -> PollResult {
        let (reply, challenge) = try USBMux.exchange(device: device) { challenge in
            .poll(try SessionCipher.seal(poll, key: key, challenge: challenge, direction: .toPhone))
        }
        guard case let .status(sealed) = reply else { return .rejected }
        return .connected(try SessionCipher.open(PhoneStatus.self, sealed: sealed, key: key,
                                                 challenge: challenge, direction: .toMac))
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
            logger.notice("Complete USB samples: \(run.count, privacy: .public), seconds: \(duration, privacy: .public), longest gap: \(run.longestGap, privacy: .public)")
        }
    }

    private func execute(_ request: ActionRequest, for registration: Registration) {
        guard !receipts.contains(where: { $0.id == request.id }), executingAction != request.id else { return }
        guard executingAction == nil else {
            if receipts.count < 8 { receipts.append(ActionReceipt(id: request.id, outcome: .failed)) }
            return
        }
        executingAction = request.id
        Task {
            let outcome = await actions.execute(request.action)
            executingAction = nil
            guard self.registration == registration else { return }
            receipts.append(ActionReceipt(id: request.id, outcome: outcome))
            logger.notice("Action \(request.action.rawValue, privacy: .public): \(outcome.rawValue, privacy: .public)")
        }
    }

    private func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }
}
