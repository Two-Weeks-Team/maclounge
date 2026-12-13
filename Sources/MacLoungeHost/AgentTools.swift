import AppKit
import ApplicationServices
import MacLoungeKit

public enum CatLocation: String, Sendable {
    case home = "at home on the iPhone"
    case mac = "visiting the Mac desktop"
    case travelling = "in transit between the iPhone and Mac"
    case unknown = "unconfirmed because no current location is available"

    public init(stage: PhoneVisit.Stage?, shown: Bool) {
        switch stage {
        case .home: self = .home
        case .away where shown: self = .mac
        case .leaving, .away, .recalling, .coming: self = .travelling
        case nil: self = .unknown
        }
    }
}

public struct AgentPlan: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case answer, left, right, maximize, minimize, appleScript
    }

    public let summary: String
    public let action: Action
    public let app: String
    public let script: String

    var valid: Bool {
        guard !summary.isEmpty, summary.utf8.count <= 4096, script.utf8.count <= 8192,
              !script.unicodeScalars.contains(where: { $0.properties.isBidiControl || $0.value == 0 }) else { return false }
        switch action {
        case .answer: return script.isEmpty && app.isEmpty
        case .appleScript: return !script.isEmpty && app.isEmpty
        default: return script.isEmpty && !app.isEmpty && app.count < 100
        }
    }
}

public enum AgentTools {
    enum Failure: String, LocalizedError {
        case missing = "Install Codex CLI and run codex login in Terminal."
        case codex = "Codex could not prepare a reply. Check codex login status, the CLI version and your connection."
        case invalid = "The proposed action was incomplete. Try a more specific request."
        case script = "AppleScript did not finish successfully. Check the target app and its permissions on the Mac."
        case automation = "In System Settings → Privacy & Security → Automation, allow MacLounge to control the requested app."
        case timeout = "Timed out. Check the Mac before trying again."
        case accessibility = "Allow MacLounge in System Settings → Privacy & Security → Accessibility, then try again."
        case window = "Open a standard window in the named app. Use its exact Mac app name and try again."
        case refused = "The app could not apply the window change. Check the window on your Mac."
        var errorDescription: String? { rawValue }
    }

    public static var cli: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                "/Applications/Codex.app/Contents/Resources/codex"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }.map { URL(fileURLWithPath: $0) }
    }

    private static let schema = #"{"type":"object","additionalProperties":false,"required":["summary","action","app","script"],"properties":{"summary":{"type":"string"},"action":{"type":"string","enum":["answer","left","right","maximize","minimize","appleScript"]},"app":{"type":"string"},"script":{"type":"string"}}}"#

    static func plan(_ request: String, location: CatLocation) async throws -> AgentPlan {
        guard let cli else { throw Failure.missing }
        let instructions = """
        You are the MacLounge cat. Your home is the lounge on the paired iPhone.
        You can walk, play with yarn, visit the Mac desktop and return home.
        Your location at the start of this request is \(location.rawValue).
        MacLounge handles travel via the iPhone menu “Invite to Your Mac”. Do not invent a trip.
        The Mac is your workplace. All tasks run there, even when you are home on the iPhone.
        Reply in the person's language. Do not use tools.
        Explain Mac questions directly with action answer. Never claim an action has run.
        For a window use left/right/maximize/minimize and app = exact running app name or bundle ID.
        Otherwise propose one short AppleScript for local review. Prefer app dictionaries, then
        System Events for UI scripting. Name the target explicitly, never assume the frontmost app.
        Check the requested effect and return a concise result in the person's language.
        Summarize all effects, including any data read. No shell, credentials, system permissions,
        destructive changes, purchases or external communication. If unsafe or unclear, use answer.
        Use empty strings for unused fields. Only appleScript may contain script, with app empty.
        """
        let data = try await process(cli, input: request, instructions: instructions)
        guard let plan = try? JSONDecoder().decode(AgentPlan.self, from: data), plan.valid else { throw Failure.invalid }
        return plan
    }

    static func execute(_ plan: AgentPlan) async throws -> String {
        guard plan.valid, plan.action != .answer else { throw Failure.invalid }
        if plan.action == .appleScript {
            let data = try await process(URL(fileURLWithPath: "/usr/bin/osascript"), input: plan.script)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return try await arrange(plan)
    }

    // Send text over stdin. It never becomes command-line options or a shell command.
    private static func process(_ executable: URL, input: String, instructions: String? = nil) async throws -> Data {
        let planning = instructions != nil
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let process = Process()
        process.currentDirectoryURL = dir
        process.executableURL = executable
        let result = dir.appendingPathComponent("result")
        let errors = dir.appendingPathComponent("errors")
        let source = dir.appendingPathComponent("input")
        try Data(input.utf8).write(to: source)
        try Data().write(to: errors)
        process.standardInput = try FileHandle(forReadingFrom: source)
        process.standardError = try FileHandle(forWritingTo: errors)
        if let instructions {
            var environment = ProcessInfo.processInfo.environment
            let path = environment["PATH"] ?? "/usr/bin:/bin"
            environment["PATH"] = "\(executable.deletingLastPathComponent().path):/opt/homebrew/bin:/usr/local/bin:\(path)"
            process.environment = environment
            let spec = dir.appendingPathComponent("schema.json")
            try Data(schema.utf8).write(to: spec)
            process.arguments = ["exec", "-c", "developer_instructions='''\(instructions)'''",
                                 "--ignore-user-config", "--disable", "shell_tool", "--disable", "apps",
                                 "--disable", "plugins", "--sandbox", "read-only", "--skip-git-repo-check",
                                 "--ephemeral", "--output-schema", spec.path, "-o", result.path, "-"]
            process.standardOutput = FileHandle.nullDevice
        } else {
            process.arguments = ["-"]
            try Data().write(to: result)
            process.standardOutput = try FileHandle(forWritingTo: result)
        }
        try Task.checkCancellation()
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now + .seconds(planning ? 100 : 30)
        while process.isRunning {
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard process.terminationStatus == 0 else {
            if planning { throw Failure.codex }
            let message = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
            if message.contains("-1743") { throw Failure.automation }
            if message.contains("-1719") || message.contains("assistive access") { throw Failure.accessibility }
            throw Failure.script
        }
        let file = try FileHandle(forReadingFrom: result)
        defer { try? file.close() }
        let data = try file.read(upToCount: 32769) ?? Data()
        if data.count > 32768 {
            guard !planning else { throw Failure.invalid }
            return data.prefix(32768) + Data("\n… Output truncated.".utf8)
        }
        return data
    }

    @MainActor
    private static func arrange(_ plan: AgentPlan) throws -> String {
        guard AXIsProcessTrusted() else { throw Failure.accessibility }
        let matches = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && ($0.bundleIdentifier == plan.app ||
                $0.localizedName?.caseInsensitiveCompare(plan.app) == .orderedSame)
        }
        guard matches.count == 1, let app = matches.first, let screen = NSScreen.screens.first else { throw Failure.window }
        let target = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(target, 1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, kAXMainWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { throw Failure.window }
        let window = value as! AXUIElement
        func set(_ attribute: String, _ value: CFTypeRef) throws {
            guard AXUIElementSetAttributeValue(window, attribute as CFString, value) == .success else { throw Failure.refused }
        }
        if plan.action == .minimize {
            try set(kAXMinimizedAttribute, kCFBooleanTrue)
        } else {
            var rect = screen.visibleFrame
            if plan.action != .maximize { rect.size.width = floor(rect.width / 2) }
            if plan.action == .right { rect.origin.x = screen.visibleFrame.maxX - rect.width }
            var origin = CGPoint(x: rect.minX, y: screen.frame.maxY - rect.maxY)
            var size = rect.size
            guard let position = AXValueCreate(.cgPoint, &origin), let dimensions = AXValueCreate(.cgSize, &size)
            else { throw Failure.window }
            try set(kAXSizeAttribute, dimensions)
            try set(kAXPositionAttribute, position)
            // AppKit can clamp the first resize to the space below the old origin.
            try set(kAXSizeAttribute, dimensions)
            var actualPosition: CFTypeRef?
            var actualSize: CFTypeRef?
            var point = CGPoint.zero
            var extent = CGSize.zero
            guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &actualPosition) == .success,
                  AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &actualSize) == .success,
                  let actualPosition, let actualSize, CFGetTypeID(actualPosition) == AXValueGetTypeID(),
                  CFGetTypeID(actualSize) == AXValueGetTypeID(),
                  AXValueGetValue(actualPosition as! AXValue, .cgPoint, &point),
                  AXValueGetValue(actualSize as! AXValue, .cgSize, &extent),
                  abs(point.x - origin.x) <= 1, abs(point.y - origin.y) <= 1,
                  abs(extent.width - size.width) <= 1, abs(extent.height - size.height) <= 1
            else { throw Failure.refused }
        }
        return "\(app.localizedName ?? plan.app) · \(plan.action.rawValue)"
    }
}
