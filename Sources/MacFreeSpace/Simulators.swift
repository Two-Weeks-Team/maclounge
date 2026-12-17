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
    /// True when simctl gave a last boot time that does not read as a date; nil or false when it read or was absent
    /// (never booted).
    public let bootTimeUnreadable: Bool?

    public init(udid: String, name: String, runtime: String, deviceType: String?, state: String, isAvailable: Bool,
                dataBytes: Int64?, dataPath: String?, lastBootedAt: Date?, bootTimeUnreadable: Bool? = nil) {
        self.bootTimeUnreadable = bootTimeUnreadable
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
         lastBootedAt.map { String($0.timeIntervalSince1970) } ?? (bootTimeUnreadable == true ? "unreadable" : "")]
            .joined(separator: "|")
    }
}

/// Who made a simulator, and the proof: the set it was made in, and the tag the job was given (MACLOUNGE_SIMULATOR_TAG)
/// that the device's name carries. A device that only appeared while a job ran may be Xcode's own, so it is not
/// proven; nor is a record from before sets and tags were kept. Only proven devices are ever offered.
public struct SimulatorOwner: Codable, Equatable, Sendable {
    public let udid: String
    public let job: String
    public let createdAt: Date
    public let set: String?
    public let tag: String?

    public init(udid: String, job: String, createdAt: Date, set: String? = nil, tag: String? = nil) {
        self.udid = udid
        self.job = job
        self.createdAt = createdAt
        self.set = set
        self.tag = tag
    }

    /// This record proves this device in this set.
    public func proves(_ device: SimulatorDevice, in set: String) -> Bool {
        guard let tag, !tag.isEmpty, let mine = self.set else { return false }
        return udid == device.udid && mine == set && device.name.contains(tag)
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
        case running, unknownOwner, ownerAmbiguous, ownerUnproven, bootTimeUnreadable, ownerJobRunning, failureEvidence, recentlyUsed, unavailable, sizeUnknown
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
                let raw = d["lastBootedAt"]
                let booted = (raw as? String).flatMap { iso.date(from: $0) ?? plain.date(from: $0) }
                // Never booted (no field) and a time that does not read are different things.
                let unreadable = raw != nil && !(raw is NSNull) && booted == nil
                out.append(SimulatorDevice(
                    udid: udid, name: name, runtime: runtime, deviceType: d["deviceTypeIdentifier"] as? String,
                    state: state, isAvailable: d["isAvailable"] as? Bool ?? false,
                    dataBytes: (d["dataPathSize"] as? NSNumber)?.int64Value, dataPath: d["dataPath"] as? String,
                    lastBootedAt: booted, bootTimeUnreadable: unreadable))
            }
        }
        return out.sorted { $0.udid < $1.udid }
    }

    /// What may be done with each device. Running, unrecorded, failure evidence, a running owner job and recent use
    /// all keep a device; only a recorded, idle, shut down and measured one is ready.
    public static func classify(_ devices: [SimulatorDevice], set: URL, owners: [SimulatorOwner], failures: Set<String>,
                                runningJobs: Set<String>, now: Date,
                                idle: TimeInterval = 24 * 3600) -> [SimulatorCandidate] {
        let byUDID = Dictionary(grouping: owners, by: \.udid)
        let here = set.standardizedFileURL.path
        return devices.map { device in
            // Claims from another set are about another device that shares the id.
            let claims = (byUDID[device.udid] ?? []).filter { $0.set == nil || $0.set == here }
            let proven = claims.filter { $0.proves(device, in: here) }
            // One job, however often it was recorded; two jobs claiming one device is no owner at all.
            let owner = Set(claims.map(\.job)).count == 1 && !proven.isEmpty
                ? proven.max { $0.createdAt < $1.createdAt } : nil
            var keep: [SimulatorCandidate.Reason] = []
            var review: [SimulatorCandidate.Reason] = []
            if device.state != "Shutdown" { keep.append(.running) }
            if claims.isEmpty { keep.append(.unknownOwner) }
            else if Set(claims.map(\.job)).count > 1 { keep.append(.ownerAmbiguous) }
            else if proven.isEmpty { keep.append(.ownerUnproven) }
            if failures.contains(device.udid) { keep.append(.failureEvidence) }
            if claims.contains(where: { runningJobs.contains($0.job) }) { keep.append(.ownerJobRunning) }
            // The later of its last boot and when a job made it: a device made a second ago is recent, however old
            // the boot time it carries. A boot time that does not read keeps it.
            if device.bootTimeUnreadable == true { keep.append(.bootTimeUnreadable) }
            let lastUse = ([device.lastBootedAt] + claims.map(\.createdAt)).compactMap { $0 }.max()
            if let lastUse, now.timeIntervalSince(lastUse) < idle { keep.append(.recentlyUsed) }
            if !device.isAvailable { review.append(.unavailable) }
            if device.dataBytes == nil { review.append(.sizeUnknown) }
            let status: SimulatorCandidate.Status = !keep.isEmpty ? .keep(keep) : !review.isEmpty ? .review(review) : .ready
            return SimulatorCandidate(device: device, status: status, owner: owner)
        }
    }

    /// A device this job made before that it can use again: proven its own in this set, of the same runtime and type,
    /// available, shut down, not failure evidence and claimed by no other running job. The oldest such device, so one
    /// stays in use.
    public static func reusable(_ devices: [SimulatorDevice], set: URL, record: SimulatorRecord, job: String, runtime: String,
                                deviceType: String, excludingRun run: UUID?, alive: (Int32) -> Bool) -> SimulatorDevice? {
        let here = set.standardizedFileURL.path
        let others = SimulatorRecord.runningJobs(record.runs.filter { $0.id != run }, alive: alive)
        let evidence = record.evidence(alive: alive)
        // A device another unfinished run was handed stays with it, whether that run is alive or broke off.
        let held = Set(record.runs.filter { $0.id != run && $0.endedAt == nil }.flatMap(\.used))
        return devices.filter { d in
            let claims = record.owners.filter { $0.udid == d.udid && ($0.set == nil || $0.set == here) }
            return d.runtime == runtime && d.deviceType == deviceType && d.isAvailable && d.state == "Shutdown"
                && !evidence.contains(d.udid) && !held.contains(d.udid) && !claims.isEmpty && claims.allSatisfy { $0.job == job }
                && claims.contains { $0.proves(d, in: here) } && !claims.contains { others.contains($0.job) }
        }.min { (a, b) in
            let ca = record.owners.first { $0.udid == a.udid }?.createdAt ?? .distantFuture
            let cb = record.owners.first { $0.udid == b.udid }?.createdAt ?? .distantFuture
            return (ca, a.udid) < (cb, b.udid)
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

    /// The approval, and the guidance shown under it, count only before it expires.
    public func valid(at now: Date) -> Bool { now < expires }
}

/// What the person is shown for an approved simulator once it is checked again: the supported command that removes
/// it, which they run themselves, and how to make a like one again. Removing a simulator cannot be undone in the
/// product (its data does not come back), so MacLounge only guides; moving its folder would leave CoreSimulator
/// listing a device that is not there.
public struct SimulatorGuidance: Codable, Equatable, Sendable {
    public let device: SimulatorDevice
    public let set: String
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
    /// One line a shell reads back as exactly these words: a word with anything but plain letters, digits and
    /// `@%+=:,./_-` is single-quoted, with each quote inside written as '\''.
    public static func shellLine(_ words: [String]) -> String {
        words.map { word in
            let plain = !word.isEmpty && word.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) && $0.isASCII || "@%+=:,./_-".unicodeScalars.contains($0)
            }
            return plain ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    public enum Held: Error, Equatable {
        case expired, wrongSet, gone, changed, notReady([SimulatorCandidate.Reason]), listFailed
    }

    /// Checks the approved device again, right before showing what to run; anything changed holds it.
    public static func prepare(_ approval: SimulatorApproval, set: URL, list: () throws -> [SimulatorDevice], owners: [SimulatorOwner], failures: Set<String>,
                               runningJobs: Set<String>, now: Date, free: (URL) -> Int64?) -> Result<SimulatorGuidance, Held> {
        guard approval.valid(at: now) else { return .failure(.expired) }
        guard approval.set == set.standardizedFileURL.path else { return .failure(.wrongSet) }
        guard let devices = try? list() else { return .failure(.listFailed) }
        guard let device = devices.first(where: { $0.udid == approval.udid }) else { return .failure(.gone) }
        guard device.fingerprint == approval.fingerprint else { return .failure(.changed) }
        let candidate = Simulators.classify([device], set: set, owners: owners, failures: failures, runningJobs: runningJobs,
                                            now: now)[0]
        switch candidate.status {
        case let .keep(why), let .review(why): return .failure(.notReady(why))
        case .ready: break
        }
        // The commands name the set the approval was for; only the person's own set goes without --set.
        let defaultSet = set.standardizedFileURL.path == userSet.standardizedFileURL.path
        let base = ["xcrun", "simctl"] + (defaultSet ? [] : ["--set", set.standardizedFileURL.path])
        let recreate = device.deviceType.map { base + ["create", device.name, $0, device.runtime] }
        return .success(SimulatorGuidance(device: device, set: set.standardizedFileURL.path,
                                          remove: base + ["delete", device.udid], recreate: recreate,
                                          freeBefore: free(set), checkedAt: now))
    }

    /// Measures again from the same source once the person says they ran it.
    public static func verify(_ guidance: SimulatorGuidance, list: () throws -> [SimulatorDevice], set: URL,
                              now: Date, free: (URL) -> Int64?) -> SimulatorReceipt? {
        // Measured only in the set the guidance was for.
        guard guidance.set == set.standardizedFileURL.path, let devices = try? list() else { return nil }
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

/// What maclounge-job saw about simulators: which job made which device, which of them a failed run left (failure
/// evidence), and the runs themselves, so a device made while two jobs overlapped is credited to neither.
public struct SimulatorRecord: Codable, Equatable, Sendable {
    public struct Run: Codable, Equatable, Sendable {
        public let id: UUID
        public let job: String
        public let pid: Int32
        public let startedAt: Date
        public var endedAt: Date?
        public var set: String = ""
        public var tag: String = ""
        /// Devices this run was handed to use again; a failed or broken-off run keeps them as evidence.
        public var used: [String] = []

        init(id: UUID, job: String, pid: Int32, startedAt: Date, set: String, tag: String) {
            self.id = id
            self.job = job
            self.pid = pid
            self.startedAt = startedAt
            self.set = set
            self.tag = tag
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            job = try c.decode(String.self, forKey: .job)
            pid = try c.decode(Int32.self, forKey: .pid)
            startedAt = try c.decode(Date.self, forKey: .startedAt)
            endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
            set = try c.decodeIfPresent(String.self, forKey: .set) ?? ""
            tag = try c.decodeIfPresent(String.self, forKey: .tag) ?? ""
            used = try c.decodeIfPresent([String].self, forKey: .used) ?? []
        }
    }

    public var version = 1
    public var owners: [SimulatorOwner] = []
    public var failures: [String] = []
    public var runs: [Run] = []

    public init() {}

    /// Jobs whose run is still going: a run with no end whose process is alive.
    public func runningJobs(alive: (Int32) -> Bool) -> Set<String> { Self.runningJobs(runs, alive: alive) }

    static func runningJobs(_ runs: [Run], alive: (Int32) -> Bool) -> Set<String> {
        Set(runs.filter { $0.endedAt == nil && alive($0.pid) }.map(\.job))
    }

    public func run(_ id: UUID) -> Run? { runs.first { $0.id == id } }

    /// Starts a run in a set; its tag is what the job puts in the names of the simulators it makes.
    public mutating func begin(_ job: String, pid: Int32, set: URL, now: Date) -> UUID {
        let id = UUID()
        let tag = "mlj-" + id.uuidString.prefix(8).lowercased()
        runs.append(Run(id: id, job: job, pid: pid, startedAt: now, set: set.standardizedFileURL.path, tag: tag))
        return id
    }

    public func tag(of run: UUID) -> String? { runs.first { $0.id == run }?.tag }

    /// Credits the devices that appeared during this run to its job, and marks them as evidence when it failed. A
    /// device that appeared while another run overlapped this one stays unrecorded, so it is kept.
    /// Credits the devices that appeared during this run and carry its tag to its job, in its set. A device that
    /// appeared without the tag may be Xcode's own or another run's, so it is not credited; when the run failed, every
    /// device that appeared is kept as evidence.
    @discardableResult
    public mutating func end(_ id: UUID, before: Set<String>, after: [SimulatorDevice], exitCode: Int32, now: Date,
                             alive: (Int32) -> Bool) -> (credited: [String], uncredited: [String]) {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return ([], []) }
        runs[index].endedAt = now
        let run = runs[index]
        let appeared = after.filter { !before.contains($0.udid) }
        let tagged = appeared.filter { device in
            !run.tag.isEmpty && device.name.contains(run.tag) && !owners.contains { $0.udid == device.udid && $0.set == run.set }
        }
        owners += tagged.map { SimulatorOwner(udid: $0.udid, job: run.job, createdAt: now, set: run.set, tag: run.tag) }
        // A failed run keeps what it made and what it was handed to use again.
        if exitCode != 0 { failures += (appeared.map(\.udid) + run.used).filter { !failures.contains($0) }.uniqued() }
        // Old finished runs are no longer needed for the running list.
        runs = runs.filter { $0.endedAt == nil || now.timeIntervalSince($0.endedAt!) < 7 * 86_400 }
        let credited = tagged.map(\.udid)
        return (credited, appeared.map(\.udid).filter { !credited.contains($0) })
    }

    /// Links a device a run is about to use to that run, so a failure or a break-off keeps it.
    @discardableResult
    public mutating func use(_ id: UUID, udid: String) -> Bool {
        guard let index = runs.firstIndex(where: { $0.id == id && $0.endedAt == nil }) else { return false }
        if !runs[index].used.contains(udid) { runs[index].used.append(udid) }
        return true
    }

    /// Devices kept as evidence: those of failed runs, and those handed to runs that stopped without ending.
    public func evidence(alive: (Int32) -> Bool) -> Set<String> {
        Set(failures).union(runs.filter { $0.endedAt == nil && !alive($0.pid) }.flatMap(\.used))
    }

    /// Devices no longer listed are no longer anyone's.
    public mutating func forget(missing devices: [SimulatorDevice]) {
        let present = Set(devices.map(\.udid))
        owners.removeAll { !present.contains($0.udid) }
        failures.removeAll { !present.contains($0) }
    }
}

/// The record file: MACLOUNGE_SIMULATOR_LEDGER, or next to the Mac app's files. Locked while it changes; a file this
/// version cannot read is never written over.
public struct SimulatorLedger: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public static var standard: SimulatorLedger {
        if let path = ProcessInfo.processInfo.environment["MACLOUNGE_SIMULATOR_LEDGER"], !path.isEmpty {
            return SimulatorLedger(url: URL(fileURLWithPath: path))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SimulatorLedger(url: support.appendingPathComponent("org.maclounge.mac/Simulators.json"))
    }

    public struct Unreadable: Error, CustomStringConvertible {
        public let url: URL
        public var description: String { "the simulator record at \(url.path) cannot be read; it was left unchanged" }
    }

    /// Dates keep their fractions; records from before, kept to the second, still read.
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) {
                return date
            }
            return try Date(text, strategy: .iso8601)
        }
        return d
    }()

    public func read() throws -> SimulatorRecord {
        guard FileManager.default.fileExists(atPath: url.path) else { return SimulatorRecord() }
        guard let data = try? Data(contentsOf: url), let record = try? Self.decoder.decode(SimulatorRecord.self, from: data),
              record.version == 1
        else { throw Unreadable(url: url) }
        return record
    }

    public func update<T>(_ body: (inout SimulatorRecord) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw Unreadable(url: url) }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }
        var record = try read()
        let out = try body(&record)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)))
        }
        try encoder.encode(record).write(to: url, options: .atomic)
        return out
    }

    public static func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
}

public extension SimulatorCleanup {
    /// The person's own device set, the one Xcode uses.
    static var userSet: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/CoreSimulator/Devices")
    }

    /// `simctl list devices -j` for the person's own set, or one set given.
    static func list(_ set: URL?) throws -> [SimulatorDevice] {
        guard let set, set.standardizedFileURL.path != userSet.standardizedFileURL.path else {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["simctl", "list", "devices", "-j"]
            let out = Pipe()
            process.standardOutput = out
            process.standardError = Pipe()
            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Simulators.Failure.unreadable }
            return try Simulators.parse(data)
        }
        return try listSet(set)
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
