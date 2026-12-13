import CoreGraphics
import XCTest
@testable import MacLoungeHost

final class FinderPointingTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
    private let window = CGRect(x: 200, y: 200, width: 800, height: 500)
    private let row = CGRect(x: 420, y: 600, width: 300, height: 22)
    private let panel = CGSize(width: 47, height: 50.9)
    private let paw = CGPoint(x: 7.6, y: 31.6)

    func testDelayedFrameReadDoesNotRenewTheSelection() throws {
        let read = ContinuousClock.now
        let delivered = read + .milliseconds(230)
        let target = try XCTUnwrap(FinderPointing(selectedRow: row, window: window, readAt: read))
        XCTAssertEqual(delivered.duration(to: target.recheckAt), .milliseconds(170))
        XCTAssertEqual(delivered.duration(to: target.expiresAt), .milliseconds(570))
    }

    func testSlowFinderQueryCanFinishBeforeTheOriginalRowExpires() throws {
        let read = ContinuousClock.now
        let target = try XCTUnwrap(FinderPointing(selectedRow: row, window: window, readAt: read))
        let answer = target.startLookupAt + .milliseconds(465)
        XCTAssertGreaterThan(target.startLookupAt, read)
        XCTAssertLessThan(answer, target.expiresAt)
        XCTAssertEqual(read.duration(to: target.expiresAt), .milliseconds(800))
    }

    func testRowCanUseAnAlternateParentPathButNotALinkToTheFile() throws {
        let manager = FileManager.default
        let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Original")
        try Data([1]).write(to: file)
        let link = dir.appendingPathComponent("Shortcut")
        try manager.createSymbolicLink(at: link, withDestinationURL: file)
        let alias = dir.appendingPathComponent("Folder")
        try manager.createSymbolicLink(at: alias, withDestinationURL: dir)
        XCTAssertTrue(FinderPointing.matchesFile(alias.appendingPathComponent("Original"), expected: file))
        XCTAssertFalse(FinderPointing.matchesFile(link, expected: file))
        XCTAssertFalse(FinderPointing.matchesFile(file, expected: link))
        try manager.removeItem(at: link)
        try manager.linkItem(at: file, to: link)
        XCTAssertFalse(FinderPointing.matchesFile(link, expected: file))
    }

    func testRowMustStillBeSelectedAndStationaryAfterReadingItsURL() {
        func valid(_ frame: CGRect?, selected: Bool = true, count: Int = 1, delay: TimeInterval = 0.02) -> Bool {
            FinderPointing.selectionIsCurrent(original: row, current: frame, isSelected: selected,
                                              selectionCount: count, elapsed: delay)
        }
        XCTAssertTrue(valid(row))
        XCTAssertFalse(valid(row.offsetBy(dx: 0, dy: 22)))
        XCTAssertFalse(valid(row, selected: false))
        XCTAssertFalse(valid(row, count: 2))
        XCTAssertFalse(valid(nil))
        XCTAssertFalse(valid(row, delay: 0.5))
    }

    func testOnlyTheFileRowIsATargetNeverTheMiddleOfItsWindow() {
        // Finder shows the window but no readable row for the file: nothing to point at.
        XCTAssertNil(FinderPointing(selectedRow: nil, window: window))
        XCTAssertNil(FinderPointing(selectedRow: .zero, window: window))
        XCTAssertNil(FinderPointing(selectedRow: row, window: window.offsetBy(dx: -800, dy: 0)))
        let target = FinderPointing(selectedRow: row, window: window)!
        let frame = target.panelFrame(size: panel, paw: paw, in: screen)!
        // The paw tip lands just right of the row's end, at the row's middle, not the window's.
        XCTAssertEqual(frame.minX + paw.x, row.maxX + 4, accuracy: 0.001)
        XCTAssertEqual(frame.maxY - paw.y, row.midY, accuracy: 0.001)
        XCTAssertNotEqual(row.midY, window.midY)
    }

    func testARowCutByTheWindowIsTouchedAtTheWindowsEdge() {
        let wide = CGRect(x: 800, y: 600, width: 400, height: 22)
        let target = FinderPointing(selectedRow: wide, window: window)!
        XCTAssertEqual(target.edge, window.maxX)
    }

    func testNoRoomBesideTheRowMeansNoVisitRatherThanAnotherPlace() {
        let atRight = FinderPointing(selectedRow: CGRect(x: 1100, y: 400, width: 335, height: 22), window: nil)!
        XCTAssertNil(atRight.panelFrame(size: panel, paw: paw, in: screen))
        let atBottom = FinderPointing(selectedRow: CGRect(x: 300, y: 2, width: 300, height: 22), window: nil)!
        XCTAssertNil(atBottom.panelFrame(size: panel, paw: paw, in: screen))
    }

    func testAVisitPointsOnlyWhileTheSameRowStaysWhereItWas() {
        let target = FinderPointing(selectedRow: row, window: window)!
        XCTAssertTrue(target.stillPoints(at: FinderPointing(selectedRow: row, window: window)))
        // The selection changed or the window closed: no row is found any more.
        XCTAssertFalse(target.stillPoints(at: nil))
        // The list scrolled or the window moved.
        XCTAssertFalse(target.stillPoints(at: FinderPointing(selectedRow: row.offsetBy(dx: 0, dy: 22), window: window)))
        XCTAssertFalse(target.stillPoints(at: FinderPointing(selectedRow: row.offsetBy(dx: 60, dy: 0),
                                                              window: window.offsetBy(dx: 60, dy: 0))))
        // A shift of a point or two is the same place.
        XCTAssertTrue(target.stillPoints(at: FinderPointing(selectedRow: row.offsetBy(dx: 0, dy: 1), window: window)))
    }
}
