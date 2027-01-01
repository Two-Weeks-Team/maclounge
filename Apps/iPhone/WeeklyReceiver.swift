import Foundation
import MacLoungeKit

private extension WeeklyPermit {
    var access: WeeklyAccess {
        .init(device: device, registration: registration, reader: reader, sharing: sharing,
              selection: selection, connection: connection, publication: publication,
              name: name, zone: zone, fromUTC: fromUTC, asOfUTC: asOfUTC,
              deadline: window.deadline, format: format)
    }
}

/// One visible WeeklyRecord is the only consumer. Closing it ends the read even
/// if another sheet opens on the same authenticated connection immediately.
@MainActor final class WeeklyReceiver: WeeklySource {
    private final class Pending {
        let question: WeeklyQuestion
        let permit: WeeklyPermit
        let window: WeeklyWindow
        let finish: @MainActor (WeeklyAnswer?) -> Void
        var expected: WeeklyRead?

        init(_ question: WeeklyQuestion, _ permit: WeeklyPermit,
             _ finish: @escaping @MainActor (WeeklyAnswer?) -> Void) {
            self.question = question
            self.permit = permit
            self.window = WeeklyWindow(until: permit.window.deadline)
            self.finish = finish
        }
    }

    // Continuity can veto a read, never grant one. A stop and re-enable
    // between polls can leave the visible choice unchanged but change the revision.
    private struct Scope: Equatable {
        let registration: String
        let sharingRevision: UUID
        let projectChoice: UUID
        let reading: [String]
    }

    private let registration: @MainActor () -> String?
    private var owner: WeeklyOwner?
    private var pending: Pending?
    private var progress: WeeklyPermit?
    private var scope: Scope?
    private var connection: UUID?
    private var retired = Set<UUID>()
    private var held = false
    private var generation = UUID()
    var changed: (@MainActor () -> Void)? {
        didSet { clear() }
    }

    init(registration: @escaping @MainActor () -> String?) { self.registration = registration }

    func install(_ source: WeeklyOwner?) {
        owner?.weeklyChanged = nil
        owner = source
        source?.weeklyChanged = { [weak self] in self?.refresh() }
        refresh()
    }

    private func clear() {
        generation = UUID()
        pending?.window.end()
        pending = nil
        progress = nil
        held = false
    }

    private func refresh() {
        clear()
        changed?()
    }

    func interrupt() {
        guard scope != nil || pending != nil else { return }
        if let connection { retired.insert(connection) }
        connection = nil
        scope = nil
        refresh()
    }

    private func hold() {
        clear()
        held = true
        changed?()
    }

    private func permission(periodOnly: Bool = false) -> WeeklyPermit? {
        let epoch = generation
        guard changed != nil, let scope, !held, let tag = registration(), tag == scope.registration,
              let owner, let permit = owner.verifiedWeek(),
              (periodOnly ? permit.allowsPeriod(tag) : permit.allows(tag)), registration() == tag,
              generation == epoch, !retired.contains(permit.connection) else { return nil }
        if connection != permit.connection {
            if let connection { retired.insert(connection) }
            connection = permit.connection
        }
        return permit
    }

    private func current(_ item: Pending) -> Bool {
        guard item === pending, item.window.current, let owner,
              owner.selectedFormat(for: item.question.id) == item.permit.format,
              permission() == item.permit else { return false }
        return item === pending && item.window.current
    }

    func access() -> WeeklyAccess? {
        guard let item = pending else {
            guard let permit = permission(periodOnly: true), progress == nil || progress == permit else { return nil }
            if !permit.allows(permit.registrationTag) { progress = permit }
            return permit.access
        }
        guard current(item) else {
            // Even a transient failed check retires this question before the
            // next poll. The next tick or owner notification clears the sheet.
            item.window.end()
            return nil
        }
        return item.question.access
    }

    func read(_ question: WeeklyQuestion, completion: @escaping @MainActor (WeeklyAnswer?) -> Void) {
        guard let permit = permission(), permit.access == question.access else {
            completion(nil)
            return
        }
        pending?.window.end()
        let item = Pending(question, permit, completion)
        pending = item
        if !current(item), item === pending { hold() }
    }

    func check() {
        if let progress, permission(periodOnly: true) != progress, self.progress == progress {
            hold()
            return
        }
        if let item = pending, !current(item), item === pending { hold() }
    }

    /// A skipped, malformed, repeated or late authenticated poll must not leave
    /// previous numbers or an expanded row on screen. No retries on old peers.
    func reply(to poll: MacPoll, continuous: Bool) -> WeeklyRead? {
        guard continuous, poll.allowsWeekly, let tag = registration(),
              let revision = poll.sharingRevision, let projects = poll.projectQuestion else {
            interrupt()
            return nil
        }
        let next = Scope(registration: tag, sharingRevision: revision,
                         projectChoice: projects.id, reading: projects.reading)
        if let scope {
            guard scope == next else { interrupt(); return nil }
        } else {
            scope = next
            refresh()
        }
        guard let item = pending else { check(); return nil }
        guard current(item) else { if item === pending { hold() }; return nil }
        var step: UInt64 = 0
        if let expected = item.expected {
            guard let page = poll.weekly, page.read == expected, expected.step < .max,
                  (expected.step == 0) == (page.data != nil) else { hold(); return nil }
            if let bytes = page.data {
                let access = item.question.access
                guard CacheMetricSummary.read(bytes, fromUTC: access.fromUTC, asOfUTC: access.asOfUTC,
                                              format: access.format, current: { self.current(item) }) != nil else {
                    if item === pending { hold() }
                    return nil
                }
                item.finish(WeeklyAnswer(question: item.question, data: bytes, decision: nil))
            }
            step = expected.step + 1
        }
        guard current(item) else { if item === pending { hold() }; return nil }
        item.expected = item.permit.read(id: item.question.id, step: step, session: item.window)
        return item.expected
    }

    func omitted() {
        if pending != nil { hold() }
    }
}
