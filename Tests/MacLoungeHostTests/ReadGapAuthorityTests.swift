import Foundation
import MacLoungeHost
import MacLoungeKit
import XCTest

final class ReadGapAuthorityTests: XCTestCase {
    func testOwnerAndRegistration() async throws {
        try await MainActor.run { try AuthorityScenario.validation() }
    }

    func testQueryReplayAndRevocation() async throws {
        try await MainActor.run { try AuthorityScenario.replay() }
    }

    func testWriteAndRenewalBoundaries() async throws {
        try await MainActor.run { try AuthorityScenario.interruptions() }
    }

    func testHostConsentAndWithdrawal() async throws {
        try await MainActor.run { try AuthorityScenario.lifecycle() }
    }
}

@MainActor private final class AuthorityScenario {
    typealias Authority = ReadGapAuthority
    typealias Time = ReadGapHost.Time
    private struct Failed: Error { let line: Int }
    private static func require(_ value: Bool, line: Int = #line) throws {
        if !value { throw Failed(line: line) }
    }
    private static let start: UInt64 = 1_800_000_024
    private static let volume = UUID(uuidString: "fa98161f-a4eb-4a1b-aa9b-b04d622868c0")!
    private static let registration = "phone-a"
    private static let disk = DiskReading.read(volume: { volume.uuidString },
                                               capacity: { throw CocoaError(.fileReadUnknown) })
    private final class Clock {
        var time = Time(now: 1_800_000_024, uptime: 100)
    }
    private let clock = Clock()
    private let folder: URL
    private var host: ReadGapHost
    private var authority: Authority
    private var feed = Authority.Validity()
    private var sequence: UInt64 = 1
    private var assignment: UInt64 = 1
    private var appointment: UInt64 = 0
    private var approval: UInt64 = 2
    private var canRead = true, canPropose = true
    private var listed: Bool? = false
    private var session = "session-a"
    private var local = Authority.Local(registration: registration, diskShared: true,
                                        sharing: .receive, volume: volume)
    private var time: Time { clock.time }

    private init(_ folder: URL) {
        self.folder = folder
        host = ReadGapHost(folder: folder, clock: { [clock] in clock.time })
        authority = Authority(host: host)
    }

    private static func isolated(_ run: (AuthorityScenario) throws -> Void) throws {
        // On macOS Foundation's default temporary directory may ignore a private TMPDIR.
        guard let path = ProcessInfo.processInfo.environment["TMPDIR"], path.hasPrefix("/") else {
            throw Failed(line: #line)
        }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let base = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        let result = Result { try run(AuthorityScenario(base)) }
        try FileManager.default.removeItem(at: base)
        try result.get()
    }

    private func advance(_ seconds: Double = 5) {
        clock.time = Time(now: time.now + seconds, uptime: time.uptime + seconds)
        sequence += 1
    }

    private var source: Authority.Source {
        let owner = Authority.Owner(id: session, deviceID: "mac-a", machine: "mac-a", physicalID: "workspace",
                                    sequence: sequence, now: UInt64(time.now), clock: .unixSeconds,
                                    window: .init(from: Self.start - 5, until: Self.start + 800))
        let assignment = Authority.Assignment(actor: "viewer", epoch: assignment,
                                               appointmentID: "assign-researcher", appointmentEpoch: appointment,
                                               window: .init(from: Self.start - 1, until: Self.start + 900))
        let permission = Authority.Permission(
            phone: .init(mac: "mac-a", registration: Self.registration, generation: "registration-a1"),
            physicalID: "workspace", volume: Self.volume, actor: "viewer", signal: "free_read_gap", epoch: approval,
            canRead: canRead, canPropose: canPropose, alreadyListed: listed,
            validFrom: Double(Self.start - 2), validUntil: Double(Self.start + 700))
        let phone = ReadGapConsent.Phone(mac: "mac-a", registration: Self.registration, generation: "registration-a1")
        return .init(registration: phone, owner: owner, assignment: assignment, permission: permission, validity: feed)
    }

    // This is a separate synthetic Unix fixture. The example AC clock is relative.
    private var response: String {
        """
        {"assignment":{"actor":"viewer","appointment":{"appointment_id":"assign-researcher","epoch":\(appointment)},
        "epoch":\(assignment),"window":{"from":\(Self.start - 1),"until":\(Self.start + 900)}},
        "can_propose":true,"can_read":true,"checked_at":\(UInt64(time.now)),
        "scope":{"device":"mac-a","generation":"registration-a1","physical_id":"workspace",
        "registration":"phone-a","volume":"fa98161f-a4eb-4a1b-aa9b-b04d622868c0"},
        "sequence":\(sequence),"session_id":"\(session)","signal":"free_read_gap","status":"ok"}
        """
    }

    private func supply(_ reply: String? = nil) throws -> Bool {
        guard let request = try authority.begin(source, local: local, at: time) else { return false }
        return try authority.finish(Data((reply ?? response).utf8), for: request, current: source, local: local, at: time)
    }

    private func live() -> ReadGapHost.Live { authority.live(local, at: time) }

    private func request() throws -> Authority.Request {
        guard let r = try authority.begin(source, local: local, at: time) else { throw Failed(line: #line) }
        return r
    }

    private func finish(_ request: Authority.Request, _ data: String? = nil) throws -> Bool {
        try authority.finish(Data((data ?? response).utf8), for: request, current: source, local: local, at: time)
    }

    static func validation() throws {
        try isolated { s in
            try require(s.live().grant == nil)
            try require(try s.authority.begin(nil, local: s.local, at: s.time) == nil)
            let r = try s.request()
            try require(r.command == #"{"protocol":"cottage.read-gap-authority.v1"}"#)
            try require(r.now == start && r.sequence == 1 && r.sessionID == s.session)
            let encoded = try JSONEncoder().encode(r.context)
            let context = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
            let scope = context?["scope"] as? [String: String]
            try require(context?["expected_epoch"] as? Int == 1)
            try require(scope == ["device": "mac-a", "physical_id": "workspace", "registration": registration,
                                  "generation": "registration-a1", "volume": volume.uuidString.lowercased()])
            try require(try s.finish(r))
            let grant = s.live().grant
            try require(grant?.epoch == "1" && grant?.agent == "viewer" && grant?.volume == volume)
            try require(grant?.canRead == true && grant?.canPropose == true && grant?.alreadyListed == false)
            try require(grant?.validFrom == Double(start - 1) && grant?.validUntil == Double(start + 700))
        }
        let missing: [(inout Authority.Source) -> Void] = [
            { $0.owner.clock = .unverified }, { $0.owner.now -= 1 }, { $0.owner.now += 1 },
            { $0.owner.window.until = start }, { $0.owner.window.from = start + 1 },
            { $0.owner.window.until = UInt64.max }, { $0.owner.id = " " }, { $0.owner.machine = "mac-b" },
            { $0.owner.deviceID = "mac-b" }, { $0.owner.physicalID = "other" }, { $0.owner.sequence = 0 },
            { $0.assignment.actor = "other" }, { $0.assignment.appointment.appointment_id = "" },
            { $0.assignment.epoch = 0 }, { $0.assignment.window.from = start + 1 },
            { $0.assignment.window.until = start }, { $0.permission.alreadyListed = nil },
            { $0.permission.signal = "other" }, { $0.permission.actor = "other" },
            { $0.permission.canRead = false }, { $0.permission.validFrom = .nan },
            { $0.permission.validUntil = .infinity }, { $0.permission.validUntil = Double(start) },
            { $0.permission.validFrom = Double(start + 1) }, { $0.permission.volume = UUID() },
            { $0.permission.phone = .init(mac: "mac-a", registration: registration, generation: "other") },
            { $0.registration = .init(mac: "mac-a", registration: "other", generation: "registration-a1") },
            { $0.validity.end(revoked: false) }, { $0.validity.end(revoked: true) }
        ]
        for change in missing {
            try isolated { s in
                var next = s.source
                change(&next)
                try require(try s.authority.begin(next, local: s.local, at: s.time) == nil)
                try require(s.live().grant == nil)
            }
        }
        // The ledger checks whole Unix seconds. A local approval that began
        // later in that same second cannot cover the API's earlier checked_at.
        try isolated { s in
            var next = s.source
            next.permission.validFrom = Double(start) + 0.25
            let later = Time(now: Double(start) + 0.75, uptime: 100.75)
            try require(try s.authority.begin(next, local: s.local, at: later) == nil)
        }
        let malformed: [(String, String)] = [
            ("session-a", "session-b"), (#""sequence":1"#, #""sequence":2"#),
            (#""checked_at":1800000024"#, #""checked_at":24"#), ("viewer", "other"),
            ("assign-researcher", "other"), (#""epoch":0"#, #""epoch":1"#), (#""epoch":1"#, #""epoch":0"#),
            ("1800000023", "1800000022"), ("1800000924", "1800000999"),
            ("mac-a", "mac-b"), ("workspace", "other"), (registration, "phone-b"),
            ("registration-a1", "registration-a2"), (volume.uuidString.lowercased(), volume.uuidString),
            ("free_read_gap", "other"), ("ok", "unavailable"), ("true", "1"),
            (#""sequence":1"#, #""sequence":1.0"#), (#""sequence":1"#, #""sequence":1e0"#),
            (#""epoch":0"#, #""epoch":-0"#),
            (#""status":"ok""#, #""status":"ok","can_execute":true"#),
            (#""from":"#, #""extra":42,"from":"#), (#""sequence":1"#, #""sequence":1,"sequence":1"#)
        ]
        for (before, after) in malformed {
            try isolated { s in
                let invalid = s.response.replacingOccurrences(of: before, with: after)
                try require(invalid != s.response)
                try require(try !s.supply(invalid))
                try require(s.live().grant == nil)
            }
        }
        try isolated { s in
            s.assignment = UInt64.max
            s.appointment = UInt64.max - 1
            s.approval = UInt64.max - 2
            try require(try s.supply())
            try require(s.live().grant?.epoch == String(UInt64.max))
            try require(s.live().grant?.sourceBinding.suffix(2) == [String(s.appointment), String(s.approval)])
        }
    }

    static func replay() throws {
        try isolated { s in
            let old = try s.request()
            let response = s.response
            try s.authority.pause()
            try require(try !s.finish(old, response))
            try require(try !s.supply())
            s.advance()
            let next = try s.request()
            try require(try !s.finish(old, response))
            try require(try s.finish(next))
            try require(try !s.finish(next))
            try require(s.live().grant != nil)
            s.advance()
            try require(try !s.supply(response))
            let previous = s.session
            s.session = "session-b"
            s.sequence = 1
            try require(try s.supply())
            s.session = previous
            s.sequence = 100
            try require(try !s.supply())
        }
        try isolated { s in
            let r = try s.request()
            s.approval += 1
            try require(try !s.finish(r))
            s.advance()
            let pending = try s.request()
            s.feed.end(revoked: true)
            try require(try !s.finish(pending))
            try require(s.live().grant == nil)
        }
        // An unchanged, still-attested lease remains current during routine
        // renewal. A changed scope cannot borrow the preceding response.
        try isolated { s in
            try require(try s.supply())
            s.advance(1)
            let next = try s.request()
            try require(s.live().grant?.epoch == "1")
            try require(try s.finish(next))
            s.appointment += 1
            s.advance(1)
            let newRole = try s.request()
            try require(s.live().grant == nil)
            try require(try s.finish(newRole))
            try require(s.live().grant?.sourceBinding[2] == "1")
        }
        let localChanges: [(inout Authority.Local) -> Void] = [
            { $0.sharing = .decline }, { $0.sharing = .unreadable }, { $0.sharing = .notAsked },
            { $0.diskShared = false }, { $0.registration = nil }, { $0.registration = "phone-b" },
            { $0.volume = UUID() }, { $0.volume = nil }
        ]
        for change in localChanges {
            try isolated { s in
                try require(try s.supply())
                let saved = s.local
                change(&s.local)
                try require(s.live().grant == nil)
                s.local = saved
                try require(s.live().grant == nil)
                s.advance()
                try require(try s.supply())
            }
        }
        for (wall, uptime) in [(5.01, 5.0), (5.0, 5.01), (1, -1), (-1, 1), (Double.nan, 0), (0, .infinity)] {
            try isolated { s in
                try require(try s.supply())
                let stale = Time(now: s.time.now + wall, uptime: s.time.uptime + uptime)
                try require(s.authority.live(s.local, at: stale).grant == nil)
                try require(s.live().grant == nil)
            }
        }
        try isolated { s in
            var input = s.source
            input.owner.window.until = start + 1
            guard let request = try s.authority.begin(input, local: s.local, at: s.time) else { throw Failed(line: #line) }
            try require(try s.authority.finish(Data(s.response.utf8), for: request,
                                                current: input, local: s.local, at: s.time))
            try require(s.live().grant?.validUntil == Double(start + 1))
            s.advance(1)
            try require(s.live().grant == nil)
        }
    }

    private func tick() throws -> ReadGapHost.Frame? {
        try host.observe(Self.disk, at: time, connected: true, current: live)
    }

    private func pending() throws -> ReadGapHost.Frame {
        for index in 0..<24 {
            if index > 0 { advance() }
            try Self.require(try supply())
            try Self.require(try tick() == nil)
        }
        advance()
        try Self.require(try supply())
        guard let frame = try tick(), frame.card.phase == .pending, frame.card.failures == 25,
              !frame.card.active, try host.maySend(frame, current: live) else { throw Failed(line: #line) }
        return frame
    }

    private func status(_ frame: ReadGapHost.Frame, choice: String = "accept") throws -> PhoneStatus {
        var object: [String: Any] = ["id": UUID().uuidString, "proposal": frame.card.id.uuidString,
                                     "revision": frame.card.revision, "choice": choice, "explicit": true]
        if choice == "revoke" { object["revoking"] = frame.card.answer?.uuidString }
        let data = try JSONSerialization.data(withJSONObject: object)
        return PhoneStatus(action: nil, readGapAnswer: try JSONDecoder().decode(ReadGapAnswer.self, from: data))
    }

    private func reply(_ status: PhoneStatus, to frame: ReadGapHost.Frame) throws -> Bool {
        try host.receive(status, from: Self.registration, for: frame, current: live)?.saved == true
    }

    // Read back only this test's synthetic store, independently of the UI card.
    private struct Decision: Decodable { let phase: ReadGapConsent.Phase }
    private func count(_ phase: ReadGapConsent.Phase) throws -> Int {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let rows = try files.filter { $0.lastPathComponent.hasPrefix("ReadGap-") }.map {
            try JSONDecoder().decode(Decision.self, from: Data(contentsOf: $0))
        }
        return rows.filter { $0.phase == phase }.count
    }

    private func accept() throws -> ReadGapHost.Frame {
        let question = try pending()
        try Self.require(try count(.pending) == 1)
        try Self.require(try count(.accepted) == 0)
        let explicit = try status(question)
        let other = try host.receive(explicit, from: "phone-b", for: question, current: live)
        try Self.require(other == nil)
        try Self.require(try count(.accepted) == 0)
        try Self.require(try reply(explicit, to: question))
        try Self.require(try count(.accepted) == 1)
        advance()
        try Self.require(try supply())
        guard let frame = try tick(), frame.card.phase == .accepted, frame.card.active,
              frame.card.answer == explicit.readGapAnswer?.id,
              try host.maySend(frame, current: live) else { throw Failed(line: #line) }
        return frame
    }

    private func restart() {
        host = ReadGapHost(folder: folder, clock: { [clock] in clock.time })
        authority = Authority(host: host)
        feed = Authority.Validity()
        session = "new-launch"
        sequence = 1
    }

    static func lifecycle() throws {
        try isolated { s in
            let accepted = try s.accept()
            let withdrawal = try s.status(accepted, choice: "revoke")
            try require(try s.reply(withdrawal, to: accepted))
            try require(try s.count(.accepted) == 0)
            try require(try s.count(.revoked) == 1)
            s.advance()
            try require(try s.supply())
            let ended = try s.tick()
            try require(ended?.card.phase == .revoked && ended?.card.active == false)
            try require(try !s.reply(s.status(accepted), to: accepted))
            try require(try s.count(.accepted) == 0)
        }
        try isolated { s in
            let question = try s.pending()
            try require(try s.reply(s.status(question, choice: "reject"), to: question))
            try require(try s.count(.rejected) == 1)
            try require(try s.count(.accepted) == 0)
        }
        try isolated { s in
            let before = try s.accept()
            let obsolete = try s.requestAfterAdvance()
            s.restart()
            try require(try s.tick() == nil)
            try require(try !s.finish(obsolete))
            s.advance()
            try require(try s.supply())
            let restored = try s.tick()
            try require(restored?.card.active == true && restored?.card.answer == before.card.answer)
            try require(try s.count(.accepted) == 1)
        }
        // Read alone can maintain an accepted detector, never create a new one.
        try isolated { s in
            let accepted = try s.accept()
            try require(accepted.card.detectedFailures == nil)
            s.advance()
            try require(try s.supply())
            let recovery = DiskReading.read(volume: { volume.uuidString }, capacity: { [.systemFreeSize: 0] })
            let reset = try s.host.observe(recovery, at: s.time, connected: true, current: s.live)
            try require(reset?.card.active == true && reset?.card.detectedFailures == nil)
            for i in 1...25 {
                if i == 6 { s.canPropose = false }
                if i == 8 { s.listed = true }
                s.advance()
                try require(try s.supply())
                let current = try s.tick()
                try require(current?.card.active == true)
                try require(current?.card.detectedFailures == (i == 25 ? 25 : nil))
            }
            try require(try s.count(.accepted) == 1)
        }
        for cause in 0..<7 {
            try isolated { s in
                if cause == 1 { s.canRead = false }
                if cause == 2 { s.canPropose = false }
                if cause == 3 { s.listed = true }
                if cause == 4 { s.listed = nil }
                for tick in 0...25 {
                    if tick > 0 { s.advance() }
                    if cause != 0 {
                        let response = cause == 5 ? s.response.replacingOccurrences(of: #""can_propose":true"#,
                                                                                   with: #""can_propose":false"#) :
                            cause == 6 ? s.response.replacingOccurrences(of: #""can_read":true"#, with: #""can_read":false"#) :
                            s.response
                        let supplied = try s.supply(response)
                        try require(supplied == [2, 3, 5].contains(cause))
                    }
                    try require(try s.tick() == nil)
                }
                try require(try s.count(.pending) == 0)
                try require(try s.count(.accepted) == 0)
            }
        }
    }

    private func requestAfterAdvance() throws -> Authority.Request {
        advance()
        return try request()
    }

    static func interruptions() throws {
        try isolated { s in
            let offer = try s.pending()
            let reply = try s.status(offer)
            s.feed.end(revoked: true)
            try require(try !s.host.maySend(offer, current: s.live))
            try require(try !s.reply(reply, to: offer))
            try require(try s.count(.accepted) == 0)
            s.feed = Authority.Validity()
            s.advance()
            try require(try !s.supply())
        }
        // Changes can arrive between two polls. An old question cannot become
        // actionable again after a temporary loss of proposal rights or list change.
        for changeList in [false, true] {
            try isolated { s in
                let question = try s.pending()
                let late = try s.status(question)
                if changeList { s.listed = true } else { s.canPropose = false }
                s.advance(1)
                try require(try s.supply())
                s.advance(1)
                s.listed = false
                s.canPropose = true
                try require(try s.supply())
                try require(try !s.host.maySend(question, current: s.live))
                try require(try !s.reply(late, to: question))
                try require(try s.count(.accepted) == 0)
            }
        }
        // On the third callback the real ledger is about to save a choice.
        // The fourth is the post-save check. Neither path can revive the grant.
        for revokeAt in 1...4 {
            try isolated { s in
                let offer = try s.pending()
                var calls = 0
                let result = try s.host.receive(s.status(offer), from: registration, for: offer) {
                    calls += 1
                    if calls == revokeAt { s.feed.end(revoked: true) }
                    return s.live()
                }
                try require(calls >= revokeAt && result == nil)
                // Even if the main actor has not processed the service's separate
                // notification, a revoked post-save check must retire the choice.
                try require(try s.count(.accepted) == 0)
                try s.authority.pause(removing: true)
                try require(try s.count(.accepted) == 0)
                s.feed = Authority.Validity()
                s.advance()
                try require(try !s.supply())
                s.approval += 1
                s.advance()
                try require(try s.supply())
                try require(try s.tick()?.card.active != true)
            }
        }
        let changes: [(AuthorityScenario) -> Void] = [
            { $0.assignment += 1 }, { $0.appointment += 1 }, { $0.approval += 1 }
        ]
        for change in changes {
            for restart in [false, true] {
                try isolated { s in
                    _ = try s.accept()
                    if restart { s.restart() }
                    change(s)
                    s.advance()
                    try require(try s.supply())
                    try require(try s.tick()?.card.active != true)
                    try require(try s.count(.accepted) == 0)
                    s.assignment = 1
                    s.appointment = 0
                    s.approval = 2
                    s.advance()
                    _ = try s.supply()
                    try require(try s.tick()?.card.active != true)
                    try require(try s.count(.accepted) == 0)
                }
            }
        }
        // A temporary outage drops all in-flight work. The genuine, unrevoked
        // decision survives only after a fresh authenticated owner check.
        try isolated { s in
            let accepted = try s.accept()
            s.feed.end(revoked: false)
            try require(try !s.host.maySend(accepted, current: s.live))
            try require(s.live().grant == nil)
            s.feed = Authority.Validity()
            s.advance()
            try require(try s.supply())
            try require(try s.tick()?.card.active == true)
        }
    }
}
