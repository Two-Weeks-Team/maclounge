import Foundation
import MacLoungeKit
import Network
import OSLog

@MainActor
final class WiFiPeer {
    private let logger = Logger(subsystem: "org.maclounge.mac", category: "Connection")
    private var registeredKey: Data?
    private var browser: NWBrowser?
    private var endpoint: NWEndpoint?
    private let localWiFi = LocalWiFi()
    private var hint = WiFiHint()
    private var attemptedAddress: String?

    /// Called only after the entire status has authenticated for the current registration.
    func authenticated(_ status: PhoneStatus, via route: ConnectionRoute) {
        let address = route == .usb ? status.wifiAddress : attemptedAddress
        hint.learn(address, on: localWiFi.subnet, now: ProcessInfo.processInfo.systemUptime)
    }

    func discover(key: Data?) {
        if key != registeredKey {
            stopBrowsing()
            registeredKey = key
            hint = WiFiHint()
            attemptedAddress = nil
        }
        guard browser == nil, let key, let name = try? SessionCipher.wifiServiceName(key: key) else { return }

        let browser = NWBrowser(for: .bonjour(type: Wire.wifiServiceType, domain: "local."),
                                using: Self.parameters())
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                let endpoint = results.lazy.compactMap { result -> NWEndpoint? in
                    guard case let .service(serviceName, type, domain, _) = result.endpoint,
                          serviceName == name,
                          let interface = result.interfaces.first(where: { $0.type == .wifi }) else { return nil }
                    // Resolve over the interface that actually discovered this Wi-Fi service.
                    return .service(name: serviceName, type: type, domain: domain, interface: interface)
                }.first
                if endpoint != nil, self.endpoint == nil { self.logger.notice("Registered Wi-Fi service discovered.") }
                self.endpoint = endpoint
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .failed, .cancelled:
                    self.stopBrowsing()
                case .waiting:
                    self.endpoint = nil
                default: break
                }
            }
        }
        browser.start(queue: .main)
    }

    func exchange(_ poll: @escaping @MainActor () -> MacPoll, key: Data) async throws -> (PhoneReply, Data, Data)? {
        guard key == registeredKey else { return nil }
        attemptedAddress = nil
        let target: NWEndpoint
        if let endpoint {
            target = endpoint
        } else {
            // Bonjour can be visible only on the USB interfaces. Never send a poll over those.
            guard let address = hint.address(on: localWiFi.subnet, now: ProcessInfo.processInfo.systemUptime),
                  let ip = IPv4Address(address), let port = NWEndpoint.Port(rawValue: Wire.wifiPort) else { return nil }
            attemptedAddress = address
            target = .hostPort(host: .ipv4(ip), port: port)
        }
        let connection = NWConnection(to: target, using: Self.parameters())
        return try await WiFiPoll(connection: connection, poll: poll, key: key).run()
    }

    private func stopBrowsing() {
        let old = browser
        browser = nil
        endpoint = nil
        old?.cancel()
    }

    private static func parameters() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        return parameters
    }
}

@MainActor
private final class WiFiPoll {
    private enum Failure: Error { case closed, timedOut }
    private typealias Reply = (PhoneReply, Data, Data)

    private let connection: NWConnection
    private let poll: @MainActor () -> MacPoll
    private let key: Data
    private let macChallenge = SessionCipher.makeChallenge()
    private let logger = Logger(subsystem: "org.maclounge.mac", category: "Connection")
    private var waiter: CheckedContinuation<Reply, Error>?
    private var deadline: Task<Void, Never>?
    private var stage = "connecting"

    init(connection: NWConnection, poll: @escaping @MainActor () -> MacPoll, key: Data) {
        self.connection = connection
        self.poll = poll
        self.key = key
    }

    func run() async throws -> (PhoneReply, Data, Data) {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { waiter in
                self.waiter = waiter
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    self?.finish(.failure(Failure.timedOut))
                }
                connection.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.waiter != nil else { return }
                        switch state {
                        case .ready:
                            if self.stage == "connecting" { self.stage = "waiting for the iPhone challenge" }
                        case let .failed(error):
                            self.finish(.failure(error))
                        default: break
                        }
                    }
                }
                connection.start(queue: .main)
                read(SessionCipher.challengeLength) { [weak self] challenge in
                    self?.sendPoll(challenge: challenge)
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func sendPoll(challenge: Data) {
        stage = "waiting for the authenticated reply"
        do {
            let context = SessionCipher.Context.wifi(mac: macChallenge, phone: challenge)
            let encrypted = try SessionCipher.seal(poll(), key: key, context: context, direction: .toPhone)
            // The Wi-Fi request prefixes the Mac challenge to the framed ciphertext.
            var request = macChallenge
            request.append(try Wire.encode(MacRequest.poll(encrypted)))
            connection.send(content: request, completion: .contentProcessed { [weak self] error in
                Task { @MainActor in
                    guard let self, self.waiter != nil else { return }
                    if let error { self.finish(.failure(error)) } else { self.readReply(challenge: challenge) }
                }
            })
        } catch {
            finish(.failure(error))
        }
    }

    private func readReply(challenge: Data) {
        read(Wire.headerLength) { [weak self] header in
            guard let self else { return }
            do {
                let length = try Wire.bodyLength(header)
                read(length) { [weak self] body in
                    guard let self else { return }
                    self.finish(Result { (try Wire.decode(PhoneReply.self, body: body), self.macChallenge, challenge) })
                }
            } catch {
                finish(.failure(error))
            }
        }
    }

    private func read(_ length: Int, completion: @escaping (Data) -> Void) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self, self.waiter != nil else { return }
                guard error == nil, let data, data.count == length else {
                    self.finish(.failure(error ?? Failure.closed))
                    return
                }
                completion(data)
            }
        }
    }

    private func finish(_ result: Result<Reply, Error>) {
        guard let waiter else { return }
        self.waiter = nil
        if case let .failure(error) = result {
            logger.debug("Wi-Fi exchange ended while \(self.stage, privacy: .public): \(error.localizedDescription, privacy: .private)")
        }
        deadline?.cancel()
        deadline = nil
        connection.cancel()
        waiter.resume(with: result)
    }
}
