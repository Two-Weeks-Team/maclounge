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
                    .contentShape(Rectangle())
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
    @State private var unavailable = false
    @AccessibilityFocusState private var focusedEvent: UInt64?
    @AccessibilityFocusState private var reading: Bool

    private static let folder = Bundle.main.url(forResource: "LoungeArt", withExtension: nil)
    private static let floor = CafeFloor(folder: folder)

    private var requiresList: Bool {
        visit.textOnly || unavailable || Self.floor == nil || page.agents.count > CafeFloor.capacity ||
        reduceMotion || voiceOver || textSize > .large || height == .compact
    }

    private var showList: Bool { list || requiresList }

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
                } else if roster && !page.offline {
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
        .onChange(of: page.offline) { _, offline in if offline { roster = false } }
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
                if !page.offline && !page.agents.isEmpty {
                    icon("person.2.fill", label: "Find a team member", id: "cafe-roster") {
                        visit.refresh()
                        roster = true
                    }
                }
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
                                Text(agent.id.agentID).font(.headline)
                                Spacer()
                                Image(systemName: "chevron.right")
                            }
                            .frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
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
                        Text("\(event.assignment.agentID) · \(event.cafeAction)").font(.subheadline.bold()).lineLimit(2)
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
                                    Text("\(event.assignment.agentID) · \(event.cafeRole)").font(.headline)
                                    Text(event.cafeAction).font(.body)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                context
                VStack(alignment: .leading, spacing: 6) {
                    Text(event.assignment.agentID)
                        .font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($reading)
                    Text("\(event.cafeRole) · \(event.assignment.assignmentID)")
                        .font(.subheadline.weight(.semibold))
                    Text(event.cafeAction).font(.title3.bold()).padding(.top, 6)
                    if let reason = event.cafeReason { Text(reason) }
                    if let reference = event.cafeReference { Text(reference) }
                    Text(event.cafeTime).foregroundStyle(LoungeStyle.muted)
                }
                .paperCard()
                VStack(alignment: .leading, spacing: 6) {
                    Label("Evidence", systemImage: "doc.text.magnifyingglass").font(.headline)
                    Text("\(event.caseID) · Revision \(event.sourceRevision)")
                    Text("\(event.key.stream == .cache ? "Build cache" : "Document") · #\(event.seq)")
                    if case .readback(_, let clock) = event.action { Text("Observation at ledger tick \(clock)") }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("cafe-source")
                if let route = visit.review(using: current) {
                    Button(visit.checking ? "Checking…" : "Review in the living room") {
                        guard visit.selection == event else { return }
                        visit.check(route, using: current, open: open)
                    }
                    .disabled(visit.checking)
                    .buttonStyle(LoungeAction())
                    .accessibilityIdentifier("cafe-review")
                }
                otherEvidence(for: event)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.vertical, 14)
        }
        .accessibilityIdentifier("cafe-detail")
        .onAppear { reading = true }
    }

    @ViewBuilder private func otherEvidence(for selected: Event) -> some View {
        if let member = page.agents.first(where: { $0.id.agentID == selected.assignment.agentID }) {
            ForEach(member.assignments, id: \.assignment) { appointment in
                let other = page.events.filter { $0.assignment == appointment.assignment && $0 != selected }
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
}
