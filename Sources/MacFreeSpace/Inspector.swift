import AppKit
import SwiftUI
import UniformTypeIdentifiers

// A compatibility probe executes the interpreter too. Resolve Homebrew and
// framework links before the probe, then use only the checked absolute path.
struct InspectionRuntime: Equatable, Sendable {
    let path: String
    private let device: dev_t
    private let inode: ino_t
    private let seconds: Int
    private let nanoseconds: Int

    static func managed(owner: uid_t, group: gid_t, mode: mode_t) -> Bool {
        // Homebrew uses group admin (80) for its shared Cellar. Group wheel is 0.
        (owner == 0 || owner == getuid()) && mode & 0o002 == 0 &&
            (mode & 0o020 == 0 || group == 0 || group == 80)
    }

    private static func noExtraGrants(_ path: String) -> Bool {
        guard let acl = acl_get_file(path, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        return acl_valid(acl) == 0 && acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) != 0
    }

    init?(_ candidate: String) {
        guard candidate.hasPrefix("/"), let buffer = realpath(candidate, nil) else { return nil }
        defer { free(buffer) }
        let resolved = String(cString: buffer)
        let prefixes = ["/opt/homebrew/Cellar/python@3.14/", "/usr/local/Cellar/python@3.14/",
                        "/Library/Frameworks/Python.framework/Versions/3.14/"]
        guard prefixes.contains(where: { resolved.hasPrefix($0) }),
              resolved.hasSuffix("/bin/python3.14") else { return nil }
        var cursor = "/"
        var info = stat()
        for entry in resolved.split(separator: "/") {
            cursor = (cursor as NSString).appendingPathComponent(String(entry))
            let executable = cursor == resolved
            guard lstat(cursor, &info) == 0,
                  info.st_mode & S_IFMT == (executable ? S_IFREG : S_IFDIR),
                  Self.managed(owner: info.st_uid, group: info.st_gid, mode: info.st_mode),
                  Self.noExtraGrants(cursor) else { return nil }
        }
        guard info.st_mode & 0o6000 == 0, access(resolved, X_OK) == 0 else { return nil }
        path = resolved
        device = info.st_dev
        inode = info.st_ino
        seconds = info.st_ctimespec.tv_sec
        nanoseconds = info.st_ctimespec.tv_nsec
    }
}

@MainActor
final class Inspector: ObservableObject {
    static let runtimes = [
        "/Library/Frameworks/Python.framework/Versions/3.14/bin/python3",
        "/opt/homebrew/opt/python@3.14/bin/python3.14",
        "/opt/homebrew/bin/python3.14",
        "/usr/local/opt/python@3.14/bin/python3.14",
        "/usr/local/bin/python3.14"
    ]
    private let runtimePaths: [String]
    enum RuntimeSupport: Sendable { case supported, missingCompression, unusable }
    private let probe: @Sendable (InspectionRuntime, Bool) -> RuntimeSupport
    private let preferences: UserDefaults
    let engine: URL? = {
        // The synthesized accessor traps on a missing bundle. In an installed
        // app, accept only the target bundled with that app.
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.url(forResource: "MacLounge_MacFreeSpace", withExtension: "bundle")
                .flatMap(Bundle.init(url:))?.url(forResource: "Engine", withExtension: nil)
        }
        return Bundle.module.url(forResource: "Engine", withExtension: nil)
    }()
    var moving = false
    @Published var korean: Bool {
        didSet { preferences.set(korean, forKey: "diskSpaceKorean") }
    }
    @Published var developer = false
    @Published var contentInspection = ContentInspection.off {
        didSet {
            if oldValue != contentInspection && !fixture && !imported {
                report = nil; generation = UUID()
                if case .missingCompression = failure, !requiresCompression { failure = nil }
            }
        }
    }
    private var requiresCompression: Bool { contentInspection == .logs || contentInspection == .documents }
    @Published var inspectDeveloper = false {
        didSet { if oldValue != inspectDeveloper && !fixture && !imported { report = nil; generation = UUID() } }
    }
    @Published var folder: URL? {
        didSet {
            selectedIdentity = nil
            guard let folder else { return }
            var info = stat()
            if lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
                selectedIdentity = "\(UInt32(bitPattern: info.st_dev)):\(info.st_ino)"
            }
        }
    }
    private var selectedIdentity: String?
    @Published var report: Report? {
        didSet { liveData = nil; localGroups = [] }
    }
    private(set) var liveData: Data?
    private var localGroups: [[String]] = []
    private enum Failure {
        case message(String), missingPython, unusablePython, missingCompression
    }
    @Published private var failure: Failure?
    var needsPythonSetup: Bool {
        switch failure {
        case .missingPython, .unusablePython, .missingCompression: return true
        case .message, nil: return false
        }
    }
    private(set) var error: String? {
        get {
            switch failure {
            case .missingPython:
                return t("실시간 검사에는 Python 3.14가 필요합니다.", "Live inspections need Python 3.14.")
            case .unusablePython:
                return t("이 Mac의 Python 3.14를 사용할 수 없습니다. 설치 버전과 권한을 확인하세요.",
                         "MacLounge can’t use this Python installation. Check the 3.14 version and permissions.")
            case .missingCompression:
                return t("압축 검증에는 압축 모듈이 포함된 Python 3.14가 필요합니다. 압축 없이 검사하려면 오른쪽에서 ‘공간 분석’을 선택하세요.",
                         "Archive checks need Python 3.14 with compression support. Choose Storage on the right to inspect without compression.")
            case .message(let message): return message
            case nil: return nil
            }
        }
        set { failure = newValue.map(Failure.message) }
    }
    @Published var running = false
    @Published private(set) var inspectedFiles = 0
    @Published var finished: Date?
    private var process: Process?
    private var request = UUID()
    @Published var fixture = false
    @Published var imported = false
    @Published var generation = UUID()

    init(runtimePaths: [String]? = nil, preferences: UserDefaults = .standard,
         probe: @escaping @Sendable (InspectionRuntime, Bool) -> RuntimeSupport = { checkRuntime($0, compression: $1) }) {
        self.probe = probe
        self.runtimePaths = runtimePaths ?? Self.runtimes
        self.preferences = preferences
        korean = preferences.bool(forKey: "diskSpaceKorean")
    }

    func copies(at index: Int) -> [URL]? {
        guard let folder, localGroups.indices.contains(index),
              let matches = report?.duplicates?.matches, matches.indices.contains(index),
              matches[index].copies == localGroups[index].count else { return nil }
        let names = localGroups[index]
        guard names.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("/") && !$0.contains("\0") })
        else { return nil }
        return names.map { folder.appendingPathComponent($0, isDirectory: false) }
    }

    private func receive(_ data: Data) throws {
        // The engine emits a single-line report and an optional, transient Finder index.
        let records = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        guard let aggregate = records.first else { throw CocoaError(.fileReadCorruptFile) }
        report = try Report.read(aggregate)
        liveData = Data(aggregate)
        if records.count > 1, let names = try? JSONDecoder().decode([[String]].self, from: records[1]) {
            localGroups = names
        }
        finished = Date()
    }

    func saveSnapshot() {
        guard let liveData else { return }
        guard liveData.count <= Report.snapshotLimit else {
            error = t("보고서가 8MB를 초과했습니다. 더 작은 폴더를 검사하세요.",
                      "This report exceeds 8 MB. Inspect a smaller folder to save a report.")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Disk Space.json"
        panel.message = t("파일 이름 없이 검사 범위 식별자와 집계 결과를 저장합니다.",
                          "Save the scope identifier and aggregate measurements without filenames.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try liveData.write(to: url, options: .atomic)
            error = nil
        } catch {
            self.error = t("보고서를 저장할 수 없습니다.", "Could not save the report.")
        }
    }

    func t(_ ko: String, _ en: String) -> String { korean ? ko : en }
    func showExample() {
        guard let url = engine?.appendingPathComponent("example.json"),
              let data = try? Data(contentsOf: url), let sample = try? Report.read(data) else {
            error = t("예시 보고서를 열 수 없습니다.", "Sample unavailable.")
            return
        }
        folder = nil; imported = false; fixture = true; error = nil; finished = nil
        report = sample; generation = UUID()
    }
    func cancelPendingImport() {
        if !running { request = UUID() }
    }
    func loadSnapshot() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let path = panel.url else { return }
        let token = UUID()
        request = token
        let original = generation
        DispatchQueue.global(qos: .userInitiated).async {
            let saved = try? Report.snapshot(at: path)
            DispatchQueue.main.async {
                guard self.request == token, self.generation == original else { return }
                guard let saved else {
                    self.error = self.t("8MB 이하의 검사 결과 JSON을 선택하세요.", "Choose a valid inspection report in JSON format up to 8 MB.")
                    return
                }
                self.folder = nil; self.imported = true; self.fixture = false
                self.finished = nil; self.report = saved; self.error = nil; self.generation = UUID()
            }
        }
    }
    func target(_ url: URL) {
        fixture = false; imported = false; folder = url
        report = nil; finished = nil; error = nil; generation = UUID()
        contentInspection = .off; inspectDeveloper = false
    }
    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK { if let url = panel.url { target(url) } }
    }
    func cancel() {
        guard running else { return }
        request = UUID()
        process?.terminate()
        process = nil
        running = false
        report = nil
        error = t("검사를 취소했습니다. 결과를 확정하지 않았습니다.", "Inspection cancelled. Results were not finalized.")
    }
    func scan() {
        guard !running, folder != nil else { return }
        inspectedFiles = 0
        report = nil; error = nil; finished = nil; generation = UUID()
        guard let root = engine, FileManager.default.fileExists(atPath: root.appendingPathComponent("report.py").path) else {
            error = t("검사 엔진이 누락되었습니다. MacLounge를 다시 설치하세요.", "Missing inspection engine. Reinstall MacLounge.")
            return
        }
        let candidates = runtimePaths.filter(FileManager.default.isExecutableFile(atPath:))
        guard !candidates.isEmpty else {
            failure = .missingPython
            return
        }
        let token = UUID(); request = token
        let compression = requiresCompression
        running = true
        DispatchQueue.global(qos: .userInitiated).async { [probe] in
            var missingCompression = false
            let runtime = candidates.compactMap(InspectionRuntime.init).first {
                switch probe($0, compression) {
                case .supported: return true
                case .missingCompression: missingCompression = true
                case .unusable: break
                }
                return false
            }
            DispatchQueue.main.async { [missingCompression] in
                guard self.request == token else { return }
                guard let runtime, InspectionRuntime(runtime.path) == runtime, let folder = self.folder else {
                    self.running = false
                    self.failure = runtime == nil && missingCompression ? .missingCompression : .unusablePython
                    return
                }
                self.run(python: runtime.path, root: root, folder: folder, token: token)
            }
        }
    }

    private nonisolated static func checkRuntime(_ runtime: InspectionRuntime, compression: Bool) -> RuntimeSupport {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: runtime.path)
        var code = "import sys; sys.version_info[:2] == (3, 14) or sys.exit(1); import ctypes, hashlib\n"
        if compression {
            code += """
            try:
                from compression import zstd
                zstd.compress(b'probe')
            except Exception:
                sys.exit(22)
            """
        }
        probe.arguments = ["-I", "-B", "-S", "-c", code]
        probe.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        probe.terminationHandler = { _ in finished.signal() }
        do { try probe.run() } catch { return .unusable }
        guard finished.wait(timeout: .now() + 4) == .success else {
            if probe.isRunning { probe.terminate() }
            return .unusable
        }
        guard probe.terminationReason == .exit else { return .unusable }
        if compression && probe.terminationStatus == 22 { return .missingCompression }
        return probe.terminationStatus == 0 ? .supported : .unusable
    }

    private func run(python: String, root: URL, folder: URL, token: UUID) {
        guard let selectedIdentity else {
            running = false
            error = t("폴더를 확인할 수 없습니다. 다시 선택하세요.", "Could not verify the folder. Select it again.")
            return
        }
        let task = Process(); let output = Pipe()
        task.executableURL = URL(fileURLWithPath: python)
        // Only the packaged engine can supply imports. The inspected directory is data.
        let bootstrap = "import sys; sys.path.insert(0, sys.argv.pop(1)); import report; report.main(live_window=True)"
        task.arguments = ["-I", "-S", "-B", "-c", bootstrap, root.path, folder.path,
                          "--selected-identity", selectedIdentity]
        task.arguments?.append(contentsOf: contentInspection.arguments)
        let progress = folder.path == "/System/Volumes/Data" ? Pipe() : nil
        if progress != nil {
            task.arguments?.append("--skip-private")
        } else if inspectDeveloper {
            task.arguments?.append("--developer")
        }
        task.currentDirectoryURL = root
        task.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        task.standardOutput = output
        if let progress { task.standardError = progress }
        else { task.standardError = FileHandle.nullDevice }
        do { try task.run() } catch { running = false; self.error = error.localizedDescription; return }
        process = task
        if let progress {
            // Only counts from this scan reach the UI. The JSON report stays on stdout.
            Task { [weak self] in
                do {
                    for try await line in progress.fileHandleForReading.bytes.lines {
                        guard let self, self.request == token, self.running else { return }
                        if line.hasPrefix("files:"), let count = Int(line.dropFirst(6)), count > self.inspectedFiles {
                            self.inspectedFiles = count
                        }
                    }
                } catch { /* The final report and exit status determine success. */ }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            DispatchQueue.main.async {
                guard self.request == token else { return }
                self.running = false; self.process = nil
                guard task.terminationReason == .exit, task.terminationStatus == 0 else {
                    switch task.terminationStatus {
                    case 20: self.error = self.t("압축 검증 한도 128MiB를 초과했습니다. 더 작은 폴더를 선택하세요.", "Compression verification exceeded 128 MiB. Select a smaller folder.")
                    case 21: self.error = self.t("검사 중 폴더가 바뀌었습니다. 다시 선택하세요.", "The folder changed during inspection. Select it again.")
                    case 22: self.failure = .missingCompression
                    case 25: self.error = self.t("검사 모듈을 불러올 수 없습니다. MacLounge를 다시 설치하세요.",
                                                 "Could not load an inspection module. Reinstall MacLounge.")
                    case 23: self.error = self.t("폴더를 읽을 수 없습니다. 접근 권한을 확인하세요.", "Cannot read this folder. Check access permissions.")
                    case 24: self.error = self.t("내용 검사 한도 25만 개를 초과했습니다. 더 작은 폴더를 선택하세요.", "Content inspection exceeded 250,000 files. Select a smaller folder.")
                    default: self.error = self.t("검사를 마치지 못했습니다. 내장 디스크에서 보호·동기화 경로 밖의 폴더를 선택하세요.", "Inspection stopped. Try a local folder outside protected or synced locations.")
                    }
                    return
                }
                do { try self.receive(data) }
                catch { self.error = self.t("보고서 형식이 잘못되었습니다.", "Invalid report format.") }
            }
        }
    }
}
