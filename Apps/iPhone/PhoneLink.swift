import Foundation
import MacLoungeKit
import Network

@MainActor
final class PhoneLink: ObservableObject {
    @Published private(set) var metrics: Metrics?
    @Published private(set) var memoryHistory = MemoryHistory()
    @Published private(set) var status: ConnectionStatus = .waiting
    @Published private(set) var actionQueue = ActionQueue()
    @Published private(set) var pairingCode: String?
    @Published private(set) var isPaired = false
    @Published private(set) var errorMessage: String?
    private var foreground = false
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var deadlines: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var lastReceivedAt: TimeInterval?
    private var challenge: PairingChallenge?
    private var key: Data?
    private var storageAvailable = false
    private let store = RegistrationStore<Data>(service: "org.maclounge.phone.usb")
    private let now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    func setForeground(_ active: Bool) {
        guard active != foreground else { return }
        foreground = active
        if active {
            do {
                let storedKey = try store.load()
                if storedKey != key { resetReadings() }
                key = storedKey
                isPaired = key != nil
                storageAvailable = true
                errorMessage = nil
            } catch {
                storageAvailable = false
                errorMessage = "MacLounge could not read the saved registration."
            }
            startListener()
        } else {
            listener?.cancel()
            listener = nil
            for connection in Array(connections.values) { finish(connection) }
            challenge = nil
            pairingCode = nil
            actionQueue.disconnected()
            memoryHistory.endSegment()
            status = metrics == nil ? .waiting : .stale
            lastReceivedAt = nil
        }
    }

    func tick() {
        guard foreground else { return }
        startListener()
        let time = now()
        if let challenge, !challenge.isAvailable(now: time) {
            self.challenge = nil
            pairingCode = nil
        }
        let next: ConnectionStatus = lastReceivedAt == nil && metrics != nil
            ? .stale : ConnectionStatus.resolve(lastReceivedAt: lastReceivedAt, now: time)
        if next != status {
            status = next
            if next == .stale {
                actionQueue.disconnected()
                memoryHistory.endSegment()
            }
        }
        if actionQueue.isPending { actionQueue.expire(now: time) }
    }

    func beginPairing() {
        guard !isPaired, storageAvailable else { return }
        let code = String(format: "%06d", Int.random(in: 0...999_999))
        challenge = PairingChallenge(code: code, now: now())
        pairingCode = code
    }

    func forgetMac() {
        do {
            try store.remove()
            key = nil
            storageAvailable = true
            isPaired = false
            challenge = nil
            pairingCode = nil
            resetReadings()
            errorMessage = nil
        } catch {
            errorMessage = "MacLounge could not remove the saved registration."
        }
    }

    private func resetReadings() {
        metrics = nil
        memoryHistory = MemoryHistory()
        lastReceivedAt = nil
        status = .waiting
        actionQueue = ActionQueue()
    }

    func request(_ action: MacAction) {
        guard status == .live else { return }
        actionQueue.submit(action, now: now())
    }

    private func startListener() {
        guard listener == nil, foreground else { return }
        let parameters = NWParameters.tcp
        // usbmuxd forwards into the iPhone's loopback listener. M1 exposes no LAN listener.
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Wire.usbPort)!)
        do {
            let opened = try NWListener(using: parameters)
            listener = opened
            opened.stateUpdateHandler = { [weak self, weak opened] state in
                Task { @MainActor in
                    guard let self, let opened, self.listener === opened else { return }
                    switch state {
                    case .failed, .cancelled:
                        opened.cancel()
                        self.listener = nil
                        self.errorMessage = "USB reception could not start. Trying again…"
                    case .ready:
                        if self.errorMessage == "USB reception could not start. Trying again…" {
                            self.errorMessage = nil
                        }
                    default: break
                    }
                }
            }
            opened.newConnectionHandler = { [weak self, weak opened] connection in
                Task { @MainActor in
                    guard let self, let opened, self.listener === opened else {
                        connection.cancel()
                        return
                    }
                    self.accept(connection)
                }
            }
            opened.start(queue: .main)
        } catch {
            errorMessage = "USB reception could not start. Trying again…"
        }
    }

    private func accept(_ connection: NWConnection) {
        guard foreground, connections.count < 4 else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        deadlines[id] = Task { [weak self, weak connection] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let connection else { return }
            self?.finish(connection)
        }
        connection.start(queue: .main)
        let nonce = SessionCipher.makeChallenge()
        connection.send(content: nonce, completion: .contentProcessed { [weak self, weak connection] error in
            Task { @MainActor in
                guard let self, let connection, self.connections[id] != nil else { return }
                guard error == nil else { self.finish(connection); return }
                self.receiveRequest(connection, nonce: nonce)
            }
        })
    }

    private func receiveRequest(_ connection: NWConnection, nonce: Data) {
        read(connection, count: Wire.headerLength) { [weak self, weak connection] header in
            guard let self, let connection else { return }
            guard let size = try? Wire.bodyLength(header) else {
                self.finish(connection)
                return
            }
            self.read(connection, count: size) { [weak self, weak connection] body in
                guard let self, let connection else { return }
                guard let request = try? Wire.decode(MacRequest.self, body: body),
                      let reply = try? Wire.encode(self.reply(to: request, nonce: nonce)) else {
                    self.finish(connection)
                    return
                }
                connection.send(content: reply, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in
                    Task { @MainActor in self.finish(connection) }
                })
            }
        }
    }

    private func read(_ connection: NWConnection, count: Int, handle: @escaping (Data) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self, weak connection] data, _, _, error in
            Task { @MainActor in
                guard let self, let connection, self.connections[ObjectIdentifier(connection)] != nil else { return }
                guard error == nil, let data, data.count == count else {
                    self.finish(connection)
                    return
                }
                handle(data)
            }
        }
    }

    private func finish(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        deadlines.removeValue(forKey: id)?.cancel()
        connections.removeValue(forKey: id)
        connection.cancel()
    }

    private func reply(to request: MacRequest, nonce: Data) -> PhoneReply {
        switch request {
        case let .pair(code, offeredKey):
            guard storageAvailable, SessionCipher.isValidKey(offeredKey) else { return .rejected }
            if key == offeredKey { return .paired }
            guard key == nil, challenge?.accept(code, now: now()) == true else { return .rejected }
            do {
                try store.save(offeredKey)
            } catch {
                errorMessage = "MacLounge could not save the registration."
                return .rejected
            }
            key = offeredKey
            isPaired = true
            pairingCode = nil
            challenge = nil
            return .paired
        case let .poll(sealed):
            guard storageAvailable, let key,
                  let poll = try? SessionCipher.open(MacPoll.self, sealed: sealed, key: key,
                                                     challenge: nonce, direction: .toPhone) else { return .rejected }
            let time = now()
            actionQueue.expire(now: time)
            if let receipt = poll.receipt { actionQueue.receive(receipt) }
            if ConnectionStatus.resolve(lastReceivedAt: lastReceivedAt, now: time) == .stale {
                actionQueue.disconnected()
            }
            self.metrics = poll.metrics
            memoryHistory.record(poll.metrics, at: time)
            lastReceivedAt = time
            status = .live
            let status = PhoneStatus(action: actionQueue.takeForDelivery())
            guard let encrypted = try? SessionCipher.seal(status, key: key, challenge: nonce,
                                                          direction: .toMac) else { return .rejected }
            return .status(encrypted)
        }
    }
}
