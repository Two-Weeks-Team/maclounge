import MacLoungeKit
import SwiftUI

struct CafeEntrance: View {
    let visit: CafeVisit

    var body: some View {
        if visit.page != nil {
            Button(action: visit.enter) {
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .printed(LoungeStyle.page, radius: 22, depth: 2, line: LoungeStyle.text)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Team Café")
            .accessibilityIdentifier("cafe-open")
        }
    }
}

struct CafeView: View {
    typealias Event = CottageEvidenceIndex.Evidence
    let visit: CafeVisit
    let page: CottageEvidenceIndex.Snapshot
    let reduceMotion: Bool
    let current: (CafeRoute.Card) -> Bool
    let open: (CafeRoute.Card) -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var height
    @State private var list = false
    @State private var roster = false
    @State private var onScreen = 0
    @State private var unavailable = false
    @AccessibilityFocusState private var focusedEvent: UInt64?
    @AccessibilityFocusState private var reading: UInt64?

    private static let folder = Bundle.main.url(forResource: "LoungeArt", withExtension: nil)
    private static let floor = CafeFloor(folder: folder)

    private var requiresList: Bool {
        visit.textOnly || unavailable || Self.floor == nil ||
        reduceMotion || voiceOver || textSize > .large || height == .compact
    }

    private var showList: Bool { list || requiresList }
    private var hasRoster: Bool { !page.offline && !page.agents.isEmpty }
    private var largeTeam: Bool { page.agents.count > CafeFloor.capacity }

    var body: some View {
        ZStack {
            LoungeStyle.page.ignoresSafeArea()
            if !showList, !roster, !visit.detail, let floor = Self.floor, let folder = Self.folder {
                CafeScene(floor: floor, folder: folder, page: page, visit: visit, failed: { unavailable = true })
            }
            VStack(spacing: 12) {
                header
                if let event = visit.selection, visit.detail {
                    detail(event).id(event.seq)
                } else if roster && hasRoster {
                    team
                } else if showList {
                    history
                } else {
                    Spacer(minLength: 0)
                    if let event = visit.selection { preview(event) }
                }
            }
            .padding(.top, 5)
        }
        .buttonStyle(.plain)
        .foregroundStyle(LoungeStyle.text)
        .fontDesign(.rounded)
        .onPreferenceChange(CafeScene.OnScreenCount.self) { onScreen = $0 }
        .onChange(of: hasRoster) { _, available in if !available { roster = false } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cafe")
    }

    private var header: some View {
        HStack(spacing: 2) {
            icon("chevron.left", label: visit.detail || roster ? "Back" : "Back to the living room", id: "cafe-back") {
                if visit.detail { visit.back() }
                else if roster { roster = false; visit.refresh() }
                else { visit.leave() }
            }
            Text("Café")
                .font(.headline.bold())
                .accessibilityAddTraits(.isHeader)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if !visit.detail && !roster {
                if !requiresList {
                    icon(list ? "pawprint.fill" : "list.bullet", label: list ? "Show the café" : "Show activity in order",
                         id: "cafe-mode") {
                        visit.refresh()
                        list.toggle()
                    }
                }
                if hasRoster { rosterButton }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .printed(LoungeStyle.page, radius: 25, depth: 2, line: LoungeStyle.text)
        .padding(.horizontal, 16)
    }

    private func icon(_ name: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(id)
    }

    private var rosterButton: some View {
        let total = page.agents.count
        let showCounts = !showList && largeTeam
        return Button {
            visit.refresh()
            roster = true
        } label: {
            HStack(spacing: 4) {
                if showCounts {
                    Image(systemName: "eye")
                    Text(onScreen > 0 ? "\(onScreen)" : "–")
                        .frame(minWidth: 11).padding(.trailing, 6)
                }
                Image(systemName: "person.2.fill")
                    .font(.system(size: 18, weight: .semibold))
                if showCounts { Text("\(total)") }
            }
            .font(.subheadline.bold().monospacedDigit())
            .padding(.horizontal, showCounts ? 6 : 0)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Find a team member")
        .accessibilityValue(showCounts && onScreen > 0 ? "\(onScreen) on screen, \(total) total" : "\(total) total")
        .accessibilityIdentifier("cafe-roster")
    }

    private var team: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                Text("Team on \(page.key.deviceID)").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                ForEach(page.agents) { agent in
                    if let last = page.events.last(where: { $0.assignment.agentID == agent.id.agentID }) {
                        Button {
                            roster = false
                            visit.select(last, detail: showList)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(agent.id.agentID).font(.headline)
                                    if largeTeam {
                                        Text("\(last.cafeRole) · \(last.cafeAction)")
                                            .font(.subheadline).foregroundStyle(LoungeStyle.muted)
                                    }
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "chevron.right")
                            }
                            .frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text(agent.id.agentID))
                        .accessibilityValue(Text("\(last.cafeRole) · \(last.cafeAction) · \(last.cafeTime)"))
                        .accessibilityIdentifier("cafe-find-\(agent.id.agentID)")
                        Divider()
                    }
                }
            }
            .padding(20)
        }
    }

    private func preview(_ event: Event) -> some View {
        HStack(spacing: 4) {
            Button { visit.openPreview(event) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.headline)
                        .foregroundStyle(LoungeStyle.ink)
                        .frame(width: 34, height: 34)
                        .background(LoungeStyle.lime, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.cafeAction).font(.subheadline.bold())
                        Text("\(event.cafeRole) · \(event.assignment.agentID)").font(.caption.bold())
                        Text(event.cafeTime).font(.caption).foregroundStyle(LoungeStyle.muted)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up").font(.caption.bold())
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Show evidence")
            .accessibilityIdentifier("cafe-evidence")
            icon("xmark", label: "Clear the selection", id: "cafe-clear", action: visit.dismissSelection)
        }
        .padding(.leading, 12).padding(.trailing, 3).padding(.vertical, 5)
        .printed(LoungeStyle.page, radius: 21, depth: 2, line: LoungeStyle.text)
        .padding(.horizontal, 14).padding(.bottom, 6)
    }

    private var history: some View {
        ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if page.events.isEmpty {
                        Text("No activity is shared here.").font(.headline)
                    } else {
                        context
                        ForEach(page.events, id: \.seq) { event in
                            Button { visit.select(event, detail: true) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(event.cafeRole).font(.subheadline.bold())
                                    Text(event.cafeAction).font(.headline)
                                    Text(event.assignment.agentID).font(.subheadline)
                                    if let reason = event.cafeReason { Text(reason) }
                                    Text(event.cafeTime).font(.subheadline).foregroundStyle(LoungeStyle.muted)
                                    Label("\(event.caseID) · #\(event.seq)", systemImage: "doc.text.magnifyingglass")
                                        .font(.subheadline.bold())
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("cafe-event-\(event.seq)")
                            .accessibilityFocused($focusedEvent, equals: event.seq)
                            .id(event.seq)
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
            }
            .accessibilityIdentifier("cafe-history")
            .onAppear {
                guard let event = visit.selection, page.events.contains(event) else { return }
                scroller.scrollTo(event.seq, anchor: .center)
                focusedEvent = event.seq
            }
        }
    }

    private var context: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(page.offline ? "Past activity" : "Shared activity")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(page.key.deviceID).font(.headline)
            if page.offline {
                Text("Offline. Last shared reading on \(Self.utc(page.measuredAt)).")
                    .foregroundStyle(LoungeStyle.warning)
                    .accessibilityIdentifier("cafe-offline")
            }
            if page.retainedAfter > 0 {
                Text("Records start after #\(page.retainedAfter).").foregroundStyle(LoungeStyle.muted)
            }
        }
    }

    private func detail(_ event: Event) -> some View {
        let record = visit.discussion(for: event)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let record {
                    reviewRecord(record, selected: event)
                } else {
                    context
                    VStack(alignment: .leading, spacing: 6) {
                        Text(event.cafeRole).font(.headline)
                            .accessibilityFocused($reading, equals: event.seq)
                        Text(event.cafeAction).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(event.assignment.agentID).font(.subheadline.bold())
                        if let reason = event.cafeReason { Text(reason) }
                        if let reference = event.cafeReference { Text(reference) }
                        Text(event.cafeTime).foregroundStyle(LoungeStyle.muted)
                    }
                    .paperCard()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Label("Evidence", systemImage: "doc.text.magnifyingglass").font(.headline)
                    Text(event.assignment.assignmentID)
                    Text("\(event.caseID) · Revision \(event.sourceRevision)")
                    Text("\(event.key.stream == .cache ? "Build cache" : "Document") · #\(event.seq)")
                    if case .readback(_, let clock) = event.action { Text("Observation at ledger tick \(clock)") }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("cafe-source")
                if let route = visit.review(using: current) {
                    if visit.needsRecheck {
                        Text("No reply from this check. Tap Review to check again.")
                            .font(.callout.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("cafe-recheck")
                    }
                    Button(visit.checking ? "Checking…" : "Review in the living room") {
                        guard visit.selection == event else { return }
                        visit.check(route, using: current, open: open)
                    }
                    .disabled(visit.checking)
                    .buttonStyle(LoungeAction())
                    .accessibilityIdentifier("cafe-review")
                }
                otherEvidence(for: event, excluding: record?.events ?? [])
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.vertical, 14)
        }
        .accessibilityIdentifier("cafe-detail")
        .onAppear { reading = event.seq }
    }

    @ViewBuilder private func reviewRecord(_ record: CottageEvidenceIndex.Discussion, selected: Event) -> some View {
        let day = record.sharedUTCDate
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(selected.cafeRole)
                    .font(.subheadline.bold())
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .foregroundStyle(LoungeStyle.ink)
                    .background(selected.reviewStep?.tint ?? LoungeStyle.lime, in: Capsule())
                Text("#\(selected.seq)").font(.subheadline.bold().monospacedDigit())
            }
            .accessibilityHidden(true)
            Text(selected.cafeAction)
                .font(.title2.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(Text("\(selected.cafeRole) · \(selected.cafeAction) · \(selected.assignment.agentID) · #\(selected.seq)"))
                .accessibilityIdentifier("cafe-heading")
                .accessibilityFocused($reading, equals: selected.seq)
            Text("\(selected.assignment.agentID) · \(page.key.deviceID)")
                .font(.subheadline.bold())
                .accessibilityLabel(Text("Recorded review · \(page.key.deviceID) · \(selected.assignment.agentID)"))
            Text(selected.cafeTime).font(.subheadline.monospacedDigit())
                .foregroundStyle(LoungeStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
            if page.retainedAfter > 0 {
                Text("Records start after #\(page.retainedAfter).").foregroundStyle(LoungeStyle.muted)
            }
        }
        if !voiceOver, !reduceMotion, !unavailable, let floor = Self.floor, let folder = Self.folder,
           let step = selected.reviewStep, let motion = floor.reviewMotion(step) {
            CafeReviewScene(floor: floor, folder: folder, discussion: record, motion: motion,
                            current: { visit.discussion(for: selected) == record })
                .id(record)
                .frame(maxWidth: 390)
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }

        // Related positions inside this review are already selectable here.
        // With VoiceOver or Reduce Motion this list is the entire presentation.
        VStack(alignment: .leading, spacing: 5) {
            ForEach(record.events, id: \.seq) { event in
                if let part = event.reviewStep {
                    let time = day == nil ? event.cafeTime : String(event.measuredAt.dropFirst(11).dropLast())
                    reviewRow(event, time: time, part: part, selected: selected)
                }
            }
        }
        Text("These records don’t include the reply’s contents or any approval.")
            .font(.subheadline).foregroundStyle(LoungeStyle.muted)
    }

    @ViewBuilder private func reviewRow(_ event: Event, time: String, part: CafeFloor.ReviewStep, selected: Event) -> some View {
        if event == selected {
            reviewLine(event, time: time, step: part, selected: true)
                .accessibilityElement(children: voiceOver ? .combine : .contain)
                .accessibilityAddTraits(.isSelected)
        } else {
            Button { visit.showDiscussionEvent(event, from: selected) } label: {
                reviewLine(event, time: time, step: part, selected: false)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cafe-related-\(event.seq)")
        }
    }

    private func reviewLine(_ event: Event, time: String, step: CafeFloor.ReviewStep, selected: Bool) -> some View {
        let details = VStack(alignment: .leading, spacing: 3) {
            Text(event.cafeAction).font(.headline)
            Text("\(event.cafeRole) · \(event.assignment.agentID) · #\(event.seq)").font(.subheadline)
            if selected, let reference = event.cafeReference { Text(reference).font(.subheadline) }
        }
        let timestamp = Text(time).font(.caption.monospacedDigit())
            .accessibilityLabel(Text(event.cafeTime))
            .foregroundStyle(selected ? LoungeStyle.paper : LoungeStyle.muted)
        let stacked = VStack(alignment: .leading, spacing: 6) {
            details
            timestamp
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: step.symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(LoungeStyle.ink)
                .frame(width: 36, height: 36)
                .background(selected ? step.tint : LoungeStyle.butter, in: Circle())
                .accessibilityHidden(true)
            if textSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        details.fixedSize()
                        Spacer(minLength: 0)
                        timestamp.fixedSize()
                    }
                    stacked
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .foregroundStyle(selected ? LoungeStyle.paper : LoungeStyle.text)
        .background(selected ? LoungeStyle.ink : LoungeStyle.surface, in: RoundedRectangle(cornerRadius: 17))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 17).strokeBorder(step.tint, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func otherEvidence(for selected: Event, excluding record: [Event]) -> some View {
        if let member = page.agents.first(where: { $0.id.agentID == selected.assignment.agentID }) {
            ForEach(member.assignments, id: \.assignment) { appointment in
                let other = page.events.filter {
                    $0.assignment == appointment.assignment && $0 != selected && !record.contains($0)
                }
                if let first = other.first {
                    Divider()
                    Text("\(first.cafeRole) · \(first.assignment.assignmentID)")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(other, id: \.seq) { event in
                        Button { visit.select(event, detail: true) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(event.cafeAction).font(.headline)
                                Text("\(event.caseID) · #\(event.seq)")
                                Text(event.cafeTime).foregroundStyle(LoungeStyle.muted)
                            }
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("cafe-related-\(event.seq)")
                    }
                }
            }
        }
    }

    static func utc(_ value: String) -> String {
        guard value.last == "Z" else { return value }
        return value.dropLast().replacingOccurrences(of: "T", with: " ") + " UTC"
    }
}

extension CafeVisit {
    // A delayed tap on an old preview must not replace a newer choice, even
    // when the two events share an agent name.
    func openPreview(_ event: Event) {
        guard !detail, selection == event else { return }
        select(event, detail: true)
    }
}

private extension CottageEvidenceIndex.Evidence {
    @MainActor var cafeTime: String { CafeView.utc(measuredAt) }
    var reviewStep: CafeFloor.ReviewStep? {
        switch action {
        case .reviewRequested: .request
        case .opinionRead: .read
        case .replied: .reply
        default: nil
        }
    }
}

extension CafeFloor.ReviewStep {
    var symbol: String {
        switch self {
        case .request: "paperplane"
        case .read: "book"
        case .reply: "arrowshape.turn.up.left"
        }
    }

    var tint: Color {
        switch self {
        case .request: LoungeStyle.lime
        case .read: LoungeStyle.butter
        case .reply: Color(red: 236 / 255, green: 207 / 255, blue: 1)
        }
    }
}
