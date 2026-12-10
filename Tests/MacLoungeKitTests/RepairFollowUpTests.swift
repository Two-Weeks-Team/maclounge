import Foundation
import XCTest
@testable import MacLoungeKit

final class RepairFollowUpTests: XCTestCase {
    func testAVisitTheMacDecidesNotToDrawIsAnsweredAsDeclined() {
        var mac = MacVisit()
        let visit = UUID()
        XCTAssertEqual(mac.receive(VisitSignal(id: visit, phase: .arrive), now: 0, canShow: true), [.show(visit)])
        mac.drawingSkipped(visit)
        XCTAssertNil(mac.showing)
        XCTAssertEqual(mac.outbound, VisitSignal(id: visit, phase: .declined))
        // A skipped visit is never drawn later.
        XCTAssertEqual(mac.receive(VisitSignal(id: visit, phase: .arrive), now: 1, canShow: true), [])
    }

    func testQuietVisitsAndFocus() {
        XCTAssertTrue(VisitQuiet.holds(quietVisits: true, quietDuringFocus: false, focused: nil))
        XCTAssertTrue(VisitQuiet.holds(quietVisits: false, quietDuringFocus: true, focused: true))
        XCTAssertFalse(VisitQuiet.holds(quietVisits: false, quietDuringFocus: true, focused: false))
        XCTAssertFalse(VisitQuiet.holds(quietVisits: false, quietDuringFocus: true, focused: nil),
                       "Focus that may not be read does not keep the cat away")
        XCTAssertFalse(VisitQuiet.holds(quietVisits: false, quietDuringFocus: false, focused: true))
    }

    func testDestinationFromAnEarlierMacStillDecodes() throws {
        let earlier = Data(#"{"id":"d","name":"Backup","freeBytes":10,"format":"APFS"}"#.utf8)
        let disk = try JSONDecoder().decode(StorageDestination.self, from: earlier)
        XCTAssertNil(disk.totalBytes)
        XCTAssertNil(disk.mountName)
        let current = StorageDestination(id: "d", name: "Backup", freeBytes: 10, format: "APFS", totalBytes: 500, mountName: "Backup 1")
        XCTAssertEqual(try JSONDecoder().decode(StorageDestination.self, from: JSONEncoder().encode(current)), current)
    }
}
