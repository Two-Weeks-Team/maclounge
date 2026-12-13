import AppKit
import Combine
import CoreGraphics
import MacLoungeHost
import MacLoungeKit

/// Draws a cat visit near the lower-right corner of the menu-bar display without taking focus.
/// Right after Finder confirms a file, the visit instead appears beside that file and points at it.
@MainActor
final class VisitOverlay {
    /// The visit is on screen. Only after this does the Mac count it as shown.
    var onShown: ((UUID) -> Void)?
    var agentPhase: () -> AgentUpdate.Phase = { .ready }
    /// The visit could not be drawn. Nothing is on screen for it.
    var onFailed: ((UUID) -> Void)?
    /// A visit that was drawn has finished or the user dismissed it.
    var onEnded: ((UUID) -> Void)?
    /// A visit for a file was taken back before it showed, because the file's row was gone or had moved.
    var onSkipped: ((UUID) -> Void)?
    var prefersReducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private(set) var panel: NSPanel?
    /// Where the last visit appeared: beside the selected item or in the corner.
    private(set) var placement = "corner"
    private var visit: UUID?
    private var animation: Task<Void, Never>?
    private var checking: Task<Void, Never>?
    private var activation: AnyCancellable?
    private var expiry: Task<Void, Never>?
    private var reportedShown: UUID?
    /// The outstretched paw on reach-3, measured from the upper left.
    private let paw = NSPoint(x: 0.13, y: 0.94)
    private lazy var frames = (0..<4).compactMap { LoungeImages.image("reach-\($0)") }
    private static let margin: CGFloat = 6

    /// A compact visit beside the selected row leaves Finder's controls readable.
    private func panelSize(forFile: Bool) -> NSSize {
        let width: CGFloat = forFile ? 35 : 190
        let height = width * 320 / 400 + Self.margin * 2
        // Measure the paw in the same whole-point bounds that the file panel will use.
        return NSSize(width: width + Self.margin * 2, height: forFile ? height.rounded() : height)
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

    /// Draws the visit beside `target`, or in the corner when there is none. A visit beside a file asks
    /// `recheck` for the file's row again while the cat is on screen beside it; when the row is gone or has moved,
    /// the visit is withdrawn instead of pointing at the place where the file was.
    func show(_ id: UUID, interactive: Bool = false, at target: FinderPointing? = nil,
              recheck: (@MainActor @Sendable () async -> FinderPointing?)? = nil) {
        dismiss(nil)
        guard frames.count == 4, let screen = NSScreen.screens.first else {
            onFailed?(id)
            return
        }
        let size = panelSize(forFile: target != nil)
        let area = screen.visibleFrame
        var frame = NSRect(x: area.maxX - size.width - 28, y: area.minY + 20, width: size.width, height: size.height)
        placement = "corner"
        if let target {
            // A visit for a file only appears where its paw meets that file from outside.
            guard FinderTarget.frontmostPID != nil, ContinuousClock.now < target.recheckAt,
                  let beside = Self.frame(size: size, pointingAt: target, paw: pawPoint(in: size)) else {
                onFailed?(id)
                return
            }
            // Stop pointing on app switches, without waiting for the next Finder query.
            activation = NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didActivateApplicationNotification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    if FinderTarget.frontmostPID == nil { self?.withdraw(id) }
                }
            frame = beside
            placement = "selectedItem"
        }
        if interactive && target == nil { frame.origin.y = area.minY + 2 }
        let panel = VisitPanel(contentRect: frame)
        let bounds = NSRect(origin: .zero, size: size)
        let view = interactive && target == nil
            ? DesktopCatView(frame: bounds, margin: Self.margin, paw: paw)
            : VisitCatView(frame: bounds, margin: Self.margin, paw: paw)
        view.image = frames[0]
        view.onPress = { [weak self] in self?.finish(id) }
        panel.contentView = view
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        self.panel = panel
        visit = id

        let reduceMotion = prefersReducedMotion()
        if let desktop = view as? DesktopCatView {
            activation = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.finish(id) }
            desktop.begin(reduced: reduceMotion)
            desktop.tick(agent: agentPhase())
            panel.alphaValue = reduceMotion ? 1 : 0.1
            reportIfShown(id, panel: panel)
            animation = Task { [weak self] in
                let start = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    if panel.alphaValue < 1 {
                        panel.alphaValue = min(1, 0.1 + 4 * (ProcessInfo.processInfo.systemUptime - start))
                    }
                    desktop.tick(agent: self?.agentPhase() ?? .ready)
                    try? await Task.sleep(for: .milliseconds(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 180 : 16))
                }
            }
            return
        }
        // The row is checked for as long as the cat is on screen beside it, so a closed window or a changed
        // selection sends the cat home at once, also after the paw has touched it.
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
                // The cat fades in, plays the pointing clip once at its own frame rate, rests, and fades out.
                let cue: [(until: Double, frame: Int)] = [
                    (0.82, 0), (1.08, 1), (1.33, 2), (2.25, 3), (2.49, 2), (2.72, 1)
                ]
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
        // Finder is asked beside the animation, off the main thread, one question at a time.
        if let target, let recheck {
            armExpiry(for: id, at: target.expiresAt)
            checking = Task { [weak self] in
                var last = target
                while !Task.isCancelled {
                    try? await Task.sleep(until: last.startLookupAt, tolerance: .zero, clock: .continuous)
                    guard !Task.isCancelled, ContinuousClock.now < last.expiresAt else { return }
                    let current = await recheck()
                    guard !Task.isCancelled, let self, self.visit == id else { return }
                    guard let current, ContinuousClock.now < last.expiresAt,
                          current.recheckAt > last.recheckAt, target.stillPoints(at: current) else {
                        self.withdraw(id)
                        return
                    }
                    last = current
                    self.armExpiry(for: id, at: current.expiresAt)
                }
            }
        }
    }

    // A stalled lookup must not keep the paw on an unconfirmed row, even in a still pose.
    private func armExpiry(for id: UUID, at deadline: ContinuousClock.Instant) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(until: deadline, tolerance: .zero, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.withdraw(id)
        }
    }

    /// Where the forepaw touches, from the panel's top-left corner, as `VisitCatView` draws the reaching pose.
    private func pawPoint(in size: NSSize) -> NSPoint {
        VisitCatView.pawPoint(in: NSRect(origin: .zero, size: size), margin: Self.margin,
                              image: frames.first?.size ?? size, paw: paw)
    }

    /// Whether a visit for this file can appear with its paw on the file's edge.
    func canPoint(at target: FinderPointing) -> Bool {
        guard frames.count == 4 else { return false }
        let panelSize = panelSize(forFile: true)
        return Self.frame(size: panelSize, pointingAt: target, paw: pawPoint(in: panelSize)) != nil
    }

    /// Puts the panel so the paw touches the row's right edge from outside, where the cat covers neither the
    /// file name nor the window's buttons. Nil when the screen has no room there.
    static func frame(size: NSSize, pointingAt target: FinderPointing, paw: NSPoint,
                      screens: [NSScreen] = NSScreen.screens) -> NSRect? {
        let screen = screens.first { $0.frame.contains(NSPoint(x: target.row.midX, y: target.row.midY)) }
        guard let area = screen?.visibleFrame,
              var frame = target.panelFrame(size: size, paw: paw, in: area) else { return nil }
        // AppKit expands fractional edges independently, which can resize the drawing.
        frame.origin = NSPoint(x: frame.minX.rounded(), y: frame.minY.rounded())
        return area.contains(frame) ? frame : nil
    }

    /// Removes the visit without reporting it, because the caller already ended it.
    func dismiss(_ id: UUID?) {
        guard id == nil || id == visit else { return }
        animation?.cancel()
        animation = nil
        checking?.cancel()
        checking = nil
        expiry?.cancel()
        expiry = nil
        activation = nil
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

    /// Takes back a visit whose file row is gone or moved. A visit already on screen ends as a finished one,
    /// so the cat comes home; one not yet reported never counted as shown.
    func withdraw(_ id: UUID) {
        guard visit == id else { return }
        if reportedShown == id {
            finish(id)
        } else {
            dismiss(id)
            onSkipped?(id)
        }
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

class VisitCatView: NSView {
    var onPress: (() -> Void)?
    private let margin: CGFloat
    /// The paw's tip as a fraction of a frame, from its top-left corner.
    private let paw: NSPoint
    var image: NSImage? { didSet { needsDisplay = true } }
    var touching = false {
        didSet { if touching != oldValue { needsDisplay = true } }
    }

    init(frame: NSRect, margin: CGFloat, paw: NSPoint) {
        self.margin = margin
        self.paw = paw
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

    /// Where the picture is drawn in `bounds`: as large as fits, against the lower right.
    static func imageRect(in bounds: NSRect, margin: CGFloat, image: NSSize) -> NSRect {
        let inset = bounds.insetBy(dx: margin, dy: margin)
        let scale = min(inset.width / image.width, inset.height / image.height)
        let size = NSSize(width: image.width * scale, height: image.height * scale)
        return NSRect(x: inset.maxX - size.width, y: inset.maxY - size.height, width: size.width, height: size.height)
    }

    /// Where the paw's tip is in `bounds`, from the top-left corner.
    static func pawPoint(in bounds: NSRect, margin: CGFloat, image: NSSize, paw: NSPoint) -> NSPoint {
        let rect = imageRect(in: bounds, margin: margin, image: image)
        return NSPoint(x: rect.minX + rect.width * paw.x, y: rect.minY + rect.height * paw.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        let rect = Self.imageRect(in: bounds, margin: margin, image: image.size)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.36)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1.5)
        shadow.set()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        if touching {
            // A small ring where the forepaw meets the screen.
            let tip = NSPoint(x: rect.minX + rect.width * paw.x, y: rect.minY + rect.height * paw.y)
            let ring = NSBezierPath(ovalIn: NSRect(x: tip.x - 4, y: tip.y - 4, width: 8, height: 8))
            ring.lineWidth = 1.5
            NSColor(calibratedRed: 0.79, green: 0.94, blue: 0.82, alpha: 0.9).setStroke()
            ring.stroke()
        }
    }
}
