import AppKit
import CoreGraphics
import ImageIO
import MacLoungeKit
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
public struct MacActions {
    private static let folderKey = "favoriteFolder"
    private let defaults: UserDefaults
    private let openURL: @Sendable (URL) async throws -> Void
    private let screenRecordingAllowed: () -> Bool

    public init() {
        self.init(defaults: .standard, openURL: { url in
            _ = try await NSWorkspace.shared.open(url, configuration: .init())
        }, screenRecordingAllowed: CGPreflightScreenCaptureAccess)
    }

    init(defaults: UserDefaults, openURL: @escaping @Sendable (URL) async throws -> Void,
         screenRecordingAllowed: @escaping () -> Bool) {
        self.defaults = defaults
        self.openURL = openURL
        self.screenRecordingAllowed = screenRecordingAllowed
    }

    public var folder: URL {
        if let saved = defaults.url(forKey: Self.folderKey) {
            return saved
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    public func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose a Favorite Folder"
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        defaults.set(url, forKey: Self.folderKey)
        return url
    }

    public func useDownloads() -> URL {
        defaults.removeObject(forKey: Self.folderKey)
        return folder
    }

    public func execute(_ action: MacAction) async -> ActionOutcome {
        switch action {
        case .openFolder:
            let url = folder
            // Launch Services and filesystem checks can wait for macOS permission UI.
            // Keep the USB session and the settings window responsive during that wait.
            return await Task.detached(priority: .userInitiated) { [openURL] in
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    return ActionOutcome.failed
                }
                do {
                    try await openURL(url)
                    return .completed
                } catch {
                    return .failed
                }
            }.value
        case .showWindows:
            guard let missionControl = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.exposelauncher") else {
                return .failed
            }
            do {
                _ = try await NSWorkspace.shared.openApplication(at: missionControl, configuration: .init())
                return .completed
            } catch {
                return .failed
            }
        case .captureScreen:
            return await captureScreen()
        }
    }

    private func captureScreen() async -> ActionOutcome {
        guard screenRecordingAllowed() else { return .screenRecordingDenied }
        do {
            let desktop = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = desktop.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                return .failed
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.width = CGDisplayPixelsWide(display.displayID)
            config.height = CGDisplayPixelsHigh(display.displayID)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

            let pictures = try FileManager.default.url(for: .picturesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let directory = pictures.appendingPathComponent("MacLounge", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let stamp = Date.now.formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
            let url = directory.appendingPathComponent("MacLounge-\(stamp)-\(UUID().uuidString.prefix(8)).png")
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
                return .failed
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return .failed }
            try (data as Data).write(to: url, options: .atomic)
            return .completed
        } catch {
            return screenRecordingAllowed() ? .failed : .screenRecordingDenied
        }
    }
}
