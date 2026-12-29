import Foundation
import XCTest
@testable import MacLoungeKit

final class WorkNoticeTests: XCTestCase {
    let project = ReadableProject(id: "selected", name: "Example")

    func testOnlyCurrentScopeCanPresentAReadOnlyNotice() throws {
        let note = WorkNotice(id: UUID(), project: project.id, detail: .runner)
        func send(_ work: WorkNotice?, sharing: PhoneSharing = .receive, disk: Bool = true,
                  selection: [String] = ["selected"], saved: Bool = true) throws -> MacPoll {
            let poll = MacPoll(metrics: .init(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: 1),
                receipt: nil, storage: .init(notice: nil, reply: nil, withheld: !disk), phoneSharing: sharing,
                projectQuestion: .init(id: UUID(), projects: [project], reading: selection, asking: [], unsaved: !saved),
                cacheShared: true, workNotice: work)
            return try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(poll))
        }
        XCTAssertEqual(try send(note).visibleWork, note)
        XCTAssertEqual(try send(note).visibleWork, note)
        XCTAssertNil(try send(nil).visibleWork)
        XCTAssertNil(try send(note, sharing: .decline).visibleWork)
        XCTAssertNil(try send(note, disk: false).visibleWork)
        XCTAssertNil(try send(note, selection: []).visibleWork)
        XCTAssertNil(try send(note, saved: false).workNotice)
        XCTAssertNil(try send(.init(id: UUID(), project: project.id, detail: .buildFiles(count: 1, bytes: 90, offer: UUID()))).visibleWork)
    }
}
