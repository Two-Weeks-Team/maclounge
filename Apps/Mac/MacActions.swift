import AppKit
import CoreGraphics
import ImageIO
import MacLoungeKit
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
struct MacActions {
    private static let folderKey = "favoriteFolder"
    private let defaults = UserDefaults.standard

    var folder: URL {
        if let saved = defaults.url(forKey: Self.folderKey) {
            return saved
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        defaults.set(url, forKey: Self.folderKey)
        return url
    }

    func useDownloads() -> URL {
        defaults.removeObject(forKey: Self.folderKey)
        return folder
    }

    func execute(_ action: MacAction) async -> ActionOutcome {
        switch action {
        case .openFolder:
            let url = folder
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                return .failed
            }
            return NSWorkspace.shared.open(url) ? .completed : .failed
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
        guard CGPreflightScreenCaptureAccess() else { return .screenRecordingDenied }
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
            return CGPreflightScreenCaptureAccess() ? .failed : .screenRecordingDenied
        }
    }
}
