import Foundation
import MacLoungeKit
import Network
import OSLog

@MainActor
final class PhoneLink: ObservableObject {
    @Published private(set) var metrics: Metrics?
    @Published private(set) var metricsHistory = MetricsHistory()
    @Published private(set) var status: ConnectionStatus = .waiting
    @Published private(set) var activeRoute: ConnectionRoute?
    @Published private(set) var actionQueue = ActionQueue()
    @Published private(set) var pairingCode: String?
    @Published private(set) var isPaired = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var visit = PhoneVisit()
    private var foreground = false
    private var listeners: [ConnectionRoute: NWListener] = [:]
    private var wifiServiceRegistered = false
    private var connections: [ObjectIdentifier: (connection: NWConnection, route: ConnectionRoute)] = [:]
    private var deadlines: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var lastReceivedAt: TimeInterval?
    private var challenge: PairingChallenge?
    private var key: Data?
    private var storageAvailable = false
    private let store = RegistrationStore<Data>(service: "org.maclounge.phone.usb")
    private let logger = Logger(subsystem: "org.maclounge.phone", category: "Connection")
    #if DEBUG
    // UI tests can hold the link's clock still to check pending actions without racing slow XCUITest menus.
    private let now: () -> TimeInterval = ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestFrozenClock")
        ? { [start = ProcessInfo.processInfo.systemUptime] in start }
        : { ProcessInfo.processInfo.systemUptime }
    #else
    private let now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    #endif

    var canInviteCat: Bool { status == .live && visit.stage == .home }

    func inviteCat(reduceMotion: Bool) {
        guard canInviteCat else { return }
        visit.invite(now: now(), departure: reduceMotion ? CatChoreography.still : CatChoreography.departure,
                     homecoming: reduceMotion ? CatChoreography.still : CatChoreography.homecoming)
        logger.notice("Cat visit invited: \(self.visit.id?.uuidString ?? "", privacy: .public)")
    }

    func callCatHome() {
        visit.recall(now: now())
        saveVisit()
    }

    /// Keeps an away visit across restarts so the cat is recalled from the Mac before it is drawn again.
    /// The saved visit names its registration, and only removing or replacing that registration clears it.
    private func saveVisit() {
        if visit.awayFromCushion, let id = visit.id, let key,
           let data = try? JSONEncoder().encode(SavedPhoneVisit(registration: VisitRegistration.tag(for: key), id: id)) {
            UserDefaults.standard.set(data, forKey: Self.visitKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.visitKey)
        }
    }

    private func restoreVisit() {
        UserDefaults.standard.removeObject(forKey: Self.earlierVisitKey)
        guard visit.id == nil, let key, let data = UserDefaults.standard.data(forKey: Self.visitKey) else { return }
        guard let saved = try? JSONDecoder().decode(SavedPhoneVisit.self, from: data),
              saved.registration == VisitRegistration.tag(for: key) else {
            // The visit belonged to a registration that is gone.
            UserDefaults.standard.removeObject(forKey: Self.visitKey)
            return
        }
        visit = PhoneVisit(restoring: saved.id, now: now(), homecoming: CatChoreography.homecoming)
        logger.notice("Recalling an earlier cat visit: \(saved.id.uuidString, privacy: .public)")
    }

    private static let visitKey = "catVisitAway"
    /// Earlier test builds saved the visit without its registration.
    private static let earlierVisitKey = "catVisitInProgress"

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
            if isPaired { restoreVisit() }
            startListeners()
        } else {
            stopListener(on: .usb)
            stopListener(on: .wifi)
            challenge = nil
            pairingCode = nil
            actionQueue.disconnected()
            visit.interrupted(now: now())
            saveVisit()
            metricsHistory.endSegment()
            status = metrics == nil ? .waiting : .stale
            activeRoute = nil
            lastReceivedAt = nil
        }
    }

    func tick() {
        guard foreground else { return }
        startListeners()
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
                activeRoute = nil
                actionQueue.disconnected()
                metricsHistory.endSegment()
            }
        }
        if actionQueue.isPending { actionQueue.expire(now: time) }
        if visit.stage != .home {
            visit.tick(now: time)
            saveVisit()
        }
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
            stopListener(on: .wifi)
            storageAvailable = true
            isPaired = false
            challenge = nil
            pairingCode = nil
            resetReadings()
            UserDefaults.standard.removeObject(forKey: Self.visitKey)
            errorMessage = nil
        } catch {
            errorMessage = "MacLounge could not remove the saved registration."
        }
    }

    private func resetReadings() {
        metrics = nil
        metricsHistory = MetricsHistory()
        lastReceivedAt = nil
        status = .waiting
        activeRoute = nil
        actionQueue = ActionQueue()
        // The saved visit stays: a new PhoneLink reloads the same registration and recalls it.
        visit = PhoneVisit()    }

    func request(_ action: MacAction) {
        guard status == .live else { return }
        actionQueue.submit(action, now: now())
    }

    private func startListeners() {
        startListener(on: .usb)
        startListener(on: .wifi)
    }

    private func startListener(on route: ConnectionRoute) {
        guard listeners[route] == nil, foreground else { return }
        let parameters = NWParameters.tcp
        let serviceName: String?
        switch route {
        case .usb:
            // usbmuxd forwards into the separate iPhone loopback listener.
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Wire.usbPort)!)
            serviceName = nil
        case .wifi:
            guard storageAvailable, let key, let name = try? SessionCipher.wifiServiceName(key: key) else { return }
            parameters.requiredInterfaceType = .wifi
            serviceName = name
        }
        do {
            // Keep the Wi-Fi port stable even while a previous Bonjour record is cached.
            let port: NWEndpoint.Port = route == .wifi ? NWEndpoint.Port(rawValue: Wire.wifiPort)! : .any
            let opened = try NWListener(using: parameters, on: port)
            listeners[route] = opened
            if let serviceName {
                opened.service = NWListener.Service(name: serviceName, type: Wire.wifiServiceType)
                opened.serviceRegistrationUpdateHandler = { [weak self, weak opened] update in
                    Task { @MainActor in
                        guard let self, let opened, self.listeners[.wifi] === opened else { return }
                        switch update {
                        case .add:
                            self.wifiServiceRegistered = true
                            self.logger.notice("Wi-Fi Bonjour service registered.")
                        case .remove:
                            self.wifiServiceRegistered = false
                            self.logger.notice("Wi-Fi Bonjour service removed.")
                            self.closeConnections(on: .wifi)
                        @unknown default: break
                        }
                    }
                }
            }
            opened.stateUpdateHandler = { [weak self, weak opened] state in
                Task { @MainActor in
                    guard let self, let opened, self.listeners[route] === opened else { return }
                    switch state {
                    case .failed, .cancelled:
                        self.stopListener(on: route)
                        if route == .usb { self.errorMessage = "USB reception could not start. Trying again…" }
                    case .ready:
                        if route == .wifi { self.logger.notice("Wi-Fi listener ready on port \(Wire.wifiPort, privacy: .public).") }
                        if route == .usb, self.errorMessage == "USB reception could not start. Trying again…" {
                            self.errorMessage = nil
                        }
                    default: break
                    }
                }
            }
            opened.newConnectionHandler = { [weak self, weak opened] connection in
                Task { @MainActor in
                    guard let self, let opened, self.listeners[route] === opened else {
                        connection.cancel()
                        return
                    }
                    self.accept(connection, route: route)
                }
            }
            opened.start(queue: .main)
        } catch {
            if route == .usb { errorMessage = "USB reception could not start. Trying again…" }
        }
    }

    private func stopListener(on route: ConnectionRoute) {
        listeners.removeValue(forKey: route)?.cancel()
        if route == .wifi { wifiServiceRegistered = false }
        closeConnections(on: route)
    }

    private func closeConnections(on route: ConnectionRoute) {
        let matching = connections.values.filter { $0.route == route }
        for entry in matching { finish(entry.connection) }
    }

    private func accept(_ connection: NWConnection, route: ConnectionRoute) {
        guard foreground, route == .usb || wifiServiceRegistered,
              connections.values.filter({ $0.route == route }).count < 4 else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = (connection, route)
        deadlines[id] = Task { [weak self, weak connection] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let connection else { return }
            self?.finish(connection)
        }
        connection.start(queue: .main)
        let openedAt = now()
        let nonce = SessionCipher.makeChallenge()
        connection.send(content: nonce, completion: .contentProcessed { [weak self, weak connection] error in
            Task { @MainActor in
                guard let self, let connection, self.connections[id] != nil else { return }
                guard error == nil else { self.finish(connection); return }
                if route == .usb {
                    self.receiveRequest(connection, context: .usb(nonce), openedAt: openedAt)
                } else {
                    self.read(connection, count: SessionCipher.challengeLength) { [weak self, weak connection] macChallenge in
                        guard let connection else { return }
                        self?.receiveRequest(connection, context: .wifi(mac: macChallenge, phone: nonce), openedAt: openedAt)
                    }
                }
            }
        })
    }

    private func receiveRequest(_ connection: NWConnection, context: SessionCipher.Context, openedAt: TimeInterval) {
        read(connection, count: Wire.headerLength) { [weak self, weak connection] header in
            guard let self, let connection else { return }
            guard let size = try? Wire.bodyLength(header) else {
                self.finish(connection)
                return
            }
            self.read(connection, count: size) { [weak self, weak connection] body in
                guard let self, let connection else { return }
                guard let request = try? Wire.decode(MacRequest.self, body: body),
                      let reply = try? Wire.encode(self.reply(to: request, context: context, openedAt: openedAt)) else {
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

    private func reply(to request: MacRequest, context: SessionCipher.Context, openedAt: TimeInterval) -> PhoneReply {
        let route = context.route
        switch request {
        case let .pair(code, offeredKey):
            guard route == .usb, storageAvailable, SessionCipher.isValidKey(offeredKey) else { return .rejected }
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
            startListener(on: .wifi)
            return .paired
        case let .poll(sealed):
            guard storageAvailable, route == .usb || wifiServiceRegistered, let key,
                  let poll = try? SessionCipher.open(MacPoll.self, sealed: sealed, key: key,
                                                     context: context, direction: .toPhone) else { return .rejected }
            let time = now()
            actionQueue.expire(now: time)
            if let receipt = poll.receipt { actionQueue.receive(receipt) }
            if ConnectionStatus.resolve(lastReceivedAt: lastReceivedAt, now: time) == .stale {
                actionQueue.disconnected()
            }
            self.metrics = poll.metrics
            metricsHistory.record(poll.metrics, at: time)
            lastReceivedAt = time
            if activeRoute != route {
                logger.notice("Received authenticated \(route.displayName, privacy: .public) updates.")
                activeRoute = route
            }
            status = .live
            let action = actionQueue.takeForDelivery()
            visit.receive(poll.visit, exchangeOpenedAt: openedAt, now: time)
            let visitSignal = visit.outbound(now: time)
            saveVisit()
            let status = PhoneStatus(action: action, visit: visitSignal)
            guard let encrypted = try? SessionCipher.seal(status, key: key, context: context,
                                                          direction: .toMac) else { return .rejected }
            if let action {
                logger.notice("Action in reply: \(action.id.uuidString, privacy: .public) via \(route.displayName, privacy: .public)")
            }
            if let visitSignal, visitSignal.phase != .stay {
                logger.notice("Visit \(visitSignal.phase.rawValue, privacy: .public): \(visitSignal.id.uuidString, privacy: .public) via \(route.displayName, privacy: .public)")
            }
            return .status(encrypted)
        }
    }
}
