import AppKit
import ApplicationServices
import CoreGraphics
import MacLoungeHost

/// Finds the row of the file Finder has selected, in AppKit screen coordinates.
enum FinderTarget {
    /// Reads the selected item named like `file` through the accessibility API when MacLounge may use it,
    /// without asking. Without that permission, or when no such row is visible, there is no target: the visit
    /// for the file is not drawn rather than touching the window somewhere else.
    ///
    /// Accessibility calls wait on Finder for up to half a second each, so this runs off the main thread;
    /// `screenHeight` is the main display's height, read on the main thread.
    nonisolated static func find(file: URL, screenHeight: CGFloat) -> FinderPointing? {
        guard AXIsProcessTrusted(),
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
              let item = selectedItem(named: file, of: finder.processIdentifier) else {
            return nil
        }
        return FinderPointing(selectedRow: appKitRect(item, screenHeight: screenHeight),
                              window: frontWindow(of: finder.processIdentifier, screenHeight: screenHeight))
    }

    /// Looks for the row without holding up the main thread.
    @MainActor static func locate(file: URL) async -> FinderPointing? {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return await Task.detached(priority: .userInitiated) { find(file: file, screenHeight: height) }.value
    }

    /// Window bounds come without Screen Recording permission. Window titles are not read.
    private static func frontWindow(of pid: pid_t, screenHeight: CGFloat) -> NSRect? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in windows where info[kCGWindowOwnerPID as String] as? pid_t == pid
            && info[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 120, rect.height > 80 else { continue }
            return appKitRect(rect, screenHeight: screenHeight)
        }
        return nil
    }

    /// The selected row or icon that shows the file's name inside the focused Finder window, in screen
    /// coordinates from the top. The sidebar and the parent columns of a column view also have selections,
    /// so a selection counts only when it is inside the window and carries the file's name.
    private static func selectedItem(named file: URL, of pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window: AXUIElement = value(app, kAXFocusedWindowAttribute), let bounds = frame(of: window) else {
            return nil
        }
        let names: Set<String> = [file.lastPathComponent, file.deletingPathExtension().lastPathComponent]
        var queue: [AXUIElement] = [window]
        var visited = 0
        while !queue.isEmpty, visited < 800 {
            let element = queue.removeFirst()
            visited += 1
            for attribute in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute] {
                guard let selected: [AXUIElement] = value(element, attribute) else { continue }
                for item in selected {
                    guard let rect = frame(of: item), bounds.contains(CGPoint(x: rect.midX, y: rect.midY)),
                          shows(names, in: item) else { continue }
                    return rect.intersection(bounds)
                }
            }
            if let children: [AXUIElement] = value(element, kAXChildrenAttribute) { queue.append(contentsOf: children) }
        }
        return nil
    }

    /// Whether the element or one of its first few descendants shows one of the names.
    private static func shows(_ names: Set<String>, in element: AXUIElement, depth: Int = 0) -> Bool {
        for attribute in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
            if let text: String = value(element, attribute), names.contains(text) { return true }
        }
        guard depth < 3, let children: [AXUIElement] = value(element, kAXChildrenAttribute) else { return false }
        return children.prefix(12).contains { shows(names, in: $0, depth: depth + 1) }
    }

    private static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result as? T
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position: AXValue = value(element, kAXPositionAttribute),
              let size: AXValue = value(element, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(size, .cgSize, &extent),
              extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// Quartz window and accessibility coordinates start at the top of the main display; AppKit's at the bottom.
    private static func appKitRect(_ rect: CGRect, screenHeight height: CGFloat) -> NSRect {
        NSRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}
