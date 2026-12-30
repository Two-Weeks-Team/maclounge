import SwiftUI

struct WeeklyReviewPage: View {
    @ObservedObject var link: PhoneLink
    let source: WeeklySource?
    let reduceMotion: Bool
    #if DEBUG
    @State private var preview = WeeklyPreviewSource.load()
    #endif

    var body: some View {
        #if DEBUG
        if let preview {
            WeeklySheet(source: preview, paired: preview.paired, live: preview.live, reduceMotion: preview.reduced)
        } else {
            sheet
        }
        #else
        sheet
        #endif
    }

    private var sheet: some View {
        WeeklySheet(source: source, paired: link.isPaired, live: link.status == .live, reduceMotion: reduceMotion)
    }
}

private struct WeeklySheet: View {
    let source: WeeklySource?
    let paired, live, reduceMotion: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.locale) private var locale
    @State private var record = WeeklyRecord()

    private struct Connection: Equatable {
        let source: ObjectIdentifier?
        let paired, live, active: Bool
    }

    var body: some View {
        let connection = Connection(source: source.map(ObjectIdentifier.init), paired: paired, live: live,
                                    active: phase == .active)
        GeometryReader { box in
            ScrollView {
                if paired, live, connection.active, let query = record.visibleQuestion(from: source),
                   let period = WeeklyPeriod(query.access, locale: locale) {
                    let rows = record.report?.rows(locale) ?? []
                    VStack(spacing: 16) {
                        device(query.access, period)
                        let layout = WeeklyComparison(rows, width: box.size.width, largeType: textSize > .large)
                        VStack(spacing: 0) {
                            banner(period, art: layout.showsArt)
                            if record.report != nil {
                                comparison(layout, query: query)
                                if let moved = layout.moves {
                                    Divider()
                                    metric(moved, query: query).padding(.horizontal, 16)
                                        .accessibilityElement(children: .contain)
                                }
                                if let decision = record.report?.decision {
                                    Divider()
                                    trial(decision).padding(.horizontal, 16)
                                        .accessibilityElement(children: .contain)
                                }
                            } else {
                                placeholder(record.phase)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
                        .printed(LoungeStyle.surface, radius: 25)
                        times(period, query: query)
                            .accessibilityElement(children: .contain)
                    }
                    .id(query.id)
                    .padding(.horizontal, 16).padding(.vertical, 14)
                } else {
                    unavailable(paired && !live ? .offline : .unavailable, width: box.size.width)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("weekly-record")
        }
        .foregroundStyle(LoungeStyle.text)
        .fontDesign(.rounded)
        .background(LoungeStyle.page.ignoresSafeArea())
        .onChange(of: connection, initial: true) { _, state in
            record.connect(source, paired: state.paired, live: state.live, active: state.active)
        }
        .task(id: record.question?.id) { await record.waitForExpiry() }
        .onDisappear { record.close() }
    }

    private func unavailable(_ state: WeeklyRecord.Phase, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            header("Your week in review", art: width > 352 && textSize <= .large)
            placeholder(state)
        }
        .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
        .printed(LoungeStyle.surface, radius: 25)
        .padding(16)
    }

    private func device(_ access: WeeklyAccess, _ period: WeeklyPeriod) -> some View {
        let alias = access.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = alias.flatMap { $0.isEmpty ? nil : $0 } ?? "Your Mac"
        return ViewThatFits(in: .horizontal) {
            HStack {
                Label(name, systemImage: "laptopcomputer").fixedSize()
                Spacer()
                if period.complete { periodLabel.fixedSize() }
            }
            VStack(alignment: .leading, spacing: 8) {
                Label(name, systemImage: "laptopcomputer")
                if period.complete { periodLabel }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline.weight(.semibold))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("weekly-device")
    }

    private var periodLabel: some View {
        Text("7 days")
            .foregroundStyle(LoungeStyle.muted)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(LoungeStyle.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(LoungeStyle.muted.opacity(0.35)))
    }

    private func banner(_ period: WeeklyPeriod, art: Bool) -> some View {
        header(period.complete ? "What changed?" : "Week in progress", art: art, dates: period.short,
               showCalendar: period.complete)
    }

    private func header(_ title: String, art: Bool, dates: String? = nil, showCalendar: Bool = true) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                if let dates {
                    HStack(spacing: 6) {
                        if showCalendar { Image(systemName: "calendar").accessibilityHidden(true) }
                        Text(dates)
                    }
                        .font(.subheadline.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .printed(LoungeStyle.paper, radius: 18, depth: 0)
                }
                Text(title)
                    .font(.system(.title, design: .rounded, weight: .heavy))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.vertical, 22).padding(.leading, 16).padding(.trailing, art ? 0 : 16)
            Spacer(minLength: 0)
            if art, let mac = LoungeImages.swiftUI("living-mac-hello") {
                mac.resizable().scaledToFit()
                    .frame(maxWidth: 139)
                    .background(Circle().fill(Color.white.opacity(0.36)).offset(y: 15))
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(LoungeStyle.ink)
        .background(LinearGradient(colors: [LoungeStyle.sky, Color(red: 0.72, green: 0.85, blue: 0.99)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipped()
        .overlay(alignment: .bottom) { Rectangle().fill(LoungeStyle.ink).frame(height: 1.7) }
    }

    @ViewBuilder private func comparison(_ layout: WeeklyComparison, query: WeeklyQuestion) -> some View {
        let results = layout.results
        let usage = layout.usage
        if !results.isEmpty && !usage.isEmpty {
            if !layout.sideBySide {
                column(results, results: true, query: query)
                Divider()
                column(usage, results: false, query: query)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    column(results, results: true, query: query)
                    Divider()
                    column(usage, results: false, query: query)
                }
            }
        } else if !results.isEmpty {
            column(results, results: true, query: query)
        } else if !usage.isEmpty {
            column(usage, results: false, query: query)
        }
    }

    private func column(_ lines: [WeeklyLine], results: Bool, query: WeeklyQuestion) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: results ? "checkmark" : "gauge.with.dots.needle.50percent")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LoungeStyle.ink)
                    .frame(width: 26, height: 26)
                    .background(results ? LoungeStyle.lime : Color(red: 1, green: 0.84, blue: 0.67), in: Circle())
                    .accessibilityHidden(true)
                Text(results ? "Results" : "Usage").font(.headline.bold())
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.top, 16)
            ForEach(lines) { line in
                if line.id != lines.first?.id { Divider() }
                metric(line, query: query)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.horizontal, 14)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(results ? "weekly-results" : "weekly-usage")
    }

    private func metric(_ line: WeeklyLine, query: WeeklyQuestion) -> some View {
        let moved = line.id == .moved
        return disclosure(line.id, query: query, label: line.accessibilityLabel) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if moved { Image(systemName: "trash") }
                    Text(line.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    arrow(line.id)
                }
                ViewThatFits(in: .horizontal) {
                    Text(line.value).font(moved ? .title2.bold() : .largeTitle.bold()).fixedSize()
                    Text(line.wrappingValue).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                }
                .monospacedDigit()
                Text(line.caption).font(.footnote).foregroundStyle(LoungeStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } detail: {
            Text(line.evidence)
        }
    }

    private func trial(_ note: WeeklyDecision) -> some View {
        let title = switch note.outcome {
        case .waiting: "Decision pending"
        case .kept: "Trial rule kept"
        case .restored: "Original rule restored"
        }
        return disclosure(.rule, query: note.question, label: "Cache rule trial, \(title)") {
            HStack {
                Label(title, systemImage: "doc.text.magnifyingglass").font(.headline)
                Spacer(minLength: 0)
                arrow(.rule)
            }
        } detail: {
            Text("Your Mac’s cache trial record covers the original rule (version \(note.original)) and the trial rule (version \(note.trial)) for this period.")
        }
    }

    private func times(_ period: WeeklyPeriod, query: WeeklyQuestion) -> some View {
        let title = textSize.isAccessibilitySize ? "Time range" : "Measurement times"
        return disclosure(.measurement, query: query, label: title) {
            HStack {
                Label(title, systemImage: "clock").font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                arrow(.measurement)
            }
        } detail: {
            VStack(alignment: .leading, spacing: 8) {
                Text(period.zone).font(.subheadline.bold())
                Text("From \(period.start)")
                Text("Up to, but excluding, \(period.end)")
                Text(period.atEnd ? "Checked at the end of the period." : "Checked \(period.checked)")
            }
            .monospacedDigit()
        }
    }

    private func disclosure<Summary: View, Detail: View>(_ id: WeeklyMeasure, query: WeeklyQuestion, label: String,
                                                         @ViewBuilder summary: () -> Summary,
                                                         @ViewBuilder detail: () -> Detail) -> some View {
        let expanded = record.expanded.contains(id)
        return VStack(alignment: .leading, spacing: 0) {
            Button { record.toggle(id, for: query) } label: {
                summary()
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text(label))
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint(expanded ? "Hide details" : "Show details")
            .accessibilityIdentifier("weekly-\(id.rawValue)")
            if expanded {
                detail()
                    .padding(.top, 4)
                    .font(.subheadline)
                    .foregroundStyle(LoungeStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 14)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("weekly-\(id.rawValue)-detail")
            }
        }
    }

    private func arrow(_ id: WeeklyMeasure) -> some View {
        let expanded = record.expanded.contains(id)
        return Image(systemName: "chevron.right")
            .font(.caption.bold()).foregroundStyle(LoungeStyle.muted)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .animation(reduceMotion || systemReduced ? nil : .easeOut(duration: 0.16), value: expanded)
            .accessibilityHidden(true)
    }

    private func placeholder(_ state: WeeklyRecord.Phase) -> some View {
        let content: (icon: String?, title: String?, explanation: String) = switch state {
        case .offline: ("laptopcomputer", "Mac offline", "Reconnect to your Mac to check its weekly record.")
        case .inProgress: (nil, nil, "See results and usage after 7 verified days.")
        case .reading: ("clock", "Checking this week", "Waiting for your Mac to verify the record.")
        case .missing: ("questionmark.folder", "No verified figures", "Your Mac couldn’t confirm this week’s record.")
        case .unavailable, .ready: ("calendar", "No weekly record", "There’s no shared record available for this iPhone. Tap Done to return to the room.")
        }
        return VStack(alignment: .leading, spacing: 10) {
            if let title = content.title, let icon = content.icon {
                Label(title, systemImage: icon).font(.title3.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(content.explanation).foregroundStyle(LoungeStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
            if state == .missing {
                Button("Check again", action: record.reload)
                    .buttonStyle(LoungeAction())
                    .accessibilityIdentifier("weekly-retry")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("weekly-placeholder")
    }
}
