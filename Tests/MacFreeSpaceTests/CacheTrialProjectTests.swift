import Foundation
import XCTest
@testable import MacFreeSpace

final class CacheTrialProjectTests: XCTestCase {
    typealias Fixture = CacheTrialFixture

    func testTheParentIsNotAC7GrantForTheLargerNestedProject() throws {
        for active in [false, true] {
            let f = try Fixture()
            f.mode = active ? .participating : .ordinary
            try f.add(9 * Fixture.day)
            try f.add(8 * Fixture.day, project: "Sample/Inner", size: 131_072)
            XCTAssertNotNil(f.search())
            let candidate = try XCTUnwrap(f.pins.first?.cache)
            XCTAssertEqual(URL(fileURLWithPath: candidate.project).lastPathComponent, active ? "Sample" : "Inner")
            XCTAssertEqual(f.activityChecks.sorted(), active ? ["Sample"] : ["Inner", "Sample"])
        }
    }

    func testSeparatelySelectedNestedProjectGetsItsOwnClassificationAndCard() throws {
        let f = try Fixture(["Sample", "Sample/Inner"])
        try f.add(9 * Fixture.day)
        try f.add(8 * Fixture.day, project: "Sample/Inner", size: 131_072)
        let offer = try XCTUnwrap(f.search())
        XCTAssertEqual(offer.project, "Inner")
        XCTAssertEqual(f.activityChecks.sorted(), ["Inner", "Sample"])
        XCTAssertEqual(f.clocks.count, 1)
        XCTAssertEqual(f.pins.count, 1)
        XCTAssertEqual(f.pins.first?.offer, offer.id)
    }

    func testWorkspaceMetadataCannotEnrollAnUnselectedProject() throws {
        let f = try Fixture()
        let cache = f.base.appendingPathComponent("Sample/Output")
        let item = cache.appendingPathComponent("Build/Intermediates.noindex")
        let other = f.base.appendingPathComponent("Other/Project.xcworkspace")
        let file = item.appendingPathComponent("part")
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": other.path],
                                                        format: .binary, options: 0)
        try plist.write(to: cache.appendingPathComponent("info.plist"))
        try Data(repeating: 1, count: 16_384).write(to: file)
        for path in [file, item] {
            try FileManager.default.setAttributes([.modificationDate: f.now - 9 * Fixture.day],
                                                   ofItemAtPath: path.path)
        }
        XCTAssertNil(f.search())
        XCTAssertTrue(f.activityChecks.isEmpty)
        XCTAssertTrue(f.pins.isEmpty)
        XCTAssertTrue(f.holds.isEmpty)
    }
}
