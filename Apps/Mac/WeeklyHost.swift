import Foundation
import MacLoungeKit

/// The installation supplies an already confirmed local snapshot. The question
/// must be bound to the same publication and selected format by the owner.
@MainActor protocol WeeklyMacOwner: WeeklyOwner {
    func confirmedSummary(for question: UUID) -> WeeklyConfirmation?
}

struct WeeklyConfirmation {
    let question: UUID
    let permit: WeeklyPermit
    let bytes: Data
}

@MainActor final class WeeklyHost {
    private struct Pending {
        let permit: WeeklyPermit
        let window: WeeklyWindow
        let read: WeeklyRead
        var data: Data?
    }

    private var owner: WeeklyMacOwner?
    private var pending: Pending?
    private var connection: UUID?
    private var retired = Set<UUID>()
    private var opened = Set<UUID>()
    private(set) var generation = UUID()

    var hasPage: Bool { pending != nil }

    func install(_ source: WeeklyMacOwner?) {
        owner?.weeklyChanged = nil
        interrupt()
        owner = source
        source?.weeklyChanged = { [weak self] in self?.clear() }
    }

    // A closed sheet can open again. A broken authenticated session needs
    // a newly verified connection generation, even if its old window is live.
    func interrupt() {
        if let connection { retired.insert(connection) }
        connection = nil
        clear()
    }

    private func clear() {
        generation = UUID()
        pending?.window.end()
        pending = nil
    }

    private func current(_ item: Pending, registration: String?) -> Bool {
        guard let owner, item.window.current, item.permit.allows(registration),
              owner.selectedFormat(for: item.read.id) == item.permit.format,
              owner.verifiedWeek() == item.permit else { return false }
        return item.window.current && item.permit.allows(registration) && pending?.window === item.window
    }

    /// Called after authentication and after applying any simultaneous sharing change.
    func receive(_ status: PhoneStatus, registration: String?, interrupted: Bool) {
        guard !interrupted else { interrupt(); return }
        let epoch = generation
        guard let registration, status.sharingAnswer == nil, status.projectAnswer == nil,
              let request = status.weeklyRead, let owner, let permit = owner.verifiedWeek(),
              generation == epoch, !retired.contains(permit.connection), permit.allows(registration) else {
            if pending != nil { clear() }
            return
        }
        let ticket = WeeklyWindow(until: permit.window.deadline)
        let read = permit.read(id: request.id, step: request.step, session: ticket)
        guard read == request else { clear(); return }

        if connection != permit.connection {
            if let connection { retired.insert(connection) }
            connection = permit.connection
            opened.removeAll()
        }
        if read.step == 0 {
            guard opened.insert(read.id).inserted else { clear(); return }
        } else {
            guard let previous = pending, previous.window.current, previous.permit == permit,
                  previous.read.id == read.id, previous.read.step < .max,
                  previous.read.step + 1 == read.step else { clear(); return }
        }
        clear()
        let item = Pending(permit: permit, window: ticket, read: read)
        pending = item
        guard current(item, registration: registration) else { clear(); return }
        guard read.step == 0 else { return }

        guard let summary = owner.confirmedSummary(for: read.id),
              summary.question == read.id, summary.permit == permit,
              CacheMetricSummary.read(summary.bytes, fromUTC: permit.fromUTC, asOfUTC: permit.asOfUTC,
                                      format: permit.format, current: { self.current(item, registration: registration) }) != nil,
              current(item, registration: registration) else { clear(); return }
        pending?.data = summary.bytes
    }

    /// Recheck on the main actor after the phone's challenge arrives, on both routes.
    func page(registration: String?) -> WeeklyPage? {
        guard let item = pending else { return nil }
        guard current(item, registration: registration), (item.read.step == 0) == (item.data != nil) else {
            clear()
            return nil
        }
        return WeeklyPage(read: item.read, data: item.data, permit: item.permit, registration: registration)
    }
}
