import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class Inspector: ObservableObject {
    private static let runtimes = [
        "/Library/Frameworks/Python.framework/Versions/3.14/bin/python3",
        "/opt/homebrew/opt/python@3.14/bin/python3.14",
        "/opt/homebrew/bin/python3.14",
        "/usr/local/opt/python@3.14/bin/python3.14",
        "/usr/local/bin/python3.14"
    ]
    private let runtimePaths: [String]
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
        didSet { if oldValue != contentInspection && !fixture && !imported { report = nil; generation = UUID() } }
    }
    @Published var inspectDeveloper = false {
        didSet { if oldValue != inspectDeveloper && !fixture && !imported { report = nil; generation = UUID() } }
    }
    @Published var folder: URL?
    @Published var report: Report? {
        didSet { liveData = nil; localGroups = [] }
    }
    private(set) var liveData: Data?
    private var localGroups: [[String]] = []
    @Published var error: String?
    @Published var running = false
    @Published var finished: Date?
    private var process: Process?
    private var request = UUID()
    @Published var fixture = false
    @Published var imported = false
    @Published var generation = UUID()

    init(runtimePaths: [String]? = nil, preferences: UserDefaults = .standard) {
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
        guard !running, let folder else { return }
        report = nil; error = nil; finished = nil; generation = UUID()
        guard let root = engine, FileManager.default.fileExists(atPath: root.appendingPathComponent("report.py").path) else {
            error = t("검사 엔진이 누락되었습니다. MacLounge를 다시 설치하세요.", "Missing inspection engine. Reinstall MacLounge.")
            return
        }
        guard let python = runtimePaths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            error = t("실시간 검사에는 Python 3.14가 필요합니다. python.org 또는 Homebrew로 설치하고 다시 시도하세요.",
                      "Install Python 3.14 from python.org or Homebrew, then try again.")
            return
        }
        let token = UUID(); request = token
        let task = Process(); let output = Pipe()
        task.executableURL = URL(fileURLWithPath: python)
        // Only the packaged engine can supply imports. The inspected directory is data.
        let bootstrap = "import sys; sys.path.insert(0, sys.argv.pop(1)); import report; report.main(live_window=True)"
        task.arguments = ["-I", "-S", "-B", "-c", bootstrap, root.path, folder.path]
        task.arguments?.append(contentsOf: contentInspection.arguments)
        if folder.path == "/System/Volumes/Data" {
            task.arguments?.append("--skip-private")
        } else if inspectDeveloper {
            task.arguments?.append("--developer")
        }
        task.currentDirectoryURL = root
        task.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        task.standardOutput = output; task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { self.error = error.localizedDescription; return }
        process = task; running = true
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
                    case 22: self.error = self.t("압축 모듈을 포함한 Python 3.14를 설치하세요.", "Install Python 3.14 with compression support.")
                    case 23: self.error = self.t("폴더를 읽을 수 없습니다. 접근 권한을 확인하세요.", "Cannot read this folder. Check access permissions.")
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
