import CoreGraphics
import Foundation

/// Where a visit for a file may touch that file: only its own selected row in Finder, and only while that row
/// stays where it was. A Finder window without a readable row is not a target, so a visit never touches the
/// middle of a window as if it had found the file there.
public struct FinderPointing: Equatable, Sendable {
    /// The selected row or icon showing the file's name, in AppKit screen coordinates.
    public let row: CGRect
    /// The x position the paw touches: the right end of the row, or the window's right edge when it is nearer.
    public let edge: CGFloat
    /// How far the row may shift and still count as the same place, in points.
    public static let tolerance: CGFloat = 3

    /// Maximum age of a row when first drawn.
    public static let recheckInterval: TimeInterval = 0.4

    /// Count time spent fetching the frame and returning to the main actor
    /// against the selection's lifetime, even when the row hasn't moved.
    public let recheckAt: ContinuousClock.Instant
    /// Start the next selection query early enough for both Finder and Accessibility
    /// to answer. The old row still expires at its original deadline.
    public var startLookupAt: ContinuousClock.Instant { recheckAt - .seconds(Self.recheckInterval / 2) }
    public var expiresAt: ContinuousClock.Instant { recheckAt + .seconds(Self.recheckInterval) }

    /// A shortcut is a different Finder row, even if it resolves to this file.
    public static func matchesFile(_ item: URL, expected: URL) -> Bool {
        guard item.isFileURL, expected.isFileURL,
              item.lastPathComponent == expected.lastPathComponent,
              let identity = FileIdentity(item), FileIdentity(expected) == identity else { return false }
        return item.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path ==
            expected.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
    }

    public static func selectionIsCurrent(original: CGRect, current: CGRect?, isSelected: Bool,
                                          selectionCount: Int, elapsed: TimeInterval) -> Bool {
        selectionCount == 1 && isSelected && original == current && (0..<recheckInterval).contains(elapsed)
    }

    public init?(selectedRow: CGRect?, window: CGRect?, readAt: ContinuousClock.Instant = .now) {
        guard let row = selectedRow, row.width > 0, row.height > 0 else { return nil }
        if let window, !window.intersects(row) { return nil }
        self.row = row
        recheckAt = readAt + .seconds(Self.recheckInterval)
        edge = window.map { min($0.maxX, row.maxX) } ?? row.maxX
    }

    /// Just outside the row's right end, at the row's middle.
    public var touch: CGPoint { CGPoint(x: edge + 4, y: row.midY) }

    /// Whether the row found now is the one the visit points at. False when the selection is gone or changed,
    /// the window closed, or the row moved.
    public func stillPoints(at current: FinderPointing?) -> Bool {
        guard let current else { return false }
        return abs(current.row.midY - row.midY) <= Self.tolerance && abs(current.edge - edge) <= Self.tolerance
    }

    /// The panel frame that puts `paw` (from the panel's top-left corner) on `touch`, or nil when it would not
    /// fit inside `area`: the panel is never pushed inside the window or away from the file.
    public func panelFrame(size: CGSize, paw: CGPoint, in area: CGRect) -> CGRect? {
        let frame = CGRect(x: touch.x - paw.x, y: touch.y + paw.y - size.height, width: size.width, height: size.height)
        return area.contains(frame) ? frame : nil
    }
}
