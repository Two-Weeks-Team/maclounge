import Darwin
import Foundation
import Network

/// A USB handoff is only usable on the local private Wi-Fi link that received it.
public struct WiFiSubnet: Equatable {
    public let address: String
    private let network: UInt32
    private let mask: UInt32

    private static func parse(_ text: String) -> UInt32? {
        var raw = in_addr()
        guard text.utf8.count <= 15, !text.utf8.contains(0),
              inet_pton(AF_INET, text, &raw) == 1 else { return nil }
        let ip = UInt32(bigEndian: raw.s_addr)
        guard ip >> 24 == 10 || ip >> 20 == 0xac1 || ip >> 16 == 0xc0a8 else { return nil }
        return ip
    }

    init?(address: String, mask: String) {
        var raw = in_addr()
        guard let ip = Self.parse(address), inet_pton(AF_INET, mask, &raw) == 1 else { return nil }
        let bits = UInt32(bigEndian: raw.s_addr)
        guard (8...30).contains(bits.nonzeroBitCount), bits.trailingZeroBitCount + bits.nonzeroBitCount == 32 else { return nil }
        self.address = address
        self.mask = bits
        network = ip & bits
    }

    func accepts(_ other: String) -> Bool {
        guard other != address, let ip = Self.parse(other) else { return false }
        return ip & mask == network && ip != network && ip != (network | ~mask)
    }
}

/// Keep only the most recent authenticated route in memory.
public struct WiFiHint {
    private var entry: (address: String, subnet: WiFiSubnet, time: TimeInterval)?
    public init() {}

    public mutating func learn(_ address: String?, on subnet: WiFiSubnet?, now: TimeInterval) {
        entry = nil
        guard let subnet, let address, subnet.accepts(address) else { return }
        entry = (address, subnet, now)
    }

    public func address(on subnet: WiFiSubnet?, now: TimeInterval) -> String? {
        guard let entry, entry.subnet == subnet, (0..<60).contains(now - entry.time) else { return nil }
        return entry.address
    }
}

public final class LocalWiFi {
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)

    public init() { monitor.start(queue: .main) }
    deinit { monitor.cancel() }

    public var subnet: WiFiSubnet? {
        let path = monitor.currentPath
        guard path.status == .satisfied, path.usesInterfaceType(.wifi),
              let wifi = path.availableInterfaces.first(where: { $0.type == .wifi && $0.name.hasPrefix("en") })
        else { return nil }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return nil }
        defer { freeifaddrs(list) }
        func ip(_ sa: UnsafeMutablePointer<sockaddr>?) -> String? {
            guard let sa, sa.pointee.sa_family == AF_INET else { return nil }
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return String(cString: text)
        }
        for row in sequence(first: list, next: { $0.pointee.ifa_next }) {
            let item = row.pointee
            guard String(cString: item.ifa_name) == wifi.name,
                  let address = ip(item.ifa_addr), let mask = ip(item.ifa_netmask) else { continue }
            return WiFiSubnet(address: address, mask: mask)
        }
        return nil
    }
}
