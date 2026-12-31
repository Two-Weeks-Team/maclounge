import CryptoKit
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

/// A confirmed local publication, never decoded from an incoming request.
/// Its original permit must come from the publisher, not from the live lookup.
struct WeeklyPublication {
    let permit: WeeklyPermit
    let question: UUID?
    let bytes: Data
}

@MainActor final class WeeklyHost {
    private struct Pending {
        let permit: WeeklyPermit
        let window: WeeklyWindow
        let read: WeeklyRead
        var data: Data?
    }

    private var owner: WeeklyOwner?
    private var confirm: (@MainActor (UUID) -> WeeklyConfirmation?)?
    // Only locally verified publication IDs enter this map. Keep no figures
    // across reads, but don't accept a different body on reopening the same ID.
    private var fingerprints = [UUID: SHA256.Digest]()
    private var pending: Pending?
    private var connection: UUID?
    private var retired = Set<UUID>()
    private var opened = Set<UUID>()
    private(set) var generation = UUID()

    var hasPage: Bool { pending != nil }

    func install(_ source: WeeklyMacOwner?) {
        bind(source) { id in source?.confirmedSummary(for: id) }
    }

    /// Open only the installation's independently confirmed publication, on
    /// step zero. Neither the question nor a peer-supplied scope reaches load.
    func install(authority: WeeklyOwner, load: @escaping @MainActor () -> WeeklyPublication?) {
        bind(authority) { id in
            guard let saved = load(),
                  saved.question == id || (saved.question == nil && saved.permit.format == .v1)
            else { return nil }
            // Only v1 can predate the question. v2 needs its original confirmation.
            return WeeklyConfirmation(question: id, permit: saved.permit, bytes: saved.bytes)
        }
    }

    private func bind(_ source: WeeklyOwner?, read: @escaping @MainActor (UUID) -> WeeklyConfirmation?) {
        owner?.weeklyChanged = nil
        interrupt()
        owner = source
        confirm = read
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

        guard let summary = confirm?(read.id),
              summary.question == read.id, summary.permit == permit,
              CacheMetricSummary.read(summary.bytes, fromUTC: permit.fromUTC, asOfUTC: permit.asOfUTC,
                                      format: permit.format, current: { self.current(item, registration: registration) }) != nil,
              current(item, registration: registration) else { clear(); return }
        let digest = SHA256.hash(data: summary.bytes)
        if let prior = fingerprints[permit.publication], prior != digest { clear(); return }
        fingerprints[permit.publication] = digest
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
