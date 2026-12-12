import AppKit
import SwiftUI

@MainActor
public final class DiskSpaceWindow: NSObject, NSWindowDelegate {
    private static var current: DiskSpaceWindow?
    private let model = Inspector()
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1120, height: 708),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered, defer: false
    )

    private override init() {
        super.init()
        window.title = "MacLounge · Disk Space"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(model: model))
        window.contentMinSize = NSSize(width: 940, height: 600)
        window.setContentSize(NSSize(width: 1120, height: 708))
        window.delegate = self
        window.center()
    }

    public static func show() {
        let inspector = current ?? DiskSpaceWindow()
        current = inspector
        NSApp.activate()
        inspector.window.makeKeyAndOrderFront(nil)
    }

    public static func cancelInspection() {
        current?.model.cancel()
    }

    public static var canQuit: Bool { current?.model.moving != true }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        !model.moving
    }

    public func windowWillClose(_ notification: Notification) {
        model.cancel()
        Self.current = nil
    }
}
