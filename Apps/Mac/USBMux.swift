import Darwin
import Foundation
import MacLoungeKit

struct USBDevice: Equatable, Identifiable, Sendable {
    let id: String
    fileprivate let handle: UInt32

    var label: String { "USB Device · " + id.suffix(6) }
}

enum USBMux {
    enum Failure: Error { case unavailable, invalidResponse, deviceUnavailable, timedOut, closed }

    private static let socketPath = "/var/run/usbmuxd"
    private static let headerSize = 16
    private static let maxResponseSize = 256 * 1024

    static func devices() throws -> [USBDevice] {
        try withSocket { socket in
            let result = try command(["MessageType": "ListDevices"], on: socket)
            guard let entries = result["DeviceList"] as? [[String: Any]] else {
                throw Failure.invalidResponse
            }
            return entries.compactMap { item in
                guard let properties = item["Properties"] as? [String: Any],
                      properties["ConnectionType"] as? String == "USB",
                      let serial = properties["SerialNumber"] as? String,
                      !serial.isEmpty,
                      let handle = item["DeviceID"] as? UInt32,
                      handle != 0 else { return nil }
                return USBDevice(id: serial, handle: handle)
            }.sorted { $0.id < $1.id }
        }
    }

    static func exchange(device: USBDevice, request: (Data) throws -> MacRequest) throws -> (PhoneReply, Data) {
        try withSocket { socket in
            let result = try command([
                "MessageType": "Connect",
                "DeviceID": device.handle,
                "PortNumber": Wire.usbPort.bigEndian,
            ], on: socket)
            guard let number = result["Number"] as? Int, number == 0 else {
                throw Failure.deviceUnavailable
            }

            let deadline = DispatchTime.now() + .seconds(2)
            let challenge = try read(SessionCipher.challengeLength, from: socket, deadline: deadline)
            try write(Wire.encode(request(challenge)), to: socket, deadline: deadline)
            let length = try Wire.bodyLength(read(Wire.headerLength, from: socket, deadline: deadline))
            let body = try read(length, from: socket, deadline: deadline)
            return (try Wire.decode(PhoneReply.self, body: body), challenge)
        }
    }

    private static func withSocket<T>(_ operation: (Int32) throws -> T) throws -> T {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw Failure.unavailable }
        defer { Darwin.close(socket) }

        var noSignal: Int32 = 1
        guard setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(socket, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(socket, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: socketPath.utf8CString.map { UInt8(bitPattern: $0) })
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            guard errno == EINPROGRESS else { throw Failure.unavailable }
            try wait(socket, for: Int16(POLLOUT), deadline: .now() + .seconds(2))
            var error: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(socket, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else {
                throw Failure.unavailable
            }
        }
        return try operation(socket)
    }

    private static func command(_ fields: [String: Any], on socket: Int32) throws -> [String: Any] {
        var message = fields
        message["ClientVersionString"] = "MacLounge/1"
        message["ProgName"] = "MacLounge"
        message["kLibUSBMuxVersion"] = 3

        let body = try PropertyListSerialization.data(fromPropertyList: message, format: .xml, options: 0)
        // usbmuxd plist packet fields: length, protocol version, plist type, request tag.
        let words: [UInt32] = [UInt32(body.count + headerSize), 1, 8, 1]
        var packet = words.map(\.littleEndian).withUnsafeBytes { Data($0) }
        packet.append(body)

        let deadline = DispatchTime.now() + .seconds(2)
        try write(packet, to: socket, deadline: deadline)
        let header = try read(headerSize, from: socket, deadline: deadline)
        let response = header.withUnsafeBytes { bytes in
            (0..<4).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
        let size = Int(response[0])
        guard size > headerSize, size <= maxResponseSize, Array(response.dropFirst()) == [1, 8, 1] else {
            throw Failure.invalidResponse
        }

        let data = try read(size - headerSize, from: socket, deadline: deadline)
        guard let result = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw Failure.invalidResponse
        }
        return result
    }

    private static func write(_ data: Data, to socket: Int32, deadline: DispatchTime) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try wait(socket, for: Int16(POLLOUT), deadline: deadline)
                let count = Darwin.send(socket, bytes.baseAddress?.advanced(by: offset), bytes.count - offset, 0)
                if count < 0, errno == EINTR || errno == EWOULDBLOCK { continue }
                guard count > 0 else { throw Failure.closed }
                offset += count
            }
        }
    }

    private static func read(_ count: Int, from socket: Int32, deadline: DispatchTime) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { bytes in
            var offset = 0
            while offset < count {
                try wait(socket, for: Int16(POLLIN), deadline: deadline)
                let received = Darwin.recv(socket, bytes.baseAddress?.advanced(by: offset), count - offset, 0)
                if received < 0, errno == EINTR || errno == EWOULDBLOCK { continue }
                guard received > 0 else { throw Failure.closed }
                offset += received
            }
        }
        return data
    }

    private static func wait(_ socket: Int32, for events: Int16, deadline: DispatchTime) throws {
        var descriptor = pollfd(fd: socket, events: events, revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw Failure.timedOut }
            let remaining = deadline.uptimeNanoseconds - now
            let result = Darwin.poll(&descriptor, 1, Int32((remaining + 999_999) / 1_000_000))
            if result < 0, errno == EINTR { continue }
            if result == 0 { throw Failure.timedOut }
            guard result > 0, descriptor.revents & events != 0 else { throw Failure.closed }
            return
        }
    }
}
