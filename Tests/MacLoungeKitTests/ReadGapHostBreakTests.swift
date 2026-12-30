import Foundation
import XCTest
@testable import MacLoungeKit

final class ReadGapHostBreakTests: XCTestCase {
    func testAuthorityBreakNeedsNewEvidenceAndPreservesRevocation() throws {
        let issues = try ReadGapBreak.run(in: ReadGapTestFiles.directory)
        XCTAssertEqual(issues, [])
    }
}

// One local, deterministic case. Every branch owns a new host and synthetic ledger.
private enum ReadGapBreak {
    typealias Host = ReadGapHost
    enum Missing: Error { case offer, acceptance, frame, file }
    enum Loss: String, CaseIterable {
        case unavailable, denied, expired, proposer, listed, replacement
    }
    enum Place: String, CaseIterable {
        case observation, ledger, finalCheck, send, empty, replay, replyCheck
    }

    final class Fixture {
        let folder: URL
        let disk = UUID()
        let phone = ReadGapConsent.Phone(mac: "test-mac", registration: "test-phone", generation: "first")
        var time = Host.Time(now: 0, uptime: 0)
        lazy var host = fresh()
        lazy var live = Host.Live(registration: phone.registration, diskShared: true, sharing: .receive,
            grant: .init(phone: phone, epoch: "original", volume: disk, agent: "A", agentMac: phone.mac,
                         canRead: true, canPropose: true, alreadyListed: false, validFrom: 0, validUntil: 9_000))

        init(in base: URL) { folder = base.appendingPathComponent(UUID().uuidString) }
        func fresh() -> Host { .init(folder: folder, clock: { [unowned self] in self.time }) }

        func changed(_ loss: Loss) -> Host.Live {
            var copy = live
            switch loss {
            case .unavailable: copy.grant = nil
            case .denied: copy.grant?.canRead = false
            case .expired: copy.grant?.validUntil = time.now
            case .proposer: copy.grant?.canPropose = false
            case .listed: copy.grant?.alreadyListed = true
            case .replacement: copy.grant?.agent = "B"
            }
            return copy
        }

        @discardableResult
        func tick(_ second: Int, fault: Loss? = nil, on lookup: Int = 1,
                  connected: Bool = true, recovered: Bool = false) throws -> Host.Frame? {
            time = .init(now: Double(second), uptime: Double(second))
            let disk = DiskReading.read(volume: { self.disk.uuidString }, capacity: {
                if recovered { return [.systemFreeSize: 0] }
                throw CocoaError(.fileReadUnknown)
            })
            var reads = 0
            return try host.observe(disk, at: time, connected: connected) {
                reads += 1
                if let fault, reads == lookup { return self.changed(fault) }
                return self.live
            }
        }

        func status(_ frame: Host.Frame, revoke: Bool = false) -> PhoneStatus {
            .init(action: nil, readGapAnswer: .init(id: UUID(), proposal: frame.card.id,
                  revision: frame.card.revision, choice: revoke ? .revoke : .accept,
                  explicit: true, revoking: revoke ? frame.card.answer : nil))
        }

        func answer(_ status: PhoneStatus, _ frame: Host.Frame, fault: Loss? = nil,
                    on lookup: Int = 1) throws -> SharingReceipt? {
            var reads = 0
            return try host.receive(status, from: phone.registration, for: frame) {
                reads += 1
                if let fault, reads == lookup { return self.changed(fault) }
                return self.live
            }
        }

        func beforeFirst() throws {
            for t in stride(from: 0, through: 115, by: 5) { try tick(t) }
        }

        func pending() throws -> Host.Frame {
            try beforeFirst()
            guard let first = try tick(120), first.card.phase == .pending else { throw Missing.offer }
            return first
        }

        func recurrence() throws -> PhoneStatus {
            let first = try pending()
            let yes = status(first)
            guard try answer(yes, first)?.saved == true, try tick(121)?.card.active == true else {
                throw Missing.acceptance
            }
            try tick(122, recovered: true)
            for t in stride(from: 123, through: 233, by: 5) { try tick(t) }
            return yes
        }

        func breakAt(_ place: Place, _ loss: Loss, yes: PhoneStatus) throws {
            switch place {
            case .observation: try tick(238, fault: loss)
            case .ledger: try tick(238, fault: loss, on: 2)
            case .finalCheck: try tick(238, fault: loss, on: 3)
            case .send, .empty, .replay, .replyCheck:
                guard let frame = try tick(238) else { throw Missing.frame }
                if place == .send {
                    _ = try host.maySend(frame) { self.changed(loss) }
                } else {
                    let status = place == .empty ? PhoneStatus(action: nil) : yes
                    _ = try answer(status, frame, fault: loss, on: place == .replyCheck ? 2 : 1)
                }
            }
        }
    }

    static func run(in directory: URL) throws -> [String] {
        var issues: [String] = []
        let empty = PhoneStatus(action: nil)
        for loss in Loss.allCases {
            let f = Fixture(in: directory)
            try f.beforeFirst()
            if try f.tick(120, fault: loss, on: 2) != nil { issues.append("published during \(loss)") }
            var early: Int?
            for t in stride(from: 121, through: 236, by: 5) {
                if try f.tick(t) != nil, early == nil { early = t }
            }
            if let early { issues.append("first \(loss) at \(early), expected 241") }
            let fresh = try f.tick(241)?.card
            if fresh?.phase != .pending || fresh?.failures != 25 || fresh?.expires != 1141 {
                issues.append("first \(loss) missing fresh 25 at 241")
            }
        }
        for place in Place.allCases {
            for loss in [Loss.unavailable, .denied, .expired] {
                let f = Fixture(in: directory)
                let yes = try f.recurrence()
                try f.breakAt(place, loss, yes: yes)
                var early: String?
                for t in stride(from: 243, through: 358, by: 5) {
                    let card = try f.tick(t)?.card
                    if card?.active != true || card?.answer != yes.readGapAnswer?.id {
                        issues.append("acceptance missing \(place) \(loss) at \(t)")
                        break
                    }
                    if let count = card?.detectedFailures, early == nil { early = "\(t) count \(count)" }
                }
                if let early { issues.append("recurrence \(place) \(loss) at \(early), expected 363") }
                let fresh = try f.tick(363)?.card
                if fresh?.detectedFailures != 25 || fresh?.failures != 25 {
                    issues.append("recurrence \(place) \(loss) count at 363 = \(fresh?.detectedFailures ?? -1)")
                }
            }
        }

        // Pending answers cannot cross even a single failed authorization check.
        for loss in Loss.allCases {
            for withChoice in [false, true] {
                let f = Fixture(in: directory)
                let first = try f.pending()
                let yes = f.status(first)
                let saved = try f.answer(withChoice ? yes : empty, first, fault: loss)
                let delayed = try f.answer(yes, first)
                let next = try f.tick(121)?.card
                if saved?.saved == true || delayed?.saved == true || next?.phase != .blocked || next?.answer != nil {
                    issues.append("late acceptance \(loss) choice \(withChoice)")
                }
            }
        }

        for place in Place.allCases {
            let f = Fixture(in: directory)
            let yes = try f.recurrence()
            try f.breakAt(place, .replacement, yes: yes)
            f.host = f.fresh()
            let returned = try f.tick(243)?.card
            if returned?.phase != .blocked || returned?.active != false { issues.append("replacement \(place)") }
        }

        // Transport loss alone leaves continuous, authorized Mac readings intact.
        for disconnected in [false, true] {
            let f = Fixture(in: directory)
            _ = try f.recurrence()
            f.live.grant?.canPropose = false
            try f.tick(238, connected: !disconnected)
            f.host.interrupt()
            if try f.tick(243)?.card.detectedFailures != 25 { issues.append("route only \(disconnected)") }
        }

        // A verified owner can still stop an existing acceptance without read permission.
        for initiallyPaused in [false, true] {
            let f = Fixture(in: directory)
            _ = try f.recurrence()
            if initiallyPaused { f.live.grant?.canRead = false }
            guard let frame = try f.tick(238) else { throw Missing.frame }
            if frame.card.active == initiallyPaused { issues.append("wrong pause state") }
            f.live.grant?.canRead = false
            let stop = f.status(frame, revoke: true)
            let ack = try f.answer(stop, frame)
            f.live.grant?.canRead = true
            let off = try f.tick(243)
            if ack?.saved != true || off?.card.phase != .revoked || off?.card.revocation != stop.readGapAnswer?.id
                || off?.receipt != ack { issues.append("revocation while paused \(initiallyPaused)") }
        }

        // No unverified old revoke, even when only the commit-time grant is absent.
        for lookup in [2, 3] {
            let f = Fixture(in: directory)
            let yes = try f.recurrence()
            guard let frame = try f.tick(238) else { throw Missing.frame }
            let ack = try f.answer(f.status(frame, revoke: true), frame, fault: .unavailable, on: lookup)
            let fresh = try f.tick(243)
            if ack != nil || fresh?.card.answer != yes.readGapAnswer?.id || fresh?.card.phase != .accepted
                || fresh?.card.detectedFailures != nil { issues.append("missing revoke grant \(lookup)") }
        }

        // A known lease gap between polls also breaks the run. Two contiguous
        // grants cover every instant and do not turn a route renewal into a gap.
        for gap in [false, true] {
            let f = Fixture(in: directory)
            f.live.grant?.validUntil = 237
            _ = try f.recurrence()
            f.live.grant?.validFrom = gap ? 238 : 237
            f.live.grant?.validUntil = 500
            try f.tick(238)
            let next = try f.tick(243)
            if next?.card.detectedFailures != (gap ? nil : 25) || next?.card.active != true {
                issues.append("known lease gap \(gap)")
            }
            if gap {
                for t in stride(from: 248, through: 353, by: 5) { try f.tick(t) }
                if try f.tick(358)?.card.detectedFailures != 25 { issues.append("lease recovery at 358") }
            }
        }

        // Simulate a failed selection commit with a directory at the synthetic
        // index URL. MacLink catches observe errors and calls pauseReadGap().
        let failed = Fixture(in: directory)
        try failed.beforeFirst()
        let index = failed.folder.appendingPathComponent("CurrentReadGap")
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)
        do {
            try failed.tick(120)
            issues.append("missing selection write error")
        } catch {
            try failed.host.pause()
            guard let item = try FileManager.default.contentsOfDirectory(at: failed.folder, includingPropertiesForKeys: nil)
                .first(where: { $0.lastPathComponent.hasPrefix("ReadGap-") }) else { throw Missing.file }
            let fields = try JSONSerialization.jsonObject(with: Data(contentsOf: item)) as? [String: Any]
            if fields?["phase"] as? String != "blocked" { issues.append("unsaved selection was left pending") }
        }

        // Only a synthetic file is damaged and restored here.
        let f = Fixture(in: directory)
        _ = try f.recurrence()
        guard let frame = try f.tick(238),
              let file = try FileManager.default.contentsOfDirectory(at: f.folder, includingPropertiesForKeys: nil)
                .first(where: { $0.lastPathComponent.hasPrefix("ReadGap-") }) else { throw Missing.file }
        let saved = try Data(contentsOf: file)
        try Data("invalid".utf8).write(to: file)
        var readFailed = false
        do { _ = try f.answer(empty, frame, fault: .denied) } catch { readFailed = true }
        if !readFailed { issues.append("unreadable ledger not reported") }
        try saved.write(to: file)
        let returned = try f.tick(243)
        if returned?.card.active != true || returned?.card.detectedFailures != nil { issues.append("storage failure") }
        return issues
    }
}
