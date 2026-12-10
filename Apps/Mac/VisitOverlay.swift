import AppKit
import CoreGraphics

/// Draws a cat visit near the lower-right corner of the menu-bar display without taking focus.
/// Right after Finder confirms a file, the visit instead appears beside that file and points at it.
@MainActor
final class VisitOverlay {
    /// The visit is on screen. Only after this does the Mac count it as shown.
    var onShown: ((UUID) -> Void)?
    /// The visit could not be drawn. Nothing is on screen for it.
    var onFailed: ((UUID) -> Void)?
    /// A visit that was drawn has finished or the user dismissed it.
    var onEnded: ((UUID) -> Void)?
    var prefersReducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private(set) var panel: NSPanel?
    /// Where the last visit appeared: beside the selected item, beside the Finder window, or in the corner.
    private(set) var placement = "corner"
    private var visit: UUID?
    private var animation: Task<Void, Never>?
    private var reportedShown: UUID?
    private let bundle: Bundle
    private lazy var frames: [NSImage] = (0..<4).compactMap { index in
        bundle.url(forResource: "reach-\(index)", withExtension: "webp").flatMap(NSImage.init(contentsOf:))
    }

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    /// A visit waits for a later invitation while the display sleeps, the session is locked,
    /// or another app fills the menu-bar display in full screen or a presentation.
    static func canShowVisit() -> Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return false }
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           session["CGSSessionScreenIsLocked"] as? Bool == true { return false }
        guard let screen = NSScreen.screens.first else { return false }
        return !hasFullScreenWindow(size: screen.frame.size)
    }

    private static func hasFullScreenWindow(size: CGSize) -> Bool {
        // Window bounds are available without Screen Recording permission. Names are not read.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        return windows.contains { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowOwnerPID as String] as? pid_t != own,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
            return rect.origin == .zero && rect.size == size
        }
    }

    /// Draws the visit beside `target`, or in the corner when there is none.
    func show(_ id: UUID, at target: FinderTarget? = nil) {
        dismiss(nil)
        guard frames.count == 4, let screen = NSScreen.screens.first else {
            onFailed?(id)
            return
        }
        let size = NSSize(width: 190, height: 167)
        let area = screen.visibleFrame
        var frame = NSRect(x: area.maxX - size.width - 28, y: area.minY + 20, width: size.width, height: size.height)
        placement = "corner"
        if let target {
            frame = Self.frame(size: size, pointingAt: target, paw: pawPoint(in: size))
            placement = target.source.rawValue
        }
        let panel = VisitPanel(contentRect: frame)
        let view = VisitCatView(frame: NSRect(origin: .zero, size: size))
        view.image = frames[0]
        view.onPress = { [weak self] in self?.finish(id) }
        panel.contentView = view
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        self.panel = panel
        visit = id

        let reduceMotion = prefersReducedMotion()
        animation = Task { [weak self, frames] in
            let start = ContinuousClock.now
            func elapsed() -> Double {
                let duration = ContinuousClock.now - start
                return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
            }
            if reduceMotion {
                // The same visit as a still pose: the paw already touches, then the cat leaves.
                view.image = frames[3]
                view.touching = true
                panel.alphaValue = 1
                self?.reportIfShown(id, panel: panel)
                try? await Task.sleep(for: .seconds(3.5))
            } else {
                // Timing follows the approved paw-point reference.
                let cue: [(until: Double, frame: Int)] = [(0.82, 0), (1.08, 1), (1.33, 2), (2.25, 3), (2.49, 2), (2.72, 1), (4.3, 0)]
                while !Task.isCancelled {
                    let time = elapsed()
                    if time >= 4.7 { break }
                    panel.alphaValue = min(1, time / 0.3, max(0, (4.7 - time) / 0.4))
                    self?.reportIfShown(id, panel: panel)
                    let index = cue.first { time < $0.until }?.frame ?? 0
                    if view.image !== frames[index] { view.image = frames[index] }
                    view.touching = index == 3
                    try? await Task.sleep(for: .milliseconds(33))
                }
            }
            guard !Task.isCancelled else { return }
            self?.finish(id)
        }
    }

    /// Where the forepaw touches, from the panel's top-left corner, as `VisitCatView` draws the reaching pose.
    private func pawPoint(in size: NSSize) -> NSPoint {
        let image = frames[3].size
        let inset = NSRect(origin: .zero, size: size).insetBy(dx: 6, dy: 6)
        let scale = min(inset.width / image.width, inset.height / image.height)
        let drawn = NSSize(width: image.width * scale, height: image.height * scale)
        return NSPoint(x: inset.maxX - drawn.width + drawn.width * 0.12, y: inset.maxY - drawn.height + drawn.height * 0.93)
    }

    /// Puts the panel so the paw touches the target's right edge from outside, where the cat does not cover
    /// the file name or the window. Without room on the right the paw rests just inside the edge.
    static func frame(size: NSSize, pointingAt target: FinderTarget, paw: NSPoint) -> NSRect {
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: target.rect.midX, y: target.rect.midY)) }
            ?? NSScreen.screens.first
        let area = screen?.visibleFrame ?? target.rect
        let touchY = target.rect.midY
        var touchX = target.edge + 4
        if touchX - paw.x + size.width > area.maxX { touchX = target.edge - 12 }
        var frame = NSRect(x: touchX - paw.x, y: touchY + paw.y - size.height, width: size.width, height: size.height)
        frame.origin.x = min(max(frame.minX, area.minX), area.maxX - size.width)
        frame.origin.y = min(max(frame.minY, area.minY), area.maxY - size.height)
        return frame
    }

    /// Removes the visit without reporting it, because the caller already ended it.
    func dismiss(_ id: UUID?) {
        guard id == nil || id == visit else { return }
        animation?.cancel()
        animation = nil
        panel?.orderOut(nil)
        panel = nil
        visit = nil
    }

    /// Reports the visit once, when its panel is on screen with some opacity.
    private func reportIfShown(_ id: UUID, panel: NSPanel) {
        guard reportedShown != id, visit == id, panel.isVisible, panel.alphaValue > 0 else { return }
        reportedShown = id
        onShown?(id)
    }

    private func finish(_ id: UUID) {
        guard visit == id else { return }
        dismiss(id)
        onEnded?(id)
    }
}

final class VisitPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        // Without fullScreenAuxiliary the visit never covers another app's full-screen space.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class VisitCatView: NSView {
    var onPress: (() -> Void)?
    var image: NSImage? { didSet { needsDisplay = true } }
    var touching = false {
        didSet { if touching != oldValue { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("MacLounge cat visiting")
        setAccessibilityHelp("Sends the cat back to the iPhone.")
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        let inset = bounds.insetBy(dx: 6, dy: 6)
        let scale = min(inset.width / image.size.width, inset.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = NSRect(x: inset.maxX - size.width, y: inset.maxY - size.height, width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.42)
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.set()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        if touching {
            // A small ring where the forepaw meets the screen.
            let paw = NSPoint(x: rect.minX + rect.width * 0.12, y: rect.minY + rect.height * 0.93)
            let ring = NSBezierPath(ovalIn: NSRect(x: paw.x - 7, y: paw.y - 7, width: 14, height: 14))
            ring.lineWidth = 2
            NSColor(calibratedRed: 0.79, green: 0.94, blue: 0.82, alpha: 0.9).setStroke()
            ring.stroke()
        }
    }
}
