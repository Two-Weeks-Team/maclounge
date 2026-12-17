import Darwin
import Foundation
import MacFreeSpace
import MacLoungeKit

// maclounge-job: checks before a job starts whether it should fit on the disk, and records what it used.
//
//   maclounge-job check --project P --tool T [--version V --os O --model M --isolation I --capture C --path DIR]
//                       [--need BYTES|NGB] [--reserve NGB]
//   maclounge-job run   (same options) [--force] [--every SECONDS] -- command args...
//   maclounge-job list
//   maclounge-job device --runtime RUNTIME-ID --type DEVICE-TYPE-ID [--name LABEL] [--keep-state]   (inside run)
//
// check prints what it found and exits 0 (should fit), 3 (may not fit), 4 (nothing known, or a job running with nothing
// known) or 5 (the jobs file cannot be read; it is left unchanged). run starts the command only when check says 0, or
// with --force (never on 5), and then exits with the command's own code. A job already running is
// never stopped. Records go to MACLOUNGE_JOB_LEDGER, or next to the Mac app's files.
//
// run also gives the job MACLOUNGE_SIMULATOR_TAG and MACLOUNGE_SIMULATOR_SET: a simulator the job makes in that set
// (the person's own, or --simulator-set DIR) with the tag in its name is recorded as the job's. Devices that appear
// without the tag may be Xcode's own, so they are credited to no one; every device that appears during a failed run is
// kept as evidence. Simulator records go to MACLOUNGE_SIMULATOR_LEDGER, or next to the Mac app's files.

struct Options {
    var command = ""
    var key = StorageJobKey(project: "", tool: "")
    var need: UInt64?
    var reserve = StoragePolicy().jobReserve
    var force = false
    var every: TimeInterval = 1
    var rest: [String] = []
    var simulatorSet: URL?
    var runtime: String?
    var deviceType: String?
    var deviceName: String?
    var keepState = false
}

func bytes(_ text: String) -> UInt64? {
    let lower = text.lowercased()
    if lower.hasSuffix("gb"), let value = Double(lower.dropLast(2)) { return UInt64(value * 1e9) }
    return UInt64(text)
}

func need<T>(_ value: T?, _ message: String) -> T {
    guard let value else { fail(message) }
    return value
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(64)
}

func parse(_ arguments: [String]) -> Options {
    var options = Options()
    var args = arguments[...]
    guard let command = args.popFirst() else { fail("usage: maclounge-job check|run|list ...") }
    options.command = command
    while let arg = args.popFirst() {
        if arg == "--" {
            options.rest = Array(args)
            break
        }
        if arg == "--force" {
            options.force = true
            continue
        }
        if arg == "--keep-state" {
            options.keepState = true
            continue
        }
        guard let value = args.popFirst() else { fail("\(arg) needs a value") }
        switch arg {
        case "--project": options.key.project = value
        case "--tool": options.key.tool = value
        case "--version": options.key.version = value
        case "--os": options.key.os = value
        case "--model": options.key.model = value
        case "--isolation": options.key.isolation = value
        case "--capture": options.key.capture = value
        case "--path": options.key.path = value
        case "--simulator-set": options.simulatorSet = URL(fileURLWithPath: value)
        case "--runtime": options.runtime = value
        case "--type": options.deviceType = value
        case "--name": options.deviceName = value
        case "--need": options.need = need(bytes(value), "--need takes bytes or a number with GB")
        case "--reserve": options.reserve = need(bytes(value), "--reserve takes bytes or a number with GB")
        case "--every": options.every = need(TimeInterval(value), "--every takes seconds")
        default: fail("unknown option \(arg)")
        }
    }
    return options
}

/// Free space where the job writes: the same reading the Mac app takes.
func freeSpace(at path: String) -> UInt64? {
    ((try? FileManager.default.attributesOfFileSystem(forPath: path))?[.systemFreeSize] as? NSNumber)?.uint64Value
}

func gigabytes(_ value: UInt64) -> String { String(format: "%.2f GB", Double(value) / 1e9) }

func report(_ check: StorageJobs.Check, free: UInt64, jobs: StorageJobs, key: StorageJobKey, need: UInt64?) -> String {
    let expected = jobs.expected(key, stated: need).map(gigabytes) ?? "unknown"
    let recent = jobs.done.filter { $0.key == key && $0.end != nil }.suffix(StorageJobs.recent)
    let failed = recent.filter { ($0.exitCode ?? 0) != 0 }.count
    var line = "free \(gigabytes(free)); expected peak \(expected) from \(recent.count - failed) successful and \(failed) failed past run(s)"
    if let need { line += " and a stated \(gigabytes(need))" }
    line += "; still reserved by running jobs \(gigabytes(jobs.reserved))"
    switch check {
    case let .fits(total): return "fits: needs \(gigabytes(total)) with the reserve; " + line
    case let .short(total): return "may not fit: needs \(gigabytes(total)) with the reserve; " + line
    case .unknown where jobs.runningUnknown:
        return "unknown: a job is running with nothing known about how much it will use; " + line
    case .unknown: return "unknown: no successful past run under these conditions and no stated need; " + line
    }
}

let options = parse(Array(CommandLine.arguments.dropFirst()))
let ledger = StorageJobLedger.standard

/// Reads the jobs, or stops with 5 and the reason; nothing is started and the file is not touched.
func jobsOrStop() -> StorageJobs {
    do {
        return try ledger.read()
    } catch {
        FileHandle.standardError.write(Data("maclounge-job: \(error); nothing was started\n".utf8))
        exit(5)
    }
}
let volume = options.key.path.isEmpty ? NSHomeDirectory() : options.key.path

switch options.command {
case "device":
    // Inside a job started by run: a simulator of this runtime and type the job made before and can use again
    // (erased first, so no state carries over, unless --keep-state), or a new one carrying the run's tag.
    let env = ProcessInfo.processInfo.environment
    guard let tag = env["MACLOUNGE_SIMULATOR_TAG"], let setPath = env["MACLOUNGE_SIMULATOR_SET"],
          let job = env["MACLOUNGE_JOB_NAME"], let runtime = options.runtime, let type = options.deviceType
    else { fail("device runs inside maclounge-job run and needs --runtime and --type") }
    let set = URL(fileURLWithPath: setPath)
    func simctl(_ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["simctl"] + (set.standardizedFileURL.path == SimulatorCleanup.userSet.standardizedFileURL.path ? [] : ["--set", set.path]) + args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.standardError
        guard (try? p.run()) != nil else { return (127, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    guard let devices = try? SimulatorCleanup.list(set), let record = try? SimulatorLedger.standard.read() else {
        fail("could not read the simulators or their record; nothing was made")
    }
    let runID = env["MACLOUNGE_SIMULATOR_RUN"].flatMap(UUID.init(uuidString:))
    // The device chosen is linked to this run before anything is done to it, so a failure or a break-off keeps it.
    func claim(_ udid: String) -> Bool {
        guard let runID else { return false }
        return (try? SimulatorLedger.standard.update { $0.use(runID, udid: udid) }) == true
    }
    if let again = Simulators.reusable(devices, set: set, record: record, job: job, runtime: runtime, deviceType: type,
                                       excludingRun: runID, alive: SimulatorLedger.alive) {
        guard claim(again.udid) else { fail("could not record that this run uses \(again.udid); not used") }
        if !options.keepState {
            guard simctl(["erase", again.udid]).0 == 0 else { fail("could not erase \(again.udid); not used") }
        }
        FileHandle.standardError.write(Data("maclounge-job: using \(again.name) again\(options.keepState ? "" : ", erased")\n".utf8))
        print(again.udid)
    } else {
        let name = (options.deviceName ?? job) + " " + tag
        let (code, udid) = simctl(["create", name, type, runtime])
        guard code == 0, !udid.isEmpty else { fail("simctl create failed") }
        guard claim(udid) else { fail("made \(udid) but could not record that this run uses it") }
        FileHandle.standardError.write(Data("maclounge-job: made \(name)\n".utf8))
        print(udid)
    }
case "list":
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    print(String(decoding: try encoder.encode(jobsOrStop()), as: UTF8.self))
case "check", "run":
    guard !options.key.project.isEmpty, !options.key.tool.isEmpty else { fail("--project and --tool are required") }
    guard let free = freeSpace(at: volume) else { fail("could not read free space at \(volume)") }
    if options.command == "check" {
        let jobs = jobsOrStop()
        let check = jobs.check(options.key, stated: options.need, free: free, reserve: options.reserve)
        print(report(check, free: free, jobs: jobs, key: options.key, need: options.need))
        exit(check.exitCode)
    }
    guard !options.rest.isEmpty else { fail("run needs a command after --") }
    // Check and reserve in one step, so two jobs starting together each see the other.
    _ = jobsOrStop()
    let (check, said, id): (StorageJobs.Check, String, UUID?)
    do {
      (check, said, id) = try ledger.update { jobs in
        let check = jobs.check(options.key, stated: options.need, free: free, reserve: options.reserve)
        // Said as it stood before this job reserved anything.
        let said = report(check, free: free, jobs: jobs, key: options.key, need: options.need)
        guard check.exitCode == 0 || options.force else { return (check, said, nil) }
        let id = jobs.start(options.key, free: free, stated: options.need, pid: getpid(), forced: check.exitCode != 0,
                            every: options.every)
        return (check, said, id)
      }
    } catch {
        FileHandle.standardError.write(Data("maclounge-job: \(error); nothing was started\n".utf8))
        exit(5)
    }
    FileHandle.standardError.write(Data(("maclounge-job: " + said + "\n").utf8))
    guard let id else {
        FileHandle.standardError.write(Data("maclounge-job: not started; pass --force to start anyway\n".utf8))
        exit(check.exitCode)
    }
    // Simulators before the job, so the ones it makes can be credited to it. A list that cannot be read records none.
    let simulators = SimulatorLedger.standard
    let jobName = [options.key.project, options.key.tool].joined(separator: " · ")
    let simulatorsBefore = (try? SimulatorCleanup.list(options.simulatorSet)).map { Set($0.map(\.udid)) }
    let simulatorSet = options.simulatorSet ?? SimulatorCleanup.userSet
    let simulatorRun = simulatorsBefore == nil ? nil
        : try? simulators.update { $0.begin(jobName, pid: getpid(), set: simulatorSet, now: Date()) }
    let simulatorTag = simulatorRun.flatMap { id in (try? simulators.read())?.tag(of: id) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    if let simulatorTag {
        var environment = ProcessInfo.processInfo.environment
        environment["MACLOUNGE_SIMULATOR_TAG"] = simulatorTag
        environment["MACLOUNGE_SIMULATOR_SET"] = simulatorSet.path
        environment["MACLOUNGE_SIMULATOR_RUN"] = simulatorRun?.uuidString
        environment["MACLOUNGE_JOB_NAME"] = jobName
        process.environment = environment
        FileHandle.standardError.write(Data("maclounge-job: simulators this job makes count as its own when their name has \(simulatorTag)\n".utf8))
    }
    process.arguments = options.rest
    try process.run()
    var lowest = free
    var lastSave = Date()
    while process.isRunning {
        Thread.sleep(forTimeInterval: options.every)
        if let now = freeSpace(at: volume), now < lowest {
            lowest = now
            if Date().timeIntervalSince(lastSave) >= 5 {
                // The Mac app sees how much a long job has used so far.
                try? ledger.update { $0.observe(id, free: lowest) }
                lastSave = Date()
            }
        }
    }
    let end = freeSpace(at: volume) ?? lowest
    try ledger.update { jobs in
        jobs.observe(id, free: lowest)
        jobs.end(id, free: end, exitCode: process.terminationStatus)
    }
    if let simulatorRun, let simulatorsBefore {
        let after = (try? SimulatorCleanup.list(options.simulatorSet)) ?? []
        if let (credited, uncredited) = try? simulators.update({
            $0.end(simulatorRun, before: simulatorsBefore, after: after, exitCode: process.terminationStatus,
                   now: Date(), alive: SimulatorLedger.alive)
        }) {
            if !credited.isEmpty {
                FileHandle.standardError.write(Data("maclounge-job: simulators made by this job: \(credited.count)\(process.terminationStatus == 0 ? "" : ", kept as failure evidence")\n".utf8))
            }
            if !uncredited.isEmpty {
                FileHandle.standardError.write(Data("maclounge-job: \(uncredited.count) simulators appeared without this job's tag; not credited\n".utf8))
            }
        }
    }
    FileHandle.standardError.write(Data(
        "maclounge-job: started \(gigabytes(free)), lowest \(gigabytes(lowest)), ended \(gigabytes(end)), peak \(gigabytes(free - min(lowest, free)))\n".utf8))
    exit(process.terminationStatus)
default:
    fail("usage: maclounge-job check|run|list ...")
}
