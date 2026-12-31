import Foundation
import MacLoungeKit
import Observation

/// A local binding supplied by the authenticated phone channel. Never infer it
/// from a summary. Rotate on replacement, including a same-device re-pairing.
struct WeeklyAccess: Equatable {
    var device, registration, reader, sharing, selection, connection, publication: UUID
    var name: String?
    var zone: TimeZone
    var fromUTC, asOfUTC: Int64
    var deadline: ContinuousClock.Instant
    /// The authenticated source pins the format both peers chose for this question.
    /// A new negotiation replaces the question, even for the same week.
    var format: CacheMetricSummary.Format = .v1

    var end: Int64? {
        let (end, overflow) = fromUTC.addingReportingOverflow(604_800)
        guard !overflow, fromUTC >= 0, asOfUTC >= fromUTC, asOfUTC < Int64.max else { return nil }
        return end
    }
}

/// A question belongs to one open sheet and a single authenticated read.
struct WeeklyQuestion: Equatable {
    let id = UUID()
    let access: WeeklyAccess
}

/// Optional independent C7 evidence for this exact comparison, never decoded
/// from the C8 summary or decided here.
struct WeeklyDecision: Equatable {
    enum Outcome { case waiting, restored, kept }
    let question: WeeklyQuestion
    let outcome: Outcome
    let original, trial: Int64
}

struct WeeklyAnswer {
    let question: WeeklyQuestion
    let data: Data
    let decision: WeeklyDecision?
}

/// Supply only a currently verified alias, period, device zone and access lifetime.
/// Report changes to authorization, evidence or connection immediately. Authenticate
/// the returned question and its scope on the transport before calling completion.
@MainActor protocol WeeklySource: AnyObject {
    var changed: (@MainActor () -> Void)? { get set }
    func access() -> WeeklyAccess?
    func read(_ question: WeeklyQuestion, completion: @escaping @MainActor (WeeklyAnswer?) -> Void)
}

@Observable @MainActor
final class WeeklyRecord {
    enum Phase { case unavailable, offline, inProgress, reading, missing, ready }
    private(set) var phase = Phase.unavailable
    private(set) var question: WeeklyQuestion?
    private(set) var report: WeeklyReport?
    private(set) var expanded = Set<WeeklyMeasure>()
    private var source: WeeklySource?
    @ObservationIgnored private var rejected: UUID?
    @ObservationIgnored private var received: Data?

    func connect(_ next: WeeklySource?, paired: Bool, live: Bool, active: Bool) {
        close()
        guard paired, active else { return }
        guard live else { phase = .offline; return }
        source = next
        next?.changed = { [weak self, weak next] in
            guard let self, let next, self.source === next else { return }
            self.reload()
        }
        reload()
    }

    func close() {
        source?.changed = nil
        source = nil
        clear()
    }

    private func clear() {
        phase = .unavailable
        question = nil
        discardFigures()
    }

    private func discardFigures() {
        report = nil
        received = nil
        expanded.removeAll()
    }

    func reload() {
        clear()
        guard let source, let access = source.access(), let end = access.end, access.deadline > .now else { return }
        let query = WeeklyQuestion(access: access)
        question = query
        guard access.asOfUTC >= end else { phase = .inProgress; return }
        phase = .reading
        source.read(query) { [weak self] answer in self?.receive(answer, for: query) }
    }

    private func current(_ query: WeeklyQuestion) -> Bool {
        // A failed check permanently invalidates this question, even if a
        // subsequent check sees the same permission again during this call.
        guard question == query, rejected != query.id else { return false }
        guard query.access.deadline > .now, source?.access() == query.access else {
            rejected = query.id
            return false
        }
        return question == query
    }

    private func receive(_ answer: WeeklyAnswer?, for query: WeeklyQuestion) {
        guard question == query else { return }
        // Repeated delivery of this exact reply is harmless. A different
        // reply for the same read invalidates both the figures and details.
        if phase == .ready {
            guard current(query) else { if question == query { clear() }; return }
            if answer?.question != query || answer?.data != received || answer?.decision != report?.decision {
                discardFigures()
                phase = .missing
            }
            return
        }
        guard phase == .reading else { return }
        guard let answer, answer.question == query,
              let summary = CacheMetricSummary.read(answer.data, fromUTC: query.access.fromUTC,
                                                     asOfUTC: query.access.asOfUTC, format: query.access.format,
                                                     current: { current(query) }) else {
            guard question == query else { return }
            if current(query) { phase = .missing } else { clear() }
            return
        }
        guard current(query) else { if question == query { clear() }; return }
        let rule = answer.decision.flatMap { note in
            note.question == query && note.original > 0 && note.trial > 0 && note.trial != note.original ? note : nil
        }
        received = answer.data
        report = WeeklyReport(question: query, summary: summary, decision: rule)
        phase = .ready
    }

    func visibleQuestion(from owner: WeeklySource?) -> WeeklyQuestion? {
        guard let question, owner === source, current(question) else { return nil }
        return question
    }

    func toggle(_ measure: WeeklyMeasure, for query: WeeklyQuestion) {
        guard question == query else { return }
        guard current(query) else { clear(); return }
        if !expanded.insert(measure).inserted { expanded.remove(measure) }
    }

    func waitForExpiry() async {
        guard let query = question else { return }
        do { try await Task.sleep(until: query.access.deadline, clock: .continuous) } catch { return }
        guard !Task.isCancelled, question == query else { return }
        clear()
    }
}

enum WeeklyMeasure: String {
    case space, citations, requests, input, reviewTime, outcomes, declined, regenerated, moved, measurement, rule
}

struct WeeklyLine: Identifiable, Equatable {
    let id: WeeklyMeasure
    let title, value, caption, evidence: String
    var spokenValue: String? = nil

    var accessibilityLabel: String { "\(title), \(spoken), \(caption)" }

    // Prefer a full-size exact integer. Narrow layouts may wrap at grouping
    // separators, keeping the last digits and the unit together.
    var wrappingValue: String {
        var text = ""
        for character in value {
            text.append(character == " " ? "\u{00A0}" : character)
            if ",.\u{202F}\u{00A0}٬".contains(character) { text.append("\u{200B}") }
        }
        return text
    }

    var spoken: String {
        if let spokenValue { return spokenValue }
        guard value.hasSuffix(" B") else { return value }
        let number = String(value.dropLast(2))
        let signed = number.replacingOccurrences(of: "+", with: "plus ").replacingOccurrences(of: "−", with: "minus ")
        let unit = ["1", "+1", "−1"].contains(number) ? "byte" : "bytes"
        return "\(signed) \(unit)"
    }
}

struct WeeklyReport: Equatable {
    let question: WeeklyQuestion
    let summary: CacheMetricSummary
    let decision: WeeklyDecision?

    func rows(_ locale: Locale) -> [WeeklyLine] {
        func number(_ n: Int64) -> String { n.formatted(.number.locale(locale)) }
        func count(_ n: Int64, _ name: String) -> String { "\(number(n)) \(name)\(n == 1 ? "" : "s")" }
        var rows = [WeeklyLine]()
        let observed = summary.observed
        if let change = summary.earned?.emptyDeltaBytes, let samples = observed?.emptyings {
            let sign = change > 0 ? "+" : change < 0 ? "−" : ""
            let value = sign + change.magnitude.formatted(.number.locale(locale)) + " B"
            let effect = change == 0 ? "was unchanged" : change > 0 ? "increased" : "decreased"
            rows.append(.init(id: .space, title: "Space change", value: value, caption: "After removal",
                              evidence: "Free space \(effect) across \(count(samples, "approved removal")) from the Trash. Your Mac compared the same volume before and after each removal. Other disk activity can affect the reading."))
        }
        if let total = observed?.checkedProposals, let cited = summary.earned?.citingProposals {
            rows.append(.init(id: .citations, title: "Prior work cited", value: number(cited),
                              caption: "of \(count(total, "suggestion")) checked",
                              evidence: "Your Mac matched references to previous work against the original records. A suggestion counts once even if it cited several results."))
        }
        if let attempts = summary.spent?.modelRequests {
            let missing = summary.spent?.modelInputBytes == nil ? " The total input size is unavailable." : ""
            rows.append(.init(id: .requests, title: "Model requests", value: number(attempts), caption: "Total attempts",
                              evidence: "Your Mac’s model log counts each attempt, including retries and requests with no reply." + missing))
            if let bytes = summary.spent?.modelInputBytes {
                rows.append(.init(id: .input, title: "Input size", value: "\(number(bytes)) B",
                                  caption: "Across \(count(attempts, "request"))",
                                  evidence: "The request log measures the bytes sent as input. It gives no price or token count."))
            }
        }
        let spent = summary.spent
        if let seconds = spent?.iphoneSeconds, let answers = observed?.confirmedChoices {
            let caption = seconds == 0 ? "Shown and saved in the same second" : "Across \(count(answers, "saved answer"))"
            rows.append(.init(id: .reviewTime, title: "Review time", value: "\(number(seconds)) s",
                              caption: caption,
                              evidence: "Each interval starts when a suggestion first appears on this iPhone and ends when your answer is first saved. Your Mac confirmed \(count(answers, "answer")). The total uses whole seconds.",
                              spokenValue: count(seconds, "second")))
        }

        let combined = spent?.badProposalsObserved
        if let declined = spent?.rejectedProposals, let answered = observed?.answeredProposals {
            let declines = "You declined \(number(declined)) of \(count(answered, "suggestion")) with saved answers. Only explicit declines confirmed by your Mac count."
            let missing = spent?.iphoneSeconds == nil
                ? " Review time is unavailable because some display or save times could not be verified to the second." : ""
            if let combined, let rebuilt = spent?.regeneratedProposals, let moves = observed?.mature24h {
                // The reader has checked both bounds. Avoid adding two Int64 counts.
                let overlap = declined - (combined - rebuilt)
                let rebuilds = "Across \(count(moves, "checked move")), the cache was rebuilt within 24 hours for \(count(rebuilt, "suggestion"))."
                let both = overlap == 0 ? "The groups did not overlap."
                    : "\(count(overlap, "suggestion")) \(overlap == 1 ? "appears" : "appear") in both groups. Each counts once."
                rows.append(.init(id: .outcomes, title: "Declines or rebuilds", value: number(combined),
                                  caption: "Distinct suggestions", evidence: "\(declines) \(rebuilds) \(both)\(missing)"))
            } else {
                let separate = spent?.regeneratedProposals == nil ? ""
                    : " Declines and rebuilds can overlap. A combined count is unavailable."
                rows.append(.init(id: .declined, title: "Suggestions declined", value: number(declined),
                                  caption: "Of \(number(answered)) answered",
                                  evidence: declines + " Repeated answers count once." + separate + missing))
            }
        }
        if combined == nil, let mature = observed?.mature24h, let rebuilt = spent?.regeneratedProposals {
            rows.append(.init(id: .regenerated, title: "Suggestions with rebuilds", value: number(rebuilt),
                              caption: "Across \(count(mature, "checked move"))",
                              evidence: "Your Mac counted each suggestion once if the cache was created again within 24 hours of the move. Putting a folder back is a separate action. Only complete observations are included."))
        }
        if let bytes = observed?.movedBytes, let moves = observed?.moves {
            var note = "The receipts cover \(count(moves, "move")). Files in the Trash still occupy space."
            if let pending = observed?.pending24h { note += " The 24-hour check is pending for \(count(pending, "move"))." }
            if let unknown = observed?.unknown24h { note += " For \(count(unknown, "move")), whether the cache came back within 24 hours is unverified." }
            var caption = count(moves, "move")
            if let pending = observed?.pending24h { caption += " · \(count(pending, "24-hour check")) pending" }
            if let unknown = observed?.unknown24h { caption += " · \(count(unknown, "24-hour outcome")) unverified" }
            rows.append(.init(id: .moved, title: "Moved to Trash", value: "\(number(bytes)) B",
                              caption: caption, evidence: note))
        }
        return rows
    }
}

struct WeeklyPeriod {
    let short, start, end, checked, zone: String
    let complete, atEnd: Bool

    init?(_ access: WeeklyAccess, locale: Locale) {
        guard let until = access.end else { return nil }
        complete = access.asOfUTC >= until
        atEnd = access.asOfUTC == until
        zone = access.zone.identifier
        let format = DateFormatter()
        format.locale = locale
        format.timeZone = access.zone
        format.setLocalizedDateFormatFromTemplate("yMMMdjmmss")
        func instant(_ seconds: Int64) -> String {
            // Never round a ledger second into a different instant.
            guard seconds < 253_402_300_800 else { return "UTC second \(seconds)" }
            let date = Date(timeIntervalSince1970: Double(seconds))
            let offset = access.zone.secondsFromGMT(for: date)
            let sign = offset < 0 ? "−" : "+"
            let delta = String(format: "%02d:%02d", abs(offset) / 3600, (abs(offset) % 3600) / 60)
            return "\(format.string(from: date)) (UTC\(sign)\(delta))"
        }
        start = instant(access.fromUTC)
        end = instant(until)
        checked = instant(access.asOfUTC)
        if until < 253_402_300_800 {
            let dates = DateIntervalFormatter()
            dates.locale = locale
            dates.timeZone = access.zone
            dates.dateTemplate = "MMMd"
            // The compact label covers only calendar dates with included seconds.
            // The detail keeps the original, exclusive end instant.
            short = dates.string(from: Date(timeIntervalSince1970: Double(access.fromUTC)),
                                 to: Date(timeIntervalSince1970: Double(until - 1)))
        } else { short = "Measurement times" }
    }
}

struct WeeklyComparison {
    let results, usage: [WeeklyLine]
    let moves: WeeklyLine?
    let sideBySide, showsArt: Bool

    init(_ rows: [WeeklyLine], width: Double, largeType: Bool) {
        results = rows.filter { $0.id == .space || $0.id == .citations }
        usage = rows.filter { [.requests, .input, .reviewTime, .outcomes, .declined, .regenerated].contains($0.id) }
        moves = rows.first { $0.id == .moved }
        showsArt = width > 352 && !largeType && !rows.isEmpty
        let hasDecisions = usage.contains { [.reviewTime, .outcomes, .declined].contains($0.id) }
        sideBySide = showsArt && (!hasDecisions || width > 390) && !results.isEmpty && !usage.isEmpty &&
            !(results + usage).contains { $0.value.count > 10 }
    }
}
