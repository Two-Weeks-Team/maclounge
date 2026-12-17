import Foundation

/// One simulator as `simctl list devices -j` reports it, read only.
public struct SimulatorDevice: Codable, Equatable, Sendable {
    public let udid: String
    public let name: String
    public let runtime: String
    public let deviceType: String?
    public let state: String
    public let isAvailable: Bool
    /// Bytes under the device's data folder, as CoreSimulator counts them; unknown on older Xcode.
    public let dataBytes: Int64?
    public let dataPath: String?
    public let lastBootedAt: Date?

    public init(udid: String, name: String, runtime: String, deviceType: String?, state: String, isAvailable: Bool,
                dataBytes: Int64?, dataPath: String?, lastBootedAt: Date?) {
        self.udid = udid
        self.name = name
        self.runtime = runtime
        self.deviceType = deviceType
        self.state = state
        self.isAvailable = isAvailable
        self.dataBytes = dataBytes
        self.dataPath = dataPath
        self.lastBootedAt = lastBootedAt
    }

    /// Everything an approval stands for: a device that changed in any of these is a different device.
    public var fingerprint: String {
        [udid, name, runtime, deviceType ?? "", state, isAvailable ? "1" : "0", dataBytes.map(String.init) ?? "",
         dataPath ?? "",
         lastBootedAt.map { String($0.timeIntervalSince1970) } ?? ""].joined(separator: "|")
    }
}

/// Who made a simulator: the job recorded when it was created. A device nobody recorded is never offered.
public struct SimulatorOwner: Codable, Equatable, Sendable {
    public let udid: String
    public let job: String
    public let createdAt: Date

    public init(udid: String, job: String, createdAt: Date) {
        self.udid = udid
        self.job = job
        self.createdAt = createdAt
    }
}

public struct SimulatorCandidate: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// Kept, with why. Never offered for any action.
        case keep([Reason])
        /// Recorded and idle, but something still needs a look before it can be offered.
        case review([Reason])
        /// Can be moved to the Trash once the person approves this device, after a fresh check.
        case ready
    }

    public enum Reason: String, Codable, Sendable {
        case running, unknownOwner, ownerJobRunning, failureEvidence, recentlyUsed, unavailable, sizeUnknown
    }

    public let device: SimulatorDevice
    public let status: Status
    public let owner: SimulatorOwner?
}

/// How the simulators grew between two inspections: devices that are new and growth of the ones already there,
/// never added together as one number.
public struct SimulatorGrowth: Equatable, Sendable {
    public let newDevices: [SimulatorDevice]
    public let newBytes: Int64
    public let grownBytes: Int64
    public let goneDevices: [String]
}

public enum Simulators {
    public enum Failure: Error, Equatable { case unreadable }

    /// Reads `simctl list devices -j`.
    public static func parse(_ json: Data) throws -> [SimulatorDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let byRuntime = root["devices"] as? [String: [[String: Any]]] else { throw Failure.unreadable }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        var out: [SimulatorDevice] = []
        for (runtime, devices) in byRuntime {
            for d in devices {
                guard let udid = d["udid"] as? String, let name = d["name"] as? String,
                      let state = d["state"] as? String else { throw Failure.unreadable }
                let booted = (d["lastBootedAt"] as? String).flatMap { iso.date(from: $0) ?? plain.date(from: $0) }
                out.append(SimulatorDevice(
                    udid: udid, name: name, runtime: runtime, deviceType: d["deviceTypeIdentifier"] as? String,
                    state: state, isAvailable: d["isAvailable"] as? Bool ?? false,
                    dataBytes: (d["dataPathSize"] as? NSNumber)?.int64Value, dataPath: d["dataPath"] as? String,
                    lastBootedAt: booted))
            }
        }
        return out.sorted { $0.udid < $1.udid }
    }

    /// What may be done with each device. Running, unrecorded, failure evidence, a running owner job and recent use
    /// all keep a device; only a recorded, idle, shut down and measured one is ready.
    public static func classify(_ devices: [SimulatorDevice], owners: [SimulatorOwner], failures: Set<String>,
                                runningJobs: Set<String>, now: Date,
                                idle: TimeInterval = 24 * 3600) -> [SimulatorCandidate] {
        let byUDID = Dictionary(owners.map { ($0.udid, $0) }, uniquingKeysWith: { a, _ in a })
        return devices.map { device in
            let owner = byUDID[device.udid]
            var keep: [SimulatorCandidate.Reason] = []
            var review: [SimulatorCandidate.Reason] = []
            if device.state != "Shutdown" { keep.append(.running) }
            if owner == nil { keep.append(.unknownOwner) }
            if failures.contains(device.udid) { keep.append(.failureEvidence) }
            if let owner, runningJobs.contains(owner.job) { keep.append(.ownerJobRunning) }
            let lastUse = device.lastBootedAt ?? owner?.createdAt
            if let lastUse, now.timeIntervalSince(lastUse) < idle { keep.append(.recentlyUsed) }
            if !device.isAvailable { review.append(.unavailable) }
            if device.dataBytes == nil { review.append(.sizeUnknown) }
            let status: SimulatorCandidate.Status = !keep.isEmpty ? .keep(keep) : !review.isEmpty ? .review(review) : .ready
            return SimulatorCandidate(device: device, status: status, owner: owner)
        }
    }

    public static func growth(before: [SimulatorDevice], after: [SimulatorDevice]) -> SimulatorGrowth {
        let old = Dictionary(before.map { ($0.udid, $0) }, uniquingKeysWith: { a, _ in a })
        let fresh = after.filter { old[$0.udid] == nil }
        let grown = after.compactMap { d -> Int64? in
            guard let was = old[d.udid]?.dataBytes, let now = d.dataBytes else { return nil }
            return max(0, now - was)
        }.reduce(0, +)
        let present = Set(after.map(\.udid))
        return SimulatorGrowth(newDevices: fresh, newBytes: fresh.compactMap(\.dataBytes).reduce(0, +),
                               grownBytes: grown, goneDevices: before.map(\.udid).filter { !present.contains($0) })
    }
}

/// One person's approval for one simulator, bound to what was shown: its id, everything that describes it, the
/// device set and a short expiry. It is never reused for another device or a later run.
public struct SimulatorApproval: Codable, Equatable, Sendable {
    public let udid: String
    public let fingerprint: String
    public let set: String
    public let expires: Date

    public init(device: SimulatorDevice, set: URL, now: Date, lifetime: TimeInterval = 600) {
        udid = device.udid
        fingerprint = device.fingerprint
        self.set = set.standardizedFileURL.path
        expires = now.addingTimeInterval(lifetime)
    }
}

/// What the person is shown for an approved simulator once it is checked again: the supported command that removes
/// it, which they run themselves, and how to make a like one again. Removing a simulator cannot be undone in the
/// product (its data does not come back), so MacLounge only guides; moving its folder would leave CoreSimulator
/// listing a device that is not there.
public struct SimulatorGuidance: Codable, Equatable, Sendable {
    public let device: SimulatorDevice
    public let set: String?
    public let remove: [String]
    public let recreate: [String]?
    public let freeBefore: Int64?
    public let checkedAt: Date
}

/// Measured after the person acted: whether the device is gone, and free space on its volume before and after.
public struct SimulatorReceipt: Codable, Equatable, Sendable {
    public let udid: String
    public let gone: Bool
    public let freeBefore: Int64?
    public let freeAfter: Int64?
    public let at: Date

    /// The volume's own change, which other work on the Mac can move too; reported as measured, never as reclaimed.
    public var measuredChange: Int64? {
        guard let freeBefore, let freeAfter else { return nil }
        return freeAfter - freeBefore
    }
}

public enum SimulatorCleanup {
    public enum Held: Error, Equatable {
        case expired, wrongSet, gone, changed, notReady([SimulatorCandidate.Reason]), listFailed
    }

    /// Checks the approved device again, right before showing what to run; anything changed holds it.
    /// `defaultSet` true when the set is the user's own (no `--set` in the commands).
    public static func prepare(_ approval: SimulatorApproval, set: URL, defaultSet: Bool,
                               list: () throws -> [SimulatorDevice], owners: [SimulatorOwner], failures: Set<String>,
                               runningJobs: Set<String>, now: Date, free: (URL) -> Int64?) -> Result<SimulatorGuidance, Held> {
        guard now < approval.expires else { return .failure(.expired) }
        guard approval.set == set.standardizedFileURL.path else { return .failure(.wrongSet) }
        guard let devices = try? list() else { return .failure(.listFailed) }
        guard let device = devices.first(where: { $0.udid == approval.udid }) else { return .failure(.gone) }
        guard device.fingerprint == approval.fingerprint else { return .failure(.changed) }
        let candidate = Simulators.classify([device], owners: owners, failures: failures, runningJobs: runningJobs,
                                            now: now)[0]
        switch candidate.status {
        case let .keep(why), let .review(why): return .failure(.notReady(why))
        case .ready: break
        }
        let base = ["xcrun", "simctl"] + (defaultSet ? [] : ["--set", set.path])
        let recreate = device.deviceType.map { base + ["create", device.name, $0, device.runtime] }
        return .success(SimulatorGuidance(device: device, set: defaultSet ? nil : set.path,
                                          remove: base + ["delete", device.udid], recreate: recreate,
                                          freeBefore: free(set), checkedAt: now))
    }

    /// Measures again from the same source once the person says they ran it.
    public static func verify(_ guidance: SimulatorGuidance, list: () throws -> [SimulatorDevice], set: URL,
                              now: Date, free: (URL) -> Int64?) -> SimulatorReceipt? {
        guard let devices = try? list() else { return nil }
        return SimulatorReceipt(udid: guidance.device.udid,
                                gone: !devices.contains { $0.udid == guidance.device.udid },
                                freeBefore: guidance.freeBefore, freeAfter: free(set), at: now)
    }

    /// Free bytes on the volume holding `url`, as statfs reports them.
    public static func freeBytes(_ url: URL) -> Int64? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return nil }
        return Int64(info.f_bavail) * Int64(info.f_bsize)
    }

    /// `simctl list devices -j` for one device set.
    public static func listSet(_ set: URL) throws -> [SimulatorDevice] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "--set", set.path, "list", "devices", "-j"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Simulators.Failure.unreadable }
        return try Simulators.parse(data)
    }
}
