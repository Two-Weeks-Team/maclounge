import Foundation
import MacLoungeKit

// Standalone Mac runner for the two read-only endpoints and the existing iPhone record.
// Input is a JSON dictionary of saved synthetic summaries, encoded as base64 bytes.
@MainActor private final class Owner: WeeklyMacOwner {
    var weeklyChanged: (@MainActor () -> Void)?
    var permit: WeeklyPermit?
    var format: CacheMetricSummary.Format?
    var bytes: Data?
    var reads = 0
    var checks = 0
    var question: UUID?
    var substitute: WeeklyPermit?
    var onRead: (() -> Void)?
    var onCheck: (() -> Void)?
    var acceptedID: UUID?

    func verifiedWeek() -> WeeklyPermit? {
        checks += 1
        let result = permit
        onCheck?()
        return result
    }

    func selectedFormat(for question: UUID) -> CacheMetricSummary.Format? {
        if let acceptedID, question != acceptedID { return nil }
        return format
    }

    func confirmedSummary(for id: UUID) -> WeeklyConfirmation? {
        reads += 1
        guard let proof = substitute ?? permit, let bytes else { return nil }
        onRead?()
        return WeeklyConfirmation(question: question ?? id, permit: proof, bytes: bytes)
    }

    func revoke() {
        permit?.window.end()
        permit = nil
        weeklyChanged?()
    }
}

@MainActor private final class Round {
    let key: Data
    let source = Owner()
    let reader = Owner()
    let host = WeeklyHost()
    let record = WeeklyRecord()
    let route: ConnectionRoute
    var tag: String?
    var phoneTag: String?
    var macBytes = 0, phoneBytes = 0
    lazy var phone = WeeklyReceiver { [weak self] in self?.phoneTag }

    init(_ bytes: Data, version: CacheMetricSummary.Format = .v2, route: ConnectionRoute = .usb,
         installed: Bool = true, key: Data = SessionCipher.makeKey(), revision: UUID = UUID()) {
        self.key = key
        self.revision = revision
        self.route = route
        tag = VisitRegistration.tag(for: key)
        phoneTag = tag
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        var scope = WeeklyPermit(registrationTag: tag!, device: UUID(), registration: UUID(), reader: UUID(),
                                 sharing: UUID(), selection: UUID(), connection: UUID(), publication: UUID(),
                                 fromUTC: 1_893_456_000, asOfUTC: 1_894_060_800, verifiedThroughUTC: 1_894_060_800,
                                 format: version, window: WeeklyWindow(until: deadline))
        source.permit = scope
        source.format = version
        source.bytes = bytes
        scope.window = WeeklyWindow(until: deadline)
        scope.name = "Private local alias"
        reader.permit = scope
        reader.format = version
        if installed {
            host.install(source)
            phone.install(reader)
        }
        _ = phone.reply(to: poll(), continuous: true)
    }

    func open() { record.connect(phone, paired: true, live: true, active: true) }

    func expand() {
        if let question = record.question { record.toggle(.reviewTime, for: question) }
    }

    var cleared: Bool { record.report == nil && record.expanded.isEmpty }

    var revision: UUID
    var choice = UUID()

    func poll(pad: Int = 0, shared: Bool = true, withheld: Bool = false, project: String = "A") -> MacPoll {
        MacPoll(metrics: .init(cpuPercent: 41, memoryUsed: nil, memoryTotal: 32, diskFree: 500),
                receipt: .init(id: UUID(), outcome: .completed), storage: .init(notice: nil, reply: nil, withheld: withheld),
                loungeRefused: String(repeating: "p", count: pad), phoneSharing: .receive,
                sharingReceipt: .init(id: UUID(), saved: true),
                sharingRevision: revision, projectQuestion: .init(id: choice, projects: [.init(id: project, name: "Sample")],
                                       reading: shared ? [project] : [], asking: []), cacheShared: shared).fittingRoom()
    }

    func status(pad: Int = 0, sharing: SharingAnswer? = nil, projects: ProjectAnswer? = nil) -> PhoneStatus {
        let offer = UUID()
        return PhoneStatus(action: .init(action: .showWindows), keepAwakeStop: UUID(),
                           loungeConfirmed: String(repeating: "s", count: pad), sharingAnswer: sharing,
                           projectAnswer: projects, cacheAnswer: .init(offer: offer, target: "example", revision: 2, approve: false),
                           cacheReturn: .init(offer: offer, target: "example", revision: 2))
    }

    var context: SessionCipher.Context {
        let nonce = SessionCipher.makeChallenge()
        return route == .usb ? .usb(nonce) : .wifi(mac: SessionCipher.makeChallenge(), phone: nonce)
    }

    func send(_ input: MacPoll, _ context: SessionCipher.Context) throws -> MacPoll {
        let packet = try input.sealedWeeklyPoll(key: key, context: context)
        let bytes = try Wire.encode(packet)
        macBytes = bytes.count - Wire.headerLength
        guard case let .poll(box) = try Wire.decode(MacRequest.self, body: bytes.dropFirst(Wire.headerLength)) else {
            throw Wire.Error.invalidLength
        }
        return try SessionCipher.open(MacPoll.self, sealed: box, key: key, context: context, direction: .toPhone)
    }

    func returnStatus(_ input: PhoneStatus, _ read: WeeklyRead?, _ context: SessionCipher.Context) throws -> PhoneStatus {
        let packet = try input.sealedWeeklyStatus(key: key, context: context, read: read)
        if read != nil && !packet.included { phone.omitted() }
        let bytes = try Wire.encode(PhoneReply.status(packet.data))
        phoneBytes = bytes.count - Wire.headerLength
        guard case let .status(box) = try Wire.decode(PhoneReply.self, body: bytes.dropFirst(Wire.headerLength)) else {
            throw Wire.Error.invalidLength
        }
        return try SessionCipher.open(PhoneStatus.self, sealed: box, key: key, context: context, direction: .toMac)
    }

    @discardableResult
    func exchange(_ pollOverride: MacPoll? = nil, _ statusOverride: PhoneStatus? = nil,
                  continuous: Bool = true, interrupted: Bool = false) throws -> (MacPoll, PhoneStatus) {
        let channel = context
        let base = pollOverride ?? poll()
        let packet = base.includingWeekly(host.page(registration: tag))
        let input = try send(packet, channel)
        let read = phone.reply(to: input, continuous: continuous)
        let outgoing = statusOverride ?? status()
        let received = try returnStatus(outgoing, read, channel)
        guard input.includingWeekly(nil) == base, received.action == outgoing.action,
              received.keepAwakeStop == outgoing.keepAwakeStop, received.cacheAnswer == outgoing.cacheAnswer,
              received.cacheReturn == outgoing.cacheReturn, received.sharingAnswer == outgoing.sharingAnswer,
              received.projectAnswer == outgoing.projectAnswer else { throw Wire.Error.invalidLength }
        host.receive(received, registration: tag, interrupted: interrupted)
        return (input, received)
    }

    func show() throws {
        open()
        try exchange()
        try exchange()
        expand()
    }
}

@main @MainActor private enum WeeklyLinkTests {
    static var passed = [String]()

    static func expect(_ name: String, _ value: Bool) {
        guard value, !passed.contains(name) else {
            FileHandle.standardError.write(Data("FAIL \(name)\n".utf8))
            exit(1)
        }
        passed.append(name)
    }

    static func main() throws {
        let samples = try JSONDecoder().decode([String: Data].self, from: FileHandle.standardInput.readDataToEndOfFile())
        guard let data = samples["swift-service"] else { exit(2) }
        try stableSelection(data)
        try consentChange(data)
        try published(samples)
        let fixtures: [(String, Int64?, Int64?, Int64?, Int64?)] = [
            ("v1", nil, nil, 2, nil), ("missing-source", nil, nil, 2, nil),
            ("swift-service", 17, 2, 2, 4), ("zero", 0, 1, nil, nil),
            ("gap-overlap", nil, 2, 2, 3), ("measured-zero", 17, 0, 0, 0),
            ("no-links", 17, 2, 2, nil), ("display-gap", nil, 2, nil, nil),
            ("separate-costs", 17, 2, nil, nil),
        ]
        for (name, seconds, rejected, regenerated, union) in fixtures {
            guard let bytes = samples[name] else { exit(2) }
            for route in [ConnectionRoute.usb, .wifi] {
                let id = name + "-" + route.rawValue
                let rig = Round(bytes, version: name == "v1" ? .v1 : .v2, route: route)
                let idle = try rig.exchange()
                expect(id + "-closed", idle.0.weekly == nil && idle.1.weeklyRead == nil &&
                       rig.source.reads == 0 && rig.reader.checks == 0)
                rig.open()
                let first = try rig.exchange()
                expect(id + "-asked", first.0.weekly == nil && first.1.weeklyRead?.id == rig.record.question?.id &&
                       rig.record.phase == .reading && rig.source.reads == 1)
                let visible = try rig.exchange()
                expect(id + "-original", visible.0.weekly?.data == bytes &&
                       visible.0.weekly?.read == first.1.weeklyRead && rig.record.phase == .ready)
                guard let report = rig.record.report else { exit(1) }
                let spent = report.summary.spent
                expect(id + "-figures", spent?.iphoneSeconds == seconds && spent?.rejectedProposals == rejected &&
                       spent?.regeneratedProposals == regenerated && spent?.badProposalsObserved == union &&
                       report.decision == nil && report.question.access.name == "Private local alias")
                let expected = CacheMetricSummary.read(bytes, fromUTC: 1_893_456_000, asOfUTC: 1_894_060_800,
                                                       format: name == "v1" ? .v1 : .v2, current: { true })
                expect(id + "-all-values", report.summary == expected)
                let rows = report.rows(Locale(identifier: "en_US"))
                if seconds == 0 {
                    expect(id + "-same-second", rows.contains { $0.id == .reviewTime && $0.value == "0 s" &&
                           $0.caption.contains("same second") })
                }
                expect(id + "-rows", rows.contains { $0.id == .reviewTime } == (seconds != nil) &&
                       !rows.contains { $0.id == .rule })
                rig.expand()
                let continued = try rig.exchange()
                expect(id + "-current", continued.0.weekly?.read.step == 1 && continued.0.weekly?.data == nil &&
                       rig.record.report == report && !rig.record.expanded.isEmpty && rig.source.reads == 1)
                rig.record.close()
                let closed = try rig.exchange()
                expect(id + "-stopped", closed.1.weeklyRead == nil && !rig.host.hasPage && rig.cleared)
            }
        }
        try progress(data)
        try projectScope(data)
        try interruptions(data)
        try gate(data)
        try boundaries(data)
        try revocation(data)
        print(String(decoding: try JSONEncoder().encode(passed), as: UTF8.self))
    }

    static func published(_ samples: [String: Data]) throws {
        let v1 = samples["v1"]!
        let f = Round(v1, version: .v1, installed: false)
        f.phone.install(f.reader)
        var saved = WeeklyPublication(permit: f.source.permit!, question: nil, bytes: v1)
        var reads = 0
        f.host.install(authority: f.source) {
            reads += 1
            return saved
        }
        let idle = try f.exchange()
        expect("publication-closed", idle.1.weeklyRead == nil && reads == 0 && f.source.checks == 0)
        f.reader.permit?.asOfUTC -= 1
        f.open()
        let early = try f.exchange()
        expect("publication-604799", f.record.phase == .inProgress && f.cleared &&
               early.1.weeklyRead == nil && reads == 0)
        f.reader.permit?.asOfUTC += 1
        f.reader.weeklyChanged?()
        let first = try f.exchange()
        expect("publication-request", first.1.weeklyRead?.step == 0 && reads == 1)
        let answer = try f.exchange()
        expect("publication-ready", answer.0.weekly?.data == v1 && f.record.phase == .ready &&
               f.record.report?.summary.observed?.movedBytes == 1600 &&
               f.record.report?.summary.earned?.emptyDeltaBytes == nil)
        let continued = try f.exchange()
        expect("publication-once", reads == 1 && continued.0.weekly?.data == nil && f.source.reads == 0)
        f.record.close()
        try f.exchange()
        expect("publication-closed-again", reads == 1 && f.cleared && !f.host.hasPage)

        // A new question may reread that publication, not silently replace it
        // with a different, individually valid summary of the same period.
        f.open()
        try f.exchange()
        try f.exchange()
        expect("publication-reopens", f.record.phase == .ready && reads == 2)
        f.record.close()
        var fields = try JSONSerialization.jsonObject(with: v1) as! [String: Any]
        var observed = fields["observed"] as! [String: Any]
        observed["movedBytes"] = 1601
        fields["observed"] = observed
        let other = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        expect("publication-valid-control", CacheMetricSummary.read(other, fromUTC: saved.permit.fromUTC,
               asOfUTC: saved.permit.asOfUTC, current: { true })?.observed?.movedBytes == 1601)
        saved = WeeklyPublication(permit: saved.permit, question: nil, bytes: other)
        f.open()
        try f.exchange()
        let changed = try f.exchange()
        expect("publication-conflict", changed.0.weekly == nil && f.cleared && reads == 3)
        f.source.permit?.publication = UUID()
        f.reader.permit?.publication = f.source.permit!.publication
        saved = WeeklyPublication(permit: f.source.permit!, question: nil, bytes: other)
        f.reader.weeklyChanged?()
        try f.exchange()
        try f.exchange()
        expect("publication-new", f.record.report?.summary.observed?.movedBytes == 1601 && reads == 4)

        // Same canonical payload and week, independently saved metadata.
        for edit in ["device", "registration", "reader", "sharing", "selection", "connection",
                     "publication", "window", "period", "tag", "format", "absent", "wrong-bytes",
                     "revoked-during-read", "not-allowed", "other-project", "incomplete-week"] {
            let r = Round(v1, version: .v1, installed: false)
            r.phone.install(r.reader)
            var prior = r.source.permit!
            switch edit {
            case "device": prior.device = UUID()
            case "registration": prior.registration = UUID()
            case "reader": prior.reader = UUID()
            case "sharing": prior.sharing = UUID()
            case "selection": prior.selection = UUID()
            case "connection": prior.connection = UUID()
            case "publication": prior.publication = UUID()
            case "window": prior.window = WeeklyWindow(until: prior.window.deadline)
            case "period": prior.fromUTC -= 604_800
            case "tag": prior.registrationTag = "another-pair"
            case "format": prior.format = .v2
            case "not-allowed": r.source.permit = nil
            case "other-project": r.source.permit?.selection = UUID()
            case "incomplete-week": r.source.permit?.asOfUTC -= 1
            default: break
            }
            let original = WeeklyPublication(permit: prior, question: nil,
                                             bytes: edit == "wrong-bytes" ? samples["zero"]! : v1)
            var calls = 0
            r.host.install(authority: r.source) { [source = r.source] in
                calls += 1
                if edit == "revoked-during-read" { source.revoke() }
                return edit == "absent" ? nil : original
            }
            r.open()
            try r.exchange()
            let response = try r.exchange()
            let blocked = ["not-allowed", "other-project", "incomplete-week"].contains(edit)
            expect("publication-held-" + edit, response.0.weekly == nil && r.cleared &&
                   !r.host.hasPage && calls == (blocked ? 0 : 1))
        }

        let pending = Round(v1, version: .v1, installed: false)
        pending.phone.install(pending.reader)
        let bound = WeeklyPublication(permit: pending.source.permit!, question: nil, bytes: v1)
        pending.host.install(authority: pending.source) { bound }
        pending.open()
        try pending.exchange()
        expect("publication-queued", pending.host.hasPage)
        pending.source.revoke()
        expect("publication-cancelled", !pending.host.hasPage && pending.host.page(registration: pending.tag) == nil)
        try pending.exchange()
        expect("publication-discarded", pending.cleared && pending.record.question == nil)

        for name in ["swift-service", "zero", "missing-source", "wrong-id", "no-id", "not-selected"] {
            let r = Round(v1, installed: false)
            r.phone.install(r.reader)
            var published: WeeklyPublication?
            var loads = 0
            r.host.install(authority: r.source) {
                loads += 1
                return published
            }
            r.open()
            let id = r.record.question!.id
            r.reader.acceptedID = id
            r.source.acceptedID = name == "not-selected" ? UUID() : id
            published = WeeklyPublication(permit: r.source.permit!,
                                          question: name == "no-id" ? nil : (name == "wrong-id" ? UUID() : id),
                                          bytes: samples[name] ?? samples["zero"]!)
            try r.exchange()
            let delivered = try r.exchange()
            guard samples[name] != nil else {
                expect("publication-v2-held-" + name, r.cleared && !r.host.hasPage &&
                       loads == (name == "not-selected" ? 0 : 1))
                continue
            }
            let report = r.record.report
            let seconds: Int64? = name == "zero" ? 0 : (name == "swift-service" ? 17 : nil)
            expect("publication-v2-" + name, report != nil && report?.summary.spent?.iphoneSeconds == seconds &&
                   delivered.0.weekly?.data == samples[name] && loads == 1)
            r.record.toggle(seconds == nil ? .moved : .reviewTime, for: r.record.question!)
            expect("publication-open-" + name, !r.record.expanded.isEmpty)
            if name == "swift-service" {
                r.reader.permit?.selection = UUID()
                r.phone.check()
            } else if name == "zero" {
                r.source.revoke()
                r.reader.revoke()
            } else {
                r.phoneTag = "replacement"
                r.phone.check()
            }
            expect("publication-clear-" + name, r.cleared && r.record.question == nil)
            let late = r.phone.reply(to: delivered.0, continuous: true)
            let status = try r.returnStatus(r.status(), late, r.context)
            r.host.receive(status, registration: r.tag, interrupted: false)
            expect("publication-late-" + name, late == nil && r.cleared && loads == 1 && !r.host.hasPage)
        }
    }

    // The Mac refreshes the catalog between polls. An unchanged real selection
    // must keep the same question, including while the phone shows a detail.
    static func stableSelection(_ data: Data) throws {
        for route in [ConnectionRoute.usb, .wifi] {
            let suffix = "-" + route.rawValue
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let f = Round(data, route: route)
            f.phone.interrupt() // Discard the fixture's initial synthetic poll.
            var sharing = PhoneSharingKeeper(store: .init(folder: folder))
            var projects = ProjectReadingKeeper(store: .init(folder: folder))
            sharing.use(registration: f.tag)
            projects.use(registration: f.tag)
            let rows: [[String: Any]] = ["Alpha", "Bravo"].map { name in
                ["kind": "git", "id": "repo-" + name, "displayName": name,
                 "path": folder.appendingPathComponent(name).path,
                 "gitRemoteIdentity": ["canonicalKey": "example.test/team/" + name]]
            }
            let catalog = try JSONSerialization.data(withJSONObject: ["ok": true, "repos": rows])
            let entries = ProjectCatalog.parse(catalog)
            let ids = entries.map(\.project.id)
            expect("keeper-catalog" + suffix, ids.count == 2 && projects.update(catalog: entries))
            let answer = ProjectAnswer(question: projects.question!.id, reading: ids)
            expect("keeper-selected" + suffix, sharing.choose(.receive) && projects.receive(answer) == .saved)
            let choice = projects.question
            let revision = sharing.revision
            func frame() -> MacPoll {
                let rows = ProjectCatalog.parse(catalog)
                projects.update(catalog: rows)
                for row in rows {
                    let binding = OrcaWorkspaces.Binding(repoId: row.repoId!, projectId: row.project.id, setupId: "local")
                    guard projects.confirm(project: row.project.id, registration: binding.registrationKey) else { exit(2) }
                }
                let folders = projects.cacheFolders(in: rows)
                return MacPoll(metrics: f.poll().metrics, receipt: nil,
                               storage: .init(notice: nil, reply: nil, withheld: false),
                               phoneSharing: sharing.value, sharingRevision: sharing.revision,
                               sharingStopPending: sharing.stopRetryID != nil,
                               projectQuestion: projects.question, projectReceipt: projects.receipt,
                               cacheShared: folders.registration == f.tag && folders.paths.count == ids.count)
            }
            let closed = try f.exchange(frame())
            expect("keeper-closed" + suffix, closed.0.allowsWeekly && closed.1.weeklyRead == nil &&
                   f.reader.checks == 0 && f.source.reads == 0)
            f.open()
            let first = try f.exchange(frame())
            let shown = try f.exchange(frame())
            f.expand()
            let detail = f.record.expanded
            let retained = try f.exchange(frame())
            expect("keeper-stable-scope" + suffix, choice?.reading == ids &&
                   [closed, first, shown, retained].allSatisfy {
                       $0.0.projectQuestion == choice && $0.0.sharingRevision == revision
                   })
            expect("keeper-one-read" + suffix, first.1.weeklyRead?.step == 0 && shown.0.weekly?.data == data &&
                   retained.1.weeklyRead?.step == 2 && first.1.weeklyRead?.id == retained.1.weeklyRead?.id &&
                   f.record.phase == .ready && !detail.isEmpty && f.record.expanded == detail && f.source.reads == 1)
        }
    }

    static func consentChange(_ data: Data) throws {
        for route in [ConnectionRoute.usb, .wifi] {
            let suffix = "-" + route.rawValue
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let key = SessionCipher.makeKey()
            var sharing = PhoneSharingKeeper(store: .init(folder: folder))
            sharing.use(registration: VisitRegistration.tag(for: key))
            expect("initial-choice" + suffix, sharing.choose(.receive))
            let initial = sharing.revision
            let f = Round(data, route: route, key: key, revision: initial)
            try f.show()
            let original = f.record.question
            let old = f.poll()
            let late = try f.send(old.includingWeekly(f.host.page(registration: f.tag)), f.context)
            expect("same-scope-detail" + suffix, !f.record.expanded.isEmpty && late.weekly != nil)
            // Both switch changes take place between two authenticated polls.
            expect("stop-between-polls" + suffix, sharing.choose(.decline))
            f.host.interrupt()
            expect("receive-again" + suffix, sharing.choose(.receive))
            f.revision = sharing.revision
            let next = f.poll()
            expect("only-revision-changed" + suffix, next.sharingRevision != old.sharingRevision &&
                   next.phoneSharing == old.phoneSharing && next.projectQuestion == old.projectQuestion)
            let stopped = try f.exchange()
            expect("withdraw-expanded" + suffix, f.cleared && f.record.question == nil &&
                   stopped.1.weeklyRead == nil && f.source.reads == 1)
            f.record.close()
            f.open()
            let reopened = try f.exchange()
            expect("retire-on-revision" + suffix, reopened.1.weeklyRead == nil && f.record.question == nil &&
                   f.cleared && f.source.reads == 1)
            let delayed = f.phone.reply(to: late, continuous: true)
            expect("old-frame-no-return" + suffix, delayed == nil && f.record.question == nil && f.cleared)
            let stable = try f.exchange()
            expect("still-withdrawn" + suffix, stable.1.weeklyRead == nil && f.cleared && f.source.reads == 1)
            let renewed = UUID(), consent = UUID()
            for owner in [f.source, f.reader] {
                owner.permit?.sharing = consent
                owner.permit?.connection = renewed
                owner.permit?.window = WeeklyWindow(until: .now.advanced(by: .seconds(60)))
                owner.weeklyChanged?()
            }
            try f.exchange()
            try f.exchange()
            expect("independent-renewal" + suffix, f.record.phase == .ready && f.record.question != original &&
                   f.record.expanded.isEmpty && f.source.reads == 2)

            let early = Round(data, route: route, key: key, revision: initial)
            early.reader.permit?.asOfUTC -= 1
            early.open()
            early.record.toggle(.measurement, for: early.record.question!)
            expect("progress-before-new-choice" + suffix, early.record.phase == .inProgress &&
                   !early.record.expanded.isEmpty)
            early.revision = sharing.revision
            let held = try early.exchange()
            expect("withdraw-in-progress" + suffix, held.1.weeklyRead == nil && early.source.reads == 0 &&
                   early.cleared && early.record.question == nil && early.record.phase == .unavailable)

            let replacing = Round(data, route: route)
            try replacing.show()
            replacing.phoneTag = VisitRegistration.tag(for: SessionCipher.makeKey())
            replacing.reader.permit?.registrationTag = replacing.phoneTag!
            replacing.reader.weeklyChanged?()
            expect("replacement-before-next-frame" + suffix, replacing.cleared &&
                   replacing.record.question == nil && replacing.source.reads == 1)

            // Exercise the receiver even when its caller has not yet signalled a break.
            for change in ["project", "choice"] {
                let other = Round(data, route: route)
                other.open()
                try other.exchange()
                if change == "choice" { other.choice = UUID() }
                let packet = try other.exchange(other.poll(project: change == "project" ? "B" : "A"))
                expect("different-" + change + "-no-page" + suffix, packet.0.weekly?.data == data &&
                       packet.1.weeklyRead == nil && other.cleared && other.record.question == nil)
                other.record.close()
                other.open()
                let again = try other.exchange()
                expect("different-" + change + "-no-retry" + suffix, again.1.weeklyRead == nil &&
                       other.record.question == nil && other.source.reads == 1)
            }
        }
    }

    static func projectScope(_ data: Data) throws {
        let f = Round(data)
        f.open()
        try f.exchange()
        let stale = Round(data)
        stale.open()
        let query = stale.phone.reply(to: stale.poll(), continuous: true)
        let reply = try stale.returnStatus(stale.status(), query, stale.context)
        expect("plain-old-query", reply.weeklyRead != nil && reply.projectAnswer == nil)
        stale.host.receive(reply, registration: nil, interrupted: false)
        expect("recheck-before-read", stale.source.reads == 0 && !stale.host.hasPage)
        let frame = f.poll().includingWeekly(f.host.page(registration: f.tag))
        let encoded = try JSONEncoder().encode(frame)
        let base = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        for fault in ["independent-off", "no-cache", "no-project", "no-revision", "empty", "unknown", "paused", "unsaved", "stop"] {
            var fields = base
            fields["readGapShared"] = fault != "independent-off"
            var projects = fields["projectQuestion"] as! [String: Any]
            switch fault {
            case "no-revision": fields["sharingRevision"] = nil
            case "no-cache": fields["cacheShared"] = false
            case "empty": projects["reading"] = []
            case "unknown": projects["reading"] = ["B"]
            case "paused", "unsaved": projects[fault] = true
            case "stop": fields["sharingStopPending"] = true
            default: break
            }
            fields["projectQuestion"] = fault == "no-project" ? nil : projects
            let poll = try JSONDecoder().decode(MacPoll.self, from: JSONSerialization.data(withJSONObject: fields))
            let valid = fault == "independent-off"
            expect("project-gate-" + fault, poll.allowsWeekly == valid && (poll.weekly != nil) == valid &&
                   poll.receipt == frame.receipt && poll.sharingReceipt == frame.sharingReceipt)
        }
    }

    static func progress(_ data: Data) throws {
        for route in [ConnectionRoute.usb, .wifi] {
            let suffix = "-" + route.rawValue
            let f = Round(data, route: route)
            f.reader.permit?.asOfUTC -= 1
            f.reader.permit?.verifiedThroughUTC -= 1
            f.open()
            let early = try f.exchange()
            expect("verified-progress" + suffix, f.record.phase == .inProgress &&
                   f.record.visibleQuestion(from: f.phone) != nil && f.cleared)
            expect("no-early-read" + suffix, early.0.weekly == nil && early.1.weeklyRead == nil &&
                   !f.host.hasPage && f.source.reads == 0 && !f.reader.permit!.allows(f.tag))
            f.reader.permit?.asOfUTC += 1
            f.reader.permit?.verifiedThroughUTC += 1
            f.reader.weeklyChanged?()
            let complete = try f.exchange()
            expect("first-complete-read" + suffix, complete.1.weeklyRead?.step == 0 && f.source.reads == 1)
            try f.exchange()
            f.expand()
            expect("complete-evidence" + suffix, f.record.phase == .ready && !f.record.expanded.isEmpty)
            let stopped = try f.exchange(f.poll(shared: false))
            expect("no-project-no-details" + suffix, f.record.question == nil && f.cleared &&
                   stopped.0.weekly == nil && stopped.1.weeklyRead == nil && f.source.reads == 1)
        }

        for fault in ["revoke", "clock", "future", "overflow", "registration", "expired", "disconnect"] {
            let f = Round(data)
            f.reader.permit?.asOfUTC -= 1
            f.open()
            expect("starts-progress-" + fault, f.record.phase == .inProgress)
            f.record.toggle(.measurement, for: f.record.question!)
            switch fault {
            case "revoke": f.reader.revoke()
            case "clock": f.reader.permit?.asOfUTC = 1_893_455_999
            case "future": f.reader.permit?.verifiedThroughUTC -= 2
            case "overflow": f.reader.permit?.fromUTC = .max
            case "registration": f.phoneTag = "replacement"
            case "expired": f.reader.permit?.window.end()
            default: f.phone.interrupt()
            }
            f.phone.check()
            expect("cleared-progress-" + fault, f.record.question == nil && f.cleared &&
                   f.record.phase == .unavailable && f.source.reads == 0)
        }
    }

    static func interruptions(_ data: Data) throws {
        for route in [ConnectionRoute.usb, .wifi] {
            let suffix = "-" + route.rawValue
            let rig = Round(data, route: route)
            try rig.show()
            let old = rig.record.question
            let delayed = rig.poll().includingWeekly(rig.host.page(registration: rig.tag))
            let late = try rig.send(delayed, rig.context)
            rig.record.close()
            rig.open()
            let next = rig.record.question
            expect("reopen" + suffix, rig.cleared && next != nil && old?.id != next?.id)
            let nextRead = rig.phone.reply(to: late, continuous: true)
            expect("old-ignored" + suffix, rig.cleared && nextRead?.id == next?.id && nextRead?.step == 0)
            let request = try rig.returnStatus(rig.status(), nextRead, rig.context)
            rig.host.receive(request, registration: rig.tag, interrupted: false)
            try rig.exchange()
            expect("fresh-reopen" + suffix, rig.record.phase == .ready && rig.record.report?.question == next && rig.source.reads == 2)
            rig.expand()
            let afterLate = rig.phone.reply(to: late, continuous: true)
            expect("late-while-reading" + suffix, afterLate == nil && rig.cleared && rig.record.question == nil)
            try rig.exchange()
            expect("late-no-auto-retry" + suffix, rig.cleared && rig.source.reads == 2)

            let local = Round(data, route: route)
            try local.show()
            local.host.interrupt()
            local.record.close()
            local.open()
            let unverified = try local.exchange()
            expect("mac-old-window-after-reconnect" + suffix,
                   unverified.1.weeklyRead != nil && !local.host.hasPage && local.source.reads == 1)
            try local.exchange()
            expect("mac-interruption-clears-display" + suffix, local.cleared && local.record.question == nil)

            let changed = Round(data, route: route)
            try changed.show()
            let oldPermit = changed.reader.permit!
            let otherConnection = UUID()
            for owner in [changed.source, changed.reader] {
                owner.permit?.connection = otherConnection
                owner.permit?.window = WeeklyWindow(until: .now.advanced(by: .seconds(60)))
                owner.weeklyChanged?()
            }
            try changed.exchange()
            try changed.exchange()
            expect("different-generation" + suffix, changed.record.phase == .ready && changed.source.reads == 2)
            changed.expand()
            for owner in [changed.source, changed.reader] {
                owner.permit?.connection = oldPermit.connection
                owner.permit?.window = WeeklyWindow(until: .now.advanced(by: .seconds(60)))
                owner.weeklyChanged?()
            }
            let rollback = try changed.exchange()
            expect("no-reissued-old-generation" + suffix, rollback.1.weeklyRead == nil &&
                   changed.cleared && changed.record.question == nil && changed.source.reads == 2)
            let staleRequest = oldPermit.read(id: UUID(), step: 0, session: oldPermit.window)
            let returned = try changed.returnStatus(changed.status(), staleRequest, changed.context)
            changed.host.receive(returned, registration: changed.tag, interrupted: false)
            expect("host-retired-even-with-new-question" + suffix, returned.weeklyRead != nil &&
                   !changed.host.hasPage && changed.source.reads == 2)

            let lost = Round(data, route: route)
            try lost.show()
            let before = lost.record.question
            try lost.exchange(continuous: false, interrupted: true)
            expect("interrupted" + suffix, lost.cleared && !lost.host.hasPage && lost.record.question == nil)
            let stale = try lost.exchange()
            expect("old-window-after-reconnect" + suffix,
                   stale.1.weeklyRead == nil && lost.cleared && lost.source.reads == 1)
            let newConnection = UUID()
            for owner in [lost.source, lost.reader] {
                owner.permit?.connection = newConnection
                owner.permit?.window = WeeklyWindow(until: .now.advanced(by: .seconds(60)))
                owner.weeklyChanged?()
            }
            let resumed = try lost.exchange()
            expect("reconnected" + suffix, lost.cleared && resumed.1.weeklyRead?.step == 0 &&
                   resumed.1.weeklyRead?.id != before?.id)
            try lost.exchange()
            expect("new-read" + suffix, lost.record.phase == .ready && lost.source.reads == 2)
            lost.expand()
            lost.phone.interrupt()
            expect("inactive" + suffix, lost.cleared && lost.record.question == nil)

            for change in ["phone-revoke", "phone-register", "local-tag", "selection", "week", "reader", "format",
                           "owner-missing", "window-ended", "publication", "sharing", "device"] {
                let f = Round(data, route: route)
                try f.show()
                let old = f.record.question!
                switch change {
                case "phone-revoke": f.reader.revoke()
                case "phone-register": f.reader.permit?.registration = UUID()
                case "local-tag": f.phoneTag = nil
                case "selection": f.reader.permit?.selection = UUID()
                case "week": f.reader.permit?.fromUTC -= 604_800
                case "reader": f.reader.permit?.reader = UUID()
                case "format": f.reader.format = .v1
                case "owner-missing": f.phone.install(nil)
                case "window-ended": f.reader.permit?.window.end()
                case "publication": f.reader.permit?.publication = UUID()
                case "sharing": f.reader.permit?.sharing = UUID()
                default: f.reader.permit?.device = UUID()
                }
                f.phone.check()
                expect(change + suffix, f.cleared && f.record.visibleQuestion(from: f.phone) == nil)
                f.record.toggle(.reviewTime, for: old)
                expect(change + "-old-row" + suffix, f.cleared)
            }
            let pull = Round(data, route: route)
            try pull.show()
            pull.reader.revoke()
            expect("immediate-notify" + suffix, pull.cleared && pull.record.phase == .unavailable)

            let forward = Round(data, route: route)
            try forward.show()
            let oldQuestion = forward.record.question?.id
            forward.reader.permit?.publication = UUID()
            forward.reader.weeklyChanged?()
            expect("new-publication" + suffix, forward.cleared && forward.record.question?.id != oldQuestion)
            try forward.exchange()
            try forward.exchange()
            expect("unequal-publication" + suffix, forward.cleared && !forward.host.hasPage)

            for phase in ["before-seal", "after-ready"] {
                let f = Round(data, route: route)
                f.open()
                try f.exchange()
                if phase == "after-ready" {
                    try f.exchange()
                    f.expand()
                }
                let queued = f.poll().includingWeekly(f.host.page(registration: f.tag))
                f.source.revoke()
                expect(phase + "-revoked-mac" + suffix, !f.host.hasPage)
                let dropped = try f.send(queued, f.context)
                let noRead = f.phone.reply(to: dropped, continuous: true)
                expect(phase + "-not-sent" + suffix, dropped.weekly == nil && noRead == nil && f.cleared)
            }
            let queuedRead = Round(data, route: route)
            queuedRead.open()
            let first = queuedRead.phone.reply(to: queuedRead.poll(), continuous: true)
            queuedRead.record.close()
            let sent = try queuedRead.returnStatus(queuedRead.status(), first, queuedRead.context)
            expect("closed-before-status" + suffix, first != nil && sent.weeklyRead == nil)

            let stopped = Round(data, route: route)
            try stopped.show()
            try stopped.exchange(stopped.poll(shared: false))
            expect("cache-sharing-ended" + suffix, stopped.cleared && !stopped.host.hasPage)
            let withheld = Round(data, route: route)
            try withheld.show()
            try withheld.exchange(withheld.poll(withheld: true))
            expect("disk-withheld" + suffix, withheld.cleared && !withheld.host.hasPage)
        }
    }

    static func gate(_ data: Data) throws {
        let missing = Round(data, installed: false)
        missing.open()
        let empty = try missing.exchange()
        expect("uninstalled", missing.cleared && missing.record.question == nil && empty.1.weeklyRead == nil)
        let previous = Round(data)
        previous.host.install(nil)
        previous.open()
        try previous.exchange()
        try previous.exchange()
        try previous.exchange()
        expect("earlier-mac", previous.cleared && previous.record.question == nil && previous.source.reads == 0)

        for issue in ["different-week", "as-of", "device", "sharing", "reader", "registration", "selection", "publication",
                      "connection", "expired", "owner-clock", "format", "v1-owner", "mac-tag", "no-consent", "no-raw", "wrong-source",
                      "wrong-question", "same-second-future", "short-week", "overflow", "bytes-unknown", "bytes-trailing", "bytes-large"] {
            let f = Round(data)
            switch issue {
            case "different-week": f.source.permit?.fromUTC -= 604_800
            case "as-of": f.source.permit?.verifiedThroughUTC += 1; f.source.permit?.asOfUTC += 1
            case "device": f.source.permit?.device = UUID()
            case "sharing": f.source.permit?.sharing = UUID()
            case "reader": f.source.permit?.reader = UUID()
            case "registration": f.source.permit?.registration = UUID()
            case "selection": f.source.permit?.selection = UUID()
            case "publication": f.source.permit?.publication = UUID()
            case "connection": f.source.permit?.connection = UUID()
            case "expired": f.source.permit?.window.end()
            case "owner-clock": f.source.permit?.verifiedThroughUTC -= 1
            case "format": f.source.format = .v1
            case "v1-owner": f.source.permit?.format = .v1; f.source.format = .v1
            case "mac-tag": f.tag = "replacement"
            case "no-consent": f.source.permit = nil
            case "no-raw": f.source.bytes = nil
            case "wrong-source": f.source.substitute = f.reader.permit
            case "wrong-question": f.source.question = UUID()
            case "same-second-future": f.reader.permit?.verifiedThroughUTC -= 1
            case "short-week": f.reader.permit?.asOfUTC -= 1
            case "overflow": f.reader.permit?.fromUTC = .max
            case "bytes-unknown":
                var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                object["privatePath"] = "/not/a/real/folder"
                f.source.bytes = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
            case "bytes-trailing": f.source.bytes?.append(10)
            default: f.source.bytes = Data(repeating: 0, count: CacheMetricSummary.maximumBytes + 1)
            }
            f.open()
            try f.exchange()
            let reply = try f.exchange()
            expect("gate-" + issue, f.cleared && reply.0.weekly == nil && !f.host.hasPage)
            if !["no-raw", "wrong-source", "wrong-question", "bytes-unknown", "bytes-trailing", "bytes-large"].contains(issue) {
                expect("before-read-" + issue, f.source.reads == 0)
            }
        }

        let stopped = Round(data)
        stopped.source.onRead = { [weak stopped] in stopped?.source.revoke() }
        stopped.open()
        try stopped.exchange()
        let noPage = try stopped.exchange()
        expect("revoke-within-read", stopped.source.reads == 1 && stopped.cleared && noPage.0.weekly == nil)
        let swap = Round(data)
        swap.source.onRead = { [weak swap] in swap?.source.permit?.registration = UUID() }
        swap.open()
        try swap.exchange()
        expect("scope-shift-while-reading", swap.source.reads == 1 && !swap.host.hasPage)

        let otherVersion = Round(data, version: .v1)
        otherVersion.open()
        try otherVersion.exchange()
        try otherVersion.exchange()
        expect("v2-bytes-in-v1", otherVersion.cleared && otherVersion.source.reads == 1)
        let consent = Round(data)
        consent.reader.acceptedID = UUID()
        consent.open()
        try consent.exchange()
        expect("phone-selection-for-another-question", consent.source.reads == 0 && consent.cleared)
        let noVersion = Round(data)
        noVersion.source.format = nil
        noVersion.open()
        try noVersion.exchange()
        expect("host-format-missing", noVersion.source.reads == 0)

        let restart = Round(data)
        restart.open()
        let first = try restart.exchange(interrupted: true)
        expect("new-session-drops-first-status", first.1.weeklyRead != nil && restart.source.reads == 0 && !restart.host.hasPage)
        let repeated = Round(data)
        repeated.open()
        let original = try repeated.exchange()
        repeated.host.receive(original.1, registration: repeated.tag, interrupted: false)
        expect("mac-rejects-repeated-read", repeated.source.reads == 1 && !repeated.host.hasPage)
    }
    static func revocation(_ data: Data) throws {
        for route in [ConnectionRoute.usb, .wifi] {
            let suffix = "-" + route.rawValue
            let full = Round(data, route: route)
            full.open()
            try full.exchange()
            let prior = try full.send(full.poll().includingWeekly(full.host.page(registration: full.tag)), full.context)
            let oldID = full.record.question?.id
            full.record.close()
            full.open()
            let question = full.phone.reply(to: prior, continuous: true)
            expect("reopened-with-previous-full-response" + suffix, prior.weekly?.data == data &&
                   full.cleared && question?.id != oldID && question?.id == full.record.question?.id)
            let freshStatus = try full.returnStatus(full.status(), question, full.context)
            full.host.receive(freshStatus, registration: full.tag, interrupted: false)
            try full.exchange()
            full.expand()
            expect("second-sheet-only" + suffix, full.record.report?.question.id == question?.id && !full.cleared)
            let previousAgain = full.phone.reply(to: prior, continuous: true)
            expect("late-full-invalidated" + suffix, previousAgain == nil && full.cleared)

            let blocked = Round(data, route: route)
            blocked.open()
            let pending = blocked.phone.reply(to: blocked.poll(), continuous: true)
            let response = try blocked.returnStatus(blocked.status(), pending, blocked.context)
            let before = blocked.host.generation
            blocked.host.interrupt()
            blocked.host.receive(response, registration: blocked.tag, interrupted: before != blocked.host.generation)
            expect("queued-answer-after-interruption" + suffix, blocked.source.reads == 0 && !blocked.host.hasPage)

            let changed = Round(data, route: route)
            changed.open()
            try changed.exchange()
            let oldFrame = changed.host.page(registration: changed.tag)
            changed.source.permit?.window.end()
            let removed = try changed.send(changed.poll().includingWeekly(oldFrame), changed.context)
            expect("window-closed-before-main-actor-notification" + suffix, oldFrame != nil && removed.weekly == nil)
            let wrong = Round(data, route: route)
            wrong.open()
            try wrong.exchange()
            wrong.tag = "new"
            let denied = wrong.host.page(registration: wrong.tag)
            expect("registered-peer-replaced-before-send" + suffix, denied == nil && !wrong.host.hasPage)

            let offline = Round(data, route: route)
            try offline.show()
            let good = offline.reader.permit
            offline.reader.permit = nil
            let hidden = offline.record.visibleQuestion(from: offline.phone)
            offline.reader.permit = good
            offline.phone.check()
            expect("transient-authority-loss" + suffix, hidden == nil && offline.cleared &&
                   offline.record.visibleQuestion(from: offline.phone) == nil)

            let receipt = Round(data, route: route)
            try receipt.show()
            let current = receipt.host.page(registration: receipt.tag)!
            let grant = receipt.source.permit!
            let mixed = WeeklyPage(read: current.read, data: data, permit: grant, registration: receipt.tag)
            expect("no-second-payload" + suffix, current.read.step == 1 && mixed == nil)
            let opening = grant.read(id: UUID(), step: 0, session: WeeklyWindow(until: grant.window.deadline))
            expect("unconfirmed-construction" + suffix,
                   WeeklyPage(read: opening, data: data, permit: grant, registration: nil) == nil &&
                   WeeklyPage(read: opening, data: nil, permit: grant, registration: receipt.tag) == nil &&
                   WeeklyPage(read: opening, data: Data("{}".utf8), permit: grant, registration: receipt.tag) == nil)

            // A page with malformed data in an otherwise decodable Mac poll cannot be displayed.
            let unreadable = Round(data, route: route)
            unreadable.open()
            try unreadable.exchange()
            let valid = unreadable.poll().includingWeekly(unreadable.host.page(registration: unreadable.tag))
            var raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as! [String: Any]
            var bad = raw["weekly"] as! [String: Any]
            bad["data"] = Data("{}".utf8).base64EncodedString()
            raw["weekly"] = bad
            let malformed = try JSONDecoder().decode(MacPoll.self, from: JSONSerialization.data(withJSONObject: raw))
            let noQuery = unreadable.phone.reply(to: malformed, continuous: true)
            expect("phone-rechecks-summary" + suffix, noQuery == nil && unreadable.cleared && unreadable.record.question == nil)
        }
    }
    static func boundaries(_ data: Data) throws {
        // With the optional field present the envelope can be too large even
        // though the ordinary control message fits. Keep the actual sealed bytes.
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let overhead = try Wire.encode("").count - Wire.headerLength
        let maximum = String(repeating: "a", count: Wire.maximumBodyLength - overhead)
        let full = try Wire.encode(maximum)
        expect("exact-wire-limit", full.count == Wire.maximumBodyLength + Wire.headerLength)
        expect("one-over-limit", (try? Wire.encode(maximum + "a")) == nil)
        expect("summary-ceiling", CacheMetricSummary.maximumBytes == 1_024)

        for route in [ConnectionRoute.usb, .wifi] {
            let suffix = "-" + route.rawValue
            let rig = Round(data, route: route)
            rig.open()
            let start = try rig.exchange()
            let page = rig.host.page(registration: rig.tag)!
            let wire = try encoder.encode(page)
            let query = try encoder.encode(start.1.weeklyRead!)
            let body = try JSONSerialization.jsonObject(with: wire) as! [String: Any]
            let fields = try JSONSerialization.jsonObject(with: query) as! [String: Any]
            expect("only-summary" + suffix, Set(body.keys) == ["data", "read"] &&
                   Set(fields.keys) == ["binding", "id", "step"])
            let local = rig.reader.permit!
            let names = [local.device, local.registration, local.reader, local.sharing, local.selection,
                         local.connection, local.publication].map(\.uuidString) + [local.name!, local.registrationTag]
            expect("identity-local" + suffix, names.allSatisfy { !String(decoding: wire, as: UTF8.self).contains($0) })
            expect("old-frame-cannot-forward" + suffix,
                   rig.poll().includingWeekly(try decoder.decode(WeeklyPage.self, from: wire)).weekly == nil)

            let basePad = 11_880 - (try encoder.encode(rig.poll()).count)
            let padded = rig.poll(pad: basePad)
            let large = try rig.send(padded.includingWeekly(page), rig.context)
            expect("poll-size-fallback" + suffix, large == padded && large.weekly == nil)
            let stopped = rig.phone.reply(to: large, continuous: true)
            expect("missing-summary-stops" + suffix, stopped == nil && rig.cleared && rig.record.question == nil)

            let outgoing = Round(data, route: route)
            outgoing.open()
            let statusPad = 11_975 - (try encoder.encode(outgoing.status()).count)
            let status = outgoing.status(pad: statusPad)
            let question = outgoing.phone.reply(to: outgoing.poll(), continuous: true)
            let preserved = try outgoing.returnStatus(status, question, outgoing.context)
            expect("status-size-fallback" + suffix, question != nil && preserved == status && preserved.weeklyRead == nil)
            FileHandle.standardError.write(Data("preserved \(route.rawValue) poll=\(rig.macBytes) status=\(outgoing.phoneBytes) limit=\(Wire.maximumBodyLength)\n".utf8))
            expect("omitted-ends-question" + suffix, outgoing.cleared && outgoing.record.question == nil)

            for choice in ["sharing", "project"] {
                let f = Round(data, route: route)
                f.open()
                let reply = choice == "sharing" ? f.status(sharing: .init(choice: .decline))
                            : f.status(projects: .init(question: UUID(), reading: []))
                let result = try f.exchange(nil, reply)
                expect(choice + "-priority" + suffix, result.1 == reply && f.cleared && f.source.reads == 0)
            }

            // Decode faults in the extension do not invalidate any ordinary field.
            var document = try JSONSerialization.jsonObject(with: encoder.encode(padded)) as! [String: Any]
            document["weekly"] = "another-version"
            let badPage = try decoder.decode(MacPoll.self, from: JSONSerialization.data(withJSONObject: document))
            expect("malformed-page" + suffix, badPage == padded)
            var payload = try JSONSerialization.jsonObject(with: encoder.encode(start.1)) as! [String: Any]
            payload["weeklyRead"] = 9
            let badRead = try decoder.decode(PhoneStatus.self, from: JSONSerialization.data(withJSONObject: payload))
            expect("malformed-query" + suffix, badRead.weeklyRead == nil && badRead.action == start.1.action &&
                   badRead.cacheAnswer == start.1.cacheAnswer && badRead.cacheReturn == start.1.cacheReturn)
            for field in ["sharingAnswer", "projectAnswer"] {
                payload["weeklyRead"] = fields
                payload[field] = "unsupported-later-choice"
                let changed = try decoder.decode(PhoneStatus.self, from: JSONSerialization.data(withJSONObject: payload))
                expect("unknown-" + field + suffix, changed.weeklyRead == nil && changed.action == start.1.action)
                payload[field] = nil
            }

            let user = Round(data, route: route)
            user.open()
            let read = user.phone.reply(to: user.poll(), continuous: true)
            let answerData = try JSONSerialization.data(withJSONObject: ["choice": "reject", "revision": 1,
                               "proposal": UUID().uuidString, "explicit": true, "id": UUID().uuidString])
            let gap = try decoder.decode(ReadGapAnswer.self, from: answerData)
            let answer = PhoneStatus(action: .init(action: .openFolder), keepAwakeStop: UUID(),
                                     cacheAnswer: .init(offer: UUID(), target: "sample", revision: 1, approve: true),
                                     readGapAnswer: gap)
            let delivered = try user.returnStatus(answer, read, user.context)
            expect("independent-decisions" + suffix, delivered.readGapAnswer == gap && delivered.weeklyRead == read &&
                   delivered.cacheAnswer == answer.cacheAnswer && delivered.keepAwakeStop == answer.keepAwakeStop &&
                   delivered.action == answer.action)
        }
    }
}
