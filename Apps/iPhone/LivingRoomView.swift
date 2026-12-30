import MacLoungeKit
import SwiftUI

/// The unannounced bell has no exposed control, sound, animation or accessibility element.
private struct ReadGapPlacement: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct LivingRoomView<Header: View>: View {
    @ObservedObject var link: PhoneLink
    let dark: Bool
    let reduceMotion: Bool
    @Binding var range: HistoryRange
    let memoryText, diskText: String
    let review: (() -> Void)?
    /// What the cat tells first, and the other signals that only stay marked meanwhile.
    var lead: CatCall? = nil
    var marked: [CatCall] = []
    /// The decision screen, drawn into the room while the user reviews a team.v1 card.
    var decision: TeamDecision? = nil
    /// At large text sizes the header and captions sit above the room at their own size instead of inside the
    /// drawn room, where they would cover it.
    var headerAbove = false
    /// The room the Mac decorated: its theme and where the cushion, the box and the yarn ball stand.
    var layout = LoungeLayout.standard()
    /// A page covers the room: nothing in it, the header included, is offered to VoiceOver.
    var covered = false
    var pendingReadGap: UUID? = nil
    var showReadGap: ((UUID) -> Void)? = nil
    @ViewBuilder let header: () -> Header
    /// Which history the TV shows: `automatic` turns between CPU and memory every five seconds; `cpu` and `memory` keep one.
    @AppStorage("historyGraphDisplay") private var display = "automatic"
    @State private var rotated = false
    @Environment(\.scenePhase) private var scenePhase
    private var memory: Bool { display == "automatic" ? rotated : display == "memory" }
    #if DEBUG
    /// When the cat started to leave, for UI tests that time the Mac's offer against it.
    @State private var departureStart: TimeInterval?
    /// What VoiceOver was told, in order, for UI tests. A line said under a page is marked, so a test sees it.
    @State private var announced: [String] = []
    /// Set by -MacLoungeUITestVoiceOverAfter <seconds>: VoiceOver turns on that long after the cat reaches its spot,
    /// for UI tests that change the setting while the bubble is open. -MacLoungeUITestVoiceOverOn has it on from launch.
    @State private var voiceOverLater = ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestVoiceOverOn")
    #endif

    private var cpu: BowlReading? { BowlReading(percent: link.metrics?.cpuPercent) }
    private var water: BowlReading? {
        guard let metrics = link.metrics, let used = metrics.memoryUsed, metrics.memoryTotal > 0 else { return nil }
        return BowlReading(percent: Double(used) / Double(metrics.memoryTotal) * 100)
    }

    var body: some View {
        GeometryReader { viewport in
            // The room is drawn for a portrait iPhone. Wider screens and landscape keep its proportions and scroll
            // instead of cropping the floor, the bowls or the cat.
            // Turning the phone should not magnify the TV beyond the space available for its readings.
            let scale = min(min(viewport.size.width, viewport.size.height) / 390, 1.4)
            // A scrolling landscape room can move the TV and disk underneath an overlay.
            let landscape = viewport.size.width > viewport.size.height
            let separateHeader = headerAbove || landscape
            // The header and its menu stay out of the scrolling room: a menu button inside a scroll view does not open
            // reliably, and the status and menu should stay in reach wherever the room is scrolled.
            VStack(spacing: 6) {
                if separateHeader, !covered {
                    header()
                        .padding(.horizontal, landscape ? 48 : 0)
                        .padding(.top, landscape ? 8 : 49)
                }
                ScrollViewReader { scroller in
                ScrollView {
                    VStack(spacing: 8) {
                        if separateHeader { captions }
                        if headerAbove, let decision {
                            // At large text the decision is not squeezed into the TV: it all goes on one board.
                            TeamBoard(decision: decision, expanded: true).padding(.horizontal, 16)
                                .transaction { $0.animation = nil }
                                .id(Self.boardTop)
                        }
                        room
                            // A tap anywhere in the room that is not on a control closes the cat's bubble.
                            .contentShape(Rectangle())
                            .onTapGesture { closeBubble() }
                            .environment(\.roomScale, scale)
                            .frame(width: 390, height: 844)
                            .scaleEffect(scale, anchor: .top)
                            .frame(width: 390 * scale, height: 844 * scale, alignment: .top)
                    }
                    .frame(maxWidth: .infinity)
                }
                .overlayPreferenceValue(ReadGapPlacement.self) { placement in
                    if let placement, let pendingReadGap, !covered, decision == nil, scenePhase == .active {
                        GeometryReader { visible in
                            let top = headerAbove ? 0 : 100 * scale
                            let bounds = CGRect(x: 0, y: top, width: visible.size.width,
                                                height: max(0, visible.size.height - top))
                            if bounds.contains(visible[placement]) {
                                Color.clear.onChange(of: pendingReadGap, initial: true) { _, id in
                                    showReadGap?(id)
                                }
                            }
                        }
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: decision?.screen.phase) { _, phase in
                    // Opening the decision, and each new state of it, starts at the board's first sentence.
                    guard headerAbove, phase != nil else { return }
                    scroller.scrollTo(Self.boardTop, anchor: .top)
                }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("livingRoom")
            .task(id: bubbleClock) {
                // Any change of what the clock depends on ends this wait; a clock that comes back starts again.
                guard let id = lead?.id, bubbleClock != nil else { return }
                do {
                    try await Task.sleep(for: .seconds(9))
                    closedCalls.insert(id)
                } catch { return }
            }
            .onChange(of: speech) { _, speech in announce(speech) }
            // Words shown while VoiceOver was off were not heard: VoiceOver coming on says them.
            .onChange(of: voiceOverOn) { _, on in if on { announce(speech) } }
            #if DEBUG
            .task(id: arrived) {
                let after = UserDefaults.standard.double(forKey: "MacLoungeUITestVoiceOverAfter")
                guard arrived != nil, after > 0, !voiceOverLater else { return }
                try? await Task.sleep(for: .seconds(after))
                voiceOverLater = true
            }
            #endif
            .accessibilityValue("\(dark ? "Dark" : "Light"), \(layout.theme.title)")
            .overlay(alignment: .top) {
                // Under a page the header is left out, so VoiceOver and UI queries meet only the page.
                if !separateHeader, !covered {
                    VStack(spacing: 5) {
                        header()
                        captions
                    }
                    .padding(.top, 49 * min(scale, 1.1))
                }
            }
            .buttonStyle(.plain)
        }
        #if DEBUG
        .onChange(of: link.visit.stage) { _, stage in
            guard ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestHeldVisitClock") else { return }
            if stage == .leaving { departureStart = link.visit.stageStartedAt }
            if stage == .home { departureStart = nil }
        }
        #endif
        .background(dark ? Color.black : Color(red: 0.94, green: 0.88, blue: 0.79))
        #if DEBUG
        .overlay(alignment: .topLeading) {
            // UI tests read what VoiceOver was told, and when, without VoiceOver. Outside the room, so the room's own
            // accessibility value does not apply to it.
            if ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestRecordAnnouncements") {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityIdentifier("catAnnounced")
                    .accessibilityValue(announced.joined(separator: " | "))
            }
        }
        #endif
    }

    @ViewBuilder private var captions: some View {
        visitCaption
        // At large text sizes the cat's words sit above the room at the reader's size.
        if headerAbove, decision == nil, let lead, bubbleShown {
            CatBubble(call: lead, expanded: true, tail: .bottom).padding(.horizontal, 16)
        }
    }

    /// Calls the cat told about and the user closed. A new signal opens its bubble again.
    @State private var closedCalls: Set<String> = []
    /// Bumped when a closed bubble is opened again, so its reading time starts over.
    @State private var reopened = 0
    /// The call the cat has reached its spot for. Its reading time starts then.
    @State private var arrived: String?
    @State private var heardBells: Set<String> = []
    /// A tap on a signal is also a tap in the room; this keeps it from closing the bubble it opened.
    @State private var signalTapAt = Date.distantPast

    /// A tap anywhere in the room closes the bubble, and the tapped control still does what it does.
    private func closeBubble() {
        guard let lead, bubbleShown, Date().timeIntervalSince(signalTapAt) > 0.5 else { return }
        closedCalls.insert(lead.id)
    }
    /// The same words of the same signal are said once, whenever they first can be heard: only with VoiceOver on, so
    /// words shown while it is off are not counted as said.
    private func announce(_ speech: String?) {
        guard voiceOverOn, let speech, let words = speech.split(separator: "\u{1F}").last,
              saidSpeech.insert(speech).inserted else { return }
        AccessibilityNotification.Announcement(String(words)).post()
        #if DEBUG
        announced.append((covered ? "[covered] " : "") + words)
        #endif
    }

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private var voiceOverOn: Bool {
        #if DEBUG
        voiceOver || voiceOverLater
        #else
        voiceOver
        #endif
    }

    private var bubbleOpen: Bool { lead.map { !closedCalls.contains($0.id) } ?? false }
    /// The cat speaks once it has reached its spot and looked at the user; until then nothing on screen speaks for it.
    /// Reduce Motion, a signal it already told and a reopened app start it there. From the Mac it speaks at once.
    private var catHere: Bool {
        guard let lead else { return false }
        return arrived == lead.id || link.visit.stage != .home
    }
    private var bubbleShown: Bool { bubbleOpen && catHere }
    /// While this is set, the shown bubble counts down to closing; any change starts it again. It is nil with
    /// VoiceOver on, at large text sizes, under a page and before the cat is on its spot. While the cat visits the
    /// Mac it stays until the cat is back in its spot.
    private var bubbleClock: String? {
        guard let lead, arrived == lead.id, !voiceOverOn, !headerAbove, !covered else { return nil }
        return "\(lead.id)#\(reopened)"
    }
    /// What VoiceOver is told for the lead signal, keyed by the signal: only while the cat is there to say it, on its
    /// spot or from the Mac, where it has no spot in the room to name, and never under a page.
    private var speech: String? {
        guard let lead, catHere, !covered else { return nil }
        let place = link.visit.stage == .home ? lead.place + ". " : ""
        return "\(lead.id)\u{1F}\(place)\(lead.text)\(lead.title.map { " " + $0 } ?? "")"
    }
    /// Every signal's words already said, so reopening Review or coming back from a page does not say them again.
    @State private var saidSpeech: Set<String> = []

    /// The call the cat stays in its spot for: the one it tells, and while the user decides, the request on the TV.
    private var errandCall: CatCall? { lead ?? (decision != nil ? call(.wand) : nil) }
    private var bell: CatCall? { lead?.signal == .bell && !covered && decision == nil ? lead : nil }

    private var calls: [CatCall] { (lead.map { [$0] } ?? []) + marked }
    private func call(_ signal: CatSignal) -> CatCall? { calls.first { $0.signal == signal } }

    /// A tap on a signal or the cat: once the cat has spoken, the first opens the bubble again and with the bubble open
    /// it does what the bubble's button does. Before the cat arrives it goes straight to the page, without waiting. Only
    /// the lead speaks; a marked signal goes straight to its page.
    private func tapSignal(_ call: CatCall) {
        signalTapAt = Date()
        if call == lead, catHere, !bubbleOpen {
            closedCalls.remove(call.id)
            reopened += 1
        } else {
            call.act?()
        }
    }

    private var floorSpots: RoomMotion.Floor { RoomMotion.Floor(layout) }

    /// The cat's signals in the room: the wand over the TV, the box's tag and its button, and the bubble.
    @ViewBuilder private var signals: some View {
        if let bell {
            ReadGapBell(reduceMotion: reduceMotion, rings: heardBells.count) { tapSignal(bell) }
                .onChange(of: bell.id, initial: true) { _, id in
                    if !heardBells.contains(id) { heardBells.insert(id) }
                }
        } else if pendingReadGap != nil {
            RoomTouch { touch in
                Color.clear
                    .frame(width: max(48, touch), height: max(48, touch))
                    .anchorPreference(key: ReadGapPlacement.self, value: .bounds) { $0 }
            }
            .position(x: ReadGapBell.x, y: ReadGapBell.y)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
        if let wand = call(.wand) {
            FishingWand(call: wand, reduceMotion: reduceMotion) { tapSignal(wand) }
                .transition(reduceMotion ? .identity : .move(edge: .top).combined(with: .opacity))
        }
        if let box = call(.box) {
            let x = floorSpots.box
            BoxTag().position(x: x + 40, y: RoomMotion.Floor.floorY - 86)
            Button { tapSignal(box) } label: {
                Color.clear.frame(width: 118, height: 108).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .position(x: x, y: RoomMotion.Floor.floorY - 96 + 54)
            .accessibilityLabel(CatSignal.box.name)
            .accessibilityValue("\(CatSignal.box.meaning). \(box.text)")
            .accessibilityHint(box.title.map { "Opens \($0)" } ?? "Opens Mac Storage")
            .accessibilityIdentifier("signalBox")
        }
        if !headerAbove, decision == nil, let lead, bubbleShown {
            let home = link.visit.stage == .home
            if lead.signal == .wand || lead.signal == .bell {
                // Right of the cat on the TV's top, below the header; its tail points at the cat.
                // Right of the storage signal, which sits under the header at x 174–216, and above the TV's range
                // buttons, which start at y 270.
                CatBubble(call: lead, tail: home && lead.signal == .wand ? .leading : nil, maxHeight: 162)
                    .frame(width: 168)
                    .frame(width: 390, height: 844, alignment: .topLeading)
                    .offset(x: 219, y: 104)
            } else {
                // Lift the disk reading into the window while the cat speaks over the drawer.
                let boxX = floorSpots.box
                let width: CGFloat = 340
                let left = min(max(boxX - width / 2, 16), 390 - 16 - width)
                CatBubble(call: lead, tail: home ? .bottom : nil, tailShift: boxX - 12 - (left + width / 2),
                          maxHeight: 97)
                    .frame(width: width)
                    .offset(x: left)
                    // Its tail ends just above the cat's ears in the box.
                    .frame(width: 390, height: RoomMotion.Floor.floorY - 136, alignment: .bottomLeading)
                    .frame(width: 390, height: 844, alignment: .top)
            }
        }
    }

    private var boxSpeaking: Bool {
        !headerAbove && decision == nil && lead?.signal == .box && bubbleShown
    }

    private var room: some View {
            ZStack {
                RoomWindow(dark: dark, reduceMotion: reduceMotion)
                ThemeWash(theme: layout.theme, dark: dark)
                LinearGradient(colors: [LoungeStyle.page, LoungeStyle.page, LoungeStyle.page.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 100).position(x: 195, y: 50).allowsHitTesting(false)
                if let decision {
                    if headerAbove {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(TeamPalette.tv)
                            .frame(width: 286, height: 152)
                            .accessibilityHidden(true)
                            .position(x: 172, y: 343)
                    } else {
                        TeamTV(screen: decision.screen).position(x: 172, y: 343)
                            .transaction { $0.animation = nil }
                    }
                } else {
                    television.position(x: 172, y: 343)
                }
                Image(systemName: "apple.logo")
                    .font(.system(size: 14)).foregroundStyle(DeviceFinish.caseInk).position(x: 172, y: 438)
                    .accessibilityHidden(true)
                // A Mac that keeps its disk space to itself shows no reading; before the first reading the drive waits.
                if let drawer = decision?.screen.drawer, !headerAbove {
                    TeamDrawer(drawer: drawer, dark: dark).position(x: 222, y: 491)
                        .transaction { $0.animation = nil }
                } else if link.metrics == nil || link.metrics?.diskFree != nil {
                    // With nothing new to say there, the drawer stays the room's own, still while a decision is open.
                    drive.position(x: boxSpeaking ? 138 : 222, y: boxSpeaking ? 176 : 491)
                        .transaction { $0.animation = nil }
                        .allowsHitTesting(decision == nil)
                        .accessibilityHidden(decision != nil)
                }
                // While a decision is open the board stands where the bowls are.
                if decision == nil {
                    bowl(cpu, isWater: false).position(x: 103, y: 729.5)
                    bowl(water, isWater: true).position(x: 287, y: 729.5)
                }
                RoomCat(visit: link.visit, reduceMotion: reduceMotion, cpu: cpu, water: water,
                        graph: (memory ? water : cpu).map { 1 - $0.remaining }, floor: RoomMotion.Floor(layout),
                        theme: layout.theme, callHome: { link.callCatHome() },
                        errand: errandCall.flatMap { call in call.signal.spot.map { RoomErrand(id: call.id, spot: $0) } },
                        listeningFor: bell?.id,
                        errandTap: { if let lead { tapSignal(lead) } },
                        errandArrived: { arrived = $0 })
                // Only the wand eases in and out; the TV, the drawer and the board change their words at once, so a
                // state never fades over the one before it.
                signals
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: call(.wand) != nil)
                if let decision, !headerAbove {
                    VStack {
                        Spacer()
                        TeamBoard(decision: decision).padding(.horizontal, 14).padding(.bottom, 14)
                            .transaction { $0.animation = nil }
                    }
                    .frame(width: 390, height: 844)
                }
            }
    }

    private static var boardTop: String { "teamBoardTop" }

    private static var displays: [(String, String)] {
        [("automatic", "Automatic"), ("cpu", "Keep CPU"), ("memory", "Keep Memory")]
    }

    private var television: some View {
        VStack(spacing: 0) {
            // Each control keeps 44 points on screen however far the room is scaled down to fit.
            RoomTouch { touch in HStack(spacing: 0) {
                Menu {
                    ForEach(Self.displays, id: \.0) { key, title in
                        Button {
                            display = key
                        } label: {
                            if display == key { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(memory ? "Memory Usage" : "CPU Usage")
                        Image(systemName: display == "automatic" ? "arrow.triangle.2.circlepath" : "pin.fill")
                            .font(.system(size: 10))
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .frame(height: touch)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Graph")
                .accessibilityValue(Self.displays.first { $0.0 == display }?.1 ?? "Automatic")
                .accessibilityIdentifier("historyDisplay")
                Spacer()
                ForEach(HistoryRange.allCases) { item in
                    Button {
                        range = item
                    } label: {
                        Text(item == .oneHour ? "1h" : "\(item.rawValue / 60)m")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 40, height: 24)
                            .foregroundStyle(item == range ? LoungeStyle.ink : Color.white)
                            .background(item == range ? LoungeStyle.lime : .clear, in: Capsule())
                            .frame(width: touch, height: touch)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(item.displayName)
                    .accessibilityAddTraits(item == range ? .isSelected : [])
                }
            } }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let samples = link.metricsHistory.samples(in: range, at: now)
                HStack(spacing: 6) {
                    UsageGraph(samples: samples, start: now - range.seconds, range: range,
                               memory: memory, highlightLatest: true)
                        .overlay(alignment: .leading) {
                            if samples.count < 2 { Text("Collecting readings…") }
                        }
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("100%")
                        Spacer()
                        Text("50%")
                        Spacer()
                        Text("0%")
                    }
                }
                .frame(height: 70)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(memory ? "Memory Usage History" : "CPU Usage History")
                .accessibilityValue(historyValue(samples))
                .accessibilityIdentifier("metricsHistory")
            }
            .task(id: "\(display) \(scenePhase == .active)") {
                // Automatic turns between the two every five seconds while the app is in front.
                guard display == "automatic", scenePhase == .active else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    if Task.isCancelled { break }
                    rotated.toggle()
                }
            }
            HStack {
                Text("\(range.displayName) ago")
                Spacer()
                Text("Now")
            }
            .padding(.trailing, 36)
            HStack(spacing: 5) {
                let pressure = link.metrics?.memoryPressure
                Image(systemName: pressure.map { $0 == .normal ? "circle.fill" : "exclamationmark.triangle.fill" } ?? "circle")
                    .foregroundStyle(pressure?.displayColor ?? .gray)
                    .accessibilityLabel("Memory Pressure")
                    .accessibilityValue(pressure?.displayName ?? "Unavailable")
                    .accessibilityIdentifier("pressureStatus")
                Text("Memory used")
                Spacer()
                Text(memoryText).fontWeight(.semibold)
            }
            .font(.system(size: 12))
            .padding(.top, 6)
        }
        .frame(width: 278)
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.white)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func historyValue(_ samples: [MetricsHistory.Sample]) -> String {
        let latest = samples.last.flatMap { memory ? $0.usage : $0.cpuPercent.map { $0 / 100 } }
        let now = latest.map { "now \(Int(($0 * 100).rounded())) percent" } ?? "no reading yet"
        let count = samples.count == 1 ? "1 reading" : "\(samples.count) readings"
        return "\(range.displayName), 0 to 100 percent, \(count), \(now)"
    }

    @ViewBuilder private var drive: some View {
        if let review {
            Button(action: review) { diskReading }
                .accessibilityLabel("Disk Free")
                .accessibilityValue(diskValue)
                .accessibilityHint("Opens Mac Storage")
                .accessibilityIdentifier("diskFree")
        } else {
            diskReading.accessibilityElement(children: .ignore)
                .accessibilityLabel("Disk Free")
                .accessibilityValue(diskValue)
                .accessibilityIdentifier("diskFree")
        }
    }

    /// Free space, and the disk's size when the Mac reports it.
    private var diskValue: String {
        guard link.metrics?.diskFree != nil else { return "Unavailable" }
        guard let total = link.metrics?.diskTotal, total > 0 else { return diskText }
        return "\(diskText) / \(ByteCountFormatter.string(fromByteCount: Int64(clamping: total), countStyle: .decimal))"
    }

    private var diskReading: some View {
        VStack(spacing: 5) {
            HStack {
                Text("Disk Free").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(diskText).font(.system(size: 17, weight: .bold)).monospacedDigit()
            }
            if let free = link.metrics?.diskFree, let total = link.metrics?.diskTotal, total > 0 {
                ProgressView(value: min(1, Double(free) / Double(total)))
                    .tint(dark ? LoungeStyle.lime : Color(red: 0.15, green: 0.43, blue: 0.25))
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 190, height: 46)
        .contentShape(Rectangle())
        .foregroundStyle(LoungeStyle.text)
        .padding(.horizontal, 9)
        .printed(LoungeStyle.page, radius: 11, depth: 2)
    }

    private func bowl(_ reading: BowlReading?, isWater: Bool) -> some View {
        Button {
            // Choosing a bowl keeps its history on the TV.
            display = isWater ? "memory" : "cpu"
        } label: {
            ZStack(alignment: .topLeading) {
                if let reading {
                    let height = reading.remaining * (isWater ? 65 : 62)
                    LoungeImages.swiftUI(isWater ? "living-mem" : "living-cpu")?
                        .resizable().frame(width: 176, height: 84)
                        .offset(y: 66 - height)
                        .opacity(height > 0 ? 1 : 0)
                        .frame(width: 176, height: 137, alignment: .top)
                        .mask {
                            Path { path in
                                path.move(to: CGPoint(x: 10, y: 14))
                                path.addQuadCurve(to: CGPoint(x: 166, y: 14), control: CGPoint(x: 88, y: -2))
                                path.addLine(to: CGPoint(x: 155, y: 65))
                                path.addQuadCurve(to: CGPoint(x: 21, y: 65), control: CGPoint(x: 88, y: 81))
                                path.closeSubpath()
                            }
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: height)
                }
                VStack(spacing: 0) {
                    Text(isWater ? "MEM" : "CPU")
                        .font(.system(size: 12, weight: .bold)).tracking(1)
                        .overlay(alignment: .leading) {
                            if memory == isWater {
                                Circle().fill(isWater ? Color.blue : Color.brown)
                                    .frame(width: 6, height: 6).offset(x: -13)
                            }
                        }
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(reading.map { String($0.percent) } ?? "—")
                            .font(.system(size: 32, weight: .heavy, design: .rounded)).monospacedDigit()
                        if reading != nil { Text("%").font(.system(size: 17, weight: .bold)) }
                    }
                }
                .foregroundStyle(LoungeStyle.ink)
                .frame(width: 102, height: 58)
                .printed(memory == isWater ? LoungeStyle.leaf : LoungeStyle.paper, radius: 20, depth: 2)
                .position(x: 88, y: 99)
            }
            .frame(width: 176, height: 137)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(isWater ? "Memory usage" : "CPU usage")
        .accessibilityValue(reading.map { "\($0.percent)%" } ?? "Unavailable")
        .accessibilityHint("Show history on the TV")
        .accessibilityIdentifier(isWater ? "memoryBowl" : "cpuBowl")
    }

    private var visitText: String? {
        switch link.visit.stage {
        case .home: VisitNotice.text(for: link.visit.outcome)
        case .leaving: "Heading to your Mac…"
        case .away: link.visit.acknowledged ? "Visiting your Mac" : "Heading to your Mac…"
        case .recalling, .coming: "Coming home…"
        }
    }

    @ViewBuilder private var visitCaption: some View {
        if let visitText {
            HStack {
                Text(visitText).accessibilityIdentifier("visitStatus")
                    #if DEBUG
                    .accessibilityValue(Text(verbatim: departureStart.map { String($0) } ?? ""))
                    #endif
                if link.visit.stage == .away || link.visit.stage == .leaving {
                    Button("Call Home") { link.callCatHome() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("callHome")
                }
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(.regularMaterial, in: Capsule())
        }
    }
}

/// The Mac's theme on the living room's walls and floor. A color blend keeps the art's brightness, so text on the wall
/// keeps its contrast; the window's sky is left as it is.
struct ThemeWash: View {
    let theme: LoungeTheme
    let dark: Bool

    var body: some View {
        let wash = theme.livingWash
        let color = Color(red: wash.red, green: wash.green, blue: wash.blue)
        ZStack {
            color.opacity(dark ? 0.22 : 0.34)
                .mask {
                    Path { path in
                        path.addRect(CGRect(x: 0, y: 0, width: 390, height: 540))
                        path.addRect(CGRect(x: 44, y: 100, width: 204, height: 158))
                    }
                    .fill(style: FillStyle(eoFill: true))
                }
            color.opacity(dark ? 0.14 : 0.22)
                .frame(width: 390, height: 304)
                .position(x: 195, y: 692)
        }
        .blendMode(.color)
        .frame(width: 390, height: 844)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// How much the drawn room is scaled to fit the screen, so controls inside it can keep their touch size.
struct RoomScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1

    /// The side, in the room's own points, of a control that is 44 points on screen at this scale.
    /// Rounded up with a point to spare, since the screen snaps the scaled frame to its pixels.
    static func touch(_ scale: CGFloat) -> CGFloat { scale >= 1 ? 44 : (44 / max(scale, 0.1)).rounded(.up) + 1 }
}

extension EnvironmentValues {
    var roomScale: CGFloat {
        get { self[RoomScaleKey.self] }
        set { self[RoomScaleKey.self] = newValue }
    }
}

/// Hands its content the side, in the drawn room's points, that a control needs to measure 44 points on screen.
struct RoomTouch<Content: View>: View {
    @Environment(\.roomScale) private var scale
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View { content(RoomScaleKey.touch(scale)) }
}
