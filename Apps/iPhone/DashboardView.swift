import MacLoungeKit
import SwiftUI

struct DashboardView: View {
    @ObservedObject var link: PhoneLink
    var weeklySource: WeeklySource? = nil
    let cafe: CafeVisit
    @Environment(\.scenePhase) private var cafePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @StateObject private var motion = MotionPreference()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var historyRange = HistoryRange.defaultRange
    #if DEBUG
    @State private var page: ManagementPage? = WeeklyPreviewSource.requested ? .weekly : nil
    #else
    @State private var page: ManagementPage?
    #endif
    @State private var selectedFile: String?
    @State private var approval: StorageFile?
    /// Whether the decision screen is open over the room.
    @State private var reviewingTeam = false
    /// Whether the question about receiving the Mac's requests is open over the room, on the same board.
    @State private var reviewingSharing = false
    /// The user closed the question without answering: the wand stays and opens it, and the cat does not raise its
    /// bubble again until there is an answer.
    @State private var sharingClosed = false
    /// The project question or a line to answer, open over the room.
    @State private var reviewingProjects = false
    @State private var reviewingMemory: MemoryReview?
    /// The cache offer the user opened, kept as opened: a choice goes only to it, and it still says what it was after
    /// the Mac took it back.
    @State private var reviewingCache: PhoneCacheChoice.Review?
    /// The Mac's outcome for the user's cache answer, open over the room.
    @State private var readingCacheOutcome = false
    @State private var reviewingReadGap: ReadGapPresentation?
    /// Questions the user closed without answering: the wand stays, the bubble does not come up again for them.
    @State private var closedCalls: Set<String> = []
    /// The request the user opened with Review, kept as its latest card. Choices go only to this request, and it is
    /// still described after the connection drops and the phone lets go of the card.
    @State private var openedTeam: LoungeCard?
    /// Whether this screen sent the user's approval of the opened request.
    @State private var approvedTeam = false
    /// Whether the last card of the opened request is one this iPhone confirmed. Kept when the connection drops, so the
    /// board still says the Mac may have started; a later card of the request says where it is instead.
    @State private var confirmedOpened = false

    // Use the same preference for the visit clock, the cat's poses and the readings.
    private var reduceMotion: Bool { systemReduceMotion || motion.appReduceMotion }

    fileprivate enum ManagementPage: String, Identifiable {
        case decorate, settings, connectionHelp, agent, weekly, storage

        var id: Self { self }

        var title: String {
            switch self {
            case .decorate: "Decorate Lounge"
            case .settings: "Settings"
            case .connectionHelp: "Connection Help"
            case .agent: "Mac Agent"
            case .weekly: "Weekly Review"
            case .storage: "Mac Storage"
            }
        }
    }

    /// The room's look: the Mac's appearance, else the one it last sent, else this iPhone's own setting.
    private var roomDark: Bool {
        link.darkAppearance ?? link.roomDark ?? (UIScreen.main.traitCollection.userInterfaceStyle == .dark)
    }

    var body: some View {
        Group {
            // A registered iPhone always opens on the living room: before the Mac first answers, while it does not,
            // with an older Mac, in landscape and at any text size. Only registration has a screen of its own.
            if cafe.showing, !cafe.inRoomReview, let snapshot = cafePage {
                CafeView(visit: cafe, page: snapshot, reduceMotion: reduceMotion,
                         current: currentCafeCard, open: openCafeCard)
                    .preferredColorScheme(roomDark ? .dark : .light)
            } else if link.isPaired {
                let dark = roomDark
                LivingRoomView(link: link, dark: dark, reduceMotion: reduceMotion,
                               range: $historyRange, memoryText: memory,
                               diskText: capacity(link.metrics?.diskFree),
                               review: keepsStoragePage ? { page = .storage } : nil,
                               lead: leadCall,
                               marked: catCalls.filter { $0 != leadCall },
                               decision: reviewingSharing ? sharingDecision : (reviewingTeam ? teamDecision : nil),
                               headerAbove: dynamicTypeSize > .large, layout: link.loungeLayout,
                               covered: page != nil, pendingReadGap: pendingReadGap, showReadGap: { id in
                                   if pendingReadGap == id { link.announceReadGap(id) }
                               }) {
                    roomHeader
                }
                // A page over the room hides the room from VoiceOver too.
                .accessibilityHidden(page != nil)
                .ignoresSafeArea()
                .preferredColorScheme(dark ? .dark : .light)
                .accessibilityHidden(page != nil)
            } else if link.registrationKnown {
                registration.preferredColorScheme(.light)
            } else {
                // The saved registration is not read yet: neither the room nor the registration screen.
                Color(uiColor: .systemBackground).ignoresSafeArea()
            }
        }
        .onChange(of: cafePhase, initial: true) { _, _ in updateCafe() }
        .onChange(of: link.isPaired) { _, _ in updateCafe() }
        .onChange(of: link.status == .live) { _, _ in updateCafe() }
        .onChange(of: cafe.showing && !cafe.inRoomReview && cafePage == nil) { _, hidden in
            if hidden { cafe.leave() }
        }
        .onChange(of: cafe.review(using: currentCafeCard)) { _, route in
            if route == nil { cafe.cancelCheck() }
        }
        .onChange(of: reviewingTeam) { _, open in if !open { cafe.returned() } }
        .task(id: cafe.deadline) { await cafe.waitForExpiry() }
        .onChange(of: link.catCue) { _, cue in
            guard cue != nil else { return }
            link.visitForCue(reduceMotion: reduceMotion)
        }
        .onChange(of: link.loungeCard) { _, card in
            // The opened request follows its own later states; another request leaves it as it was.
            if reviewingTeam, let card, let opened = openedTeam, TeamDecisionScreen.sameRequest(card, opened) {
                openedTeam = card
                confirmedOpened = link.confirmedTeam == card
            }
        }
        .onChange(of: link.confirmedTeam) { _, confirmed in
            if let confirmed, let opened = openedTeam, confirmed == link.loungeCard,
               TeamDecisionScreen.sameRequest(confirmed, opened) {
                confirmedOpened = true
            }
        }
        // Nothing left to ask: the user chose on the Mac, or the registration went. A lost connection keeps the question.
        .onChange(of: link.macSharing?.asks != true || !link.isPaired) { _, gone in
            if gone { reviewingSharing = false; sharingClosed = false }
        }
        .sheet(isPresented: $reviewingProjects, onDismiss: {
            if let question = link.macProjects, link.projectAnswer == nil {
                closedCalls.insert("projects:\(question.id):\(question.asking.joined(separator: ","))")
            }
        }) {
            if let question = link.macProjects {
                ProjectReadingSheet(question: question, choose: { link.chooseProjects($0, for: question.id); reviewingProjects = false },
                                    close: { reviewingProjects = false })
                    .id(question.id)
            }
        }
        .onChange(of: link.currentMemoryCard) { _, _ in reconcileMemory() }
        .onChange(of: reviewingMemory) { previous, _ in recordMemoryDismissal(previous) }
        .sheet(item: $reviewingMemory) { review in
            if review.item == link.currentMemoryCard {
                MemoryCardSheet(entry: review.item.entry, canAnswer: link.memoryCard == review.item,
                                answer: { answerMemory(review, $0, text: $1) },
                                close: { closeMemory(review) })
                    .id(review.id)
            }
        }
        .onChange(of: reviewingCache) { previous, current in
            if current == nil, let previous, link.canAnswerCache(previous) {
                closedCalls.insert("cache:\(previous.id)")
            }
        }
        .sheet(item: $reviewingCache, onDismiss: { cafe.returned() }) { review in
            CacheOfferSheet(link: link, review: review, close: { reviewingCache = nil })
        }
        .sheet(isPresented: $readingCacheOutcome, onDismiss: {
            guard let outcome = link.cache.outcome else { return }
            if outcome.isFinal { link.closeCacheOutcome() }
            else { closedCalls.insert("cache-result:\(outcome.offer):\(outcome.state.rawValue)") }
        }) {
            CacheOutcomeSheet(link: link, close: { readingCacheOutcome = false })
        }
        .sheet(item: $reviewingReadGap) { opened in
            ReadGapReview(link: link, opened: opened)
        }
        .onChange(of: link.canInviteCat) { _, canInvite in
            if canInvite { link.visitForCue(reduceMotion: reduceMotion) }
        }
        .task(id: teamScreen?.deadline) {
            guard let deadline = teamScreen?.deadline else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow) + 0.05))
                deadlineTick &+= 1
            } catch { return }
        }
        .onChange(of: keepsStoragePage) { _, keeps in
            if !keeps, page == .storage, signalReason == nil { page = nil }
        }
        .onChange(of: listedFiles) { _, files in
            if let selectedFile, !files.contains(selectedFile) { self.selectedFile = nil }
            if let shown = approval, !files.contains(shown.id) { approval = nil }
        }
        .fullScreenCover(item: $page) { current in
            NavigationStack {
                Group {
                    switch current {
                    case .decorate: DecorateLoungeView(layout: link.loungeLayout, fromMac: link.hasMacLounge,
                                                       storageProblem: link.loungeStorageProblem,
                                                       catIsHome: link.visit.stage == .home)
                    case .settings: MacSettingsView(link: link, cafe: cafe)
                    case .connectionHelp: ConnectionHelpView(link: link)
                    case .agent: PhoneAgentView(link: link)
                    case .weekly: WeeklyReviewPage(link: link, source: weeklySource, reduceMotion: reduceMotion)
                    case .storage: storagePage
                    }
                }
                .navigationTitle(current.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { page = nil }
                    }
                }
            }
            .preferredColorScheme(current == .weekly ? nil : (current == .storage && roomDark ? .dark : .light))
        }
    }

    /// The team.v1 card the Mac shows now, as the room says it.
    private var teamScreen: TeamDecisionScreen? {
        guard let card = link.loungeCard, card.kind == "team.v1" else { return nil }
        return TeamDecisionScreen(card: card, confirmed: link.confirmedTeam == card, live: link.status == .live,
                                  sending: link.loungeReply != nil, now: now)
    }

    /// Bumped when a decision's deadline passes, so the wand and the buttons change then without a new card.
    @State private var deadlineTick = 0
    private var now: Date {
        _ = deadlineTick
        return Date()
    }

    private var canTell: Bool {
        !reviewingTeam && !reviewingSharing && !reviewingProjects && reviewingMemory == nil && reviewingCache == nil
            && !readingCacheOutcome && reviewingReadGap == nil
    }

    /// A waiting suggestion is neither a call nor an announcement until its place in the room is visible.
    private var pendingReadGap: UUID? {
        guard canTell, page == nil, link.visit.stage == .home, let item = link.readGap,
              item.announcement == .waiting, catCalls.isEmpty else { return nil }
        return item.id
    }

    /// The signal the cat tells about. None while a decision or the question is open, and not the question once the user
    /// closed it without answering.
    private var leadCall: CatCall? {
        guard canTell else { return nil }
        return catCalls.first { call in
            // Seen episodes stay on the box for manual review, without a second bubble.
            if let work = link.workNotice, call.id == "work:\(work.id)", link.announcingWork != work.id { return false }
            if let alert = link.storage.pressure, alert.policy == 3, call.id == "box:\(alert.cueID)",
               link.announcingPressure != alert.cueID { return false }
            return !(sharingClosed && call.id == "sharing") && !closedCalls.contains(call.id)
        }
    }

    /// What the cat tells about, in the order of `CatSignal`: a waiting decision first, then something to clean up. Each
    /// lasts exactly as long as its record does, so nothing it says stays after its cause has gone.
    private var catCalls: [CatCall] {
        var calls: [CatCall] = []
        // Asked once per registration, before any card: the Mac sends none until the user chooses to receive them.
        if link.asksAboutSharing, link.loungeCard?.kind != "team.v1" {
            let question = TeamDecisionScreen.sharingQuestion()
            calls.append(CatCall(signal: .wand, id: "sharing", text: question.headline,
                                 actionID: "sharing-review", act: { reviewingSharing = true }))
        }
        // Only while the user can still act: a decision before its deadline, or an approval still in its undo time.
        if let card = link.loungeCard, let screen = teamScreen, let line = screen.catLine {
            calls.append(CatCall(signal: .wand, id: "team:\(card.id):\(card.generation)",
                                 // In the undo time the card's title only repeats the state the line says.
                                 text: line,
                                 title: [.deciding, .cannotDecide].contains(screen.phase) ? screen.notice : nil,
                                 keepsText: screen.phase == .cannotDecide,
                                 act: openTeamDecision))
        }
        // Nothing in a project is read until the user chose it here; a project added later is asked about once.
        if link.asksAboutProjects, let question = link.macProjects {
            calls.append(CatCall(signal: .wand, id: "projects:\(question.id):\(question.asking.joined(separator: ","))",
                                 text: "May I look at when your projects changed, to learn how you work?",
                                 title: "Projects to Read", actionID: "projects-review",
                                 act: { reviewingProjects = true }))
        }
        // One line at a time; nothing is used until the user says it is right.
        if let item = link.memoryCard {
            calls.append(CatCall(signal: .wand, id: item.callID,
                                 text: "I think I noticed something about how you work. Is it right?",
                                 title: "Something I Noticed", actionID: "memory-review",
                                 act: { openMemory(item) }))
        }
        // One build cache in a folder the user chose, while it can still be answered.
        if let offer = link.cacheOffer {
            let review = PhoneCacheChoice.Review(offer: offer, session: link.cacheChoice.session)
            calls.append(CatCall(signal: .box, id: "cache:\(offer.id)",
                                 text: "I found build files in \(offer.project) you can move to the Trash. Take a look?",
                                 title: "Build Files", actionTitle: "Review", actionID: "cache-review",
                                 act: { reviewingCache = review }))
        }
        let storage = link.storage
        if let alert = storage.pressure, alert.policy != 3 || link.status == .live {
            calls.append(CatCall(signal: .box, id: "box:\(alert.cueID.uuidString)",
                                 text: "\(alert.name) on your Mac. Review what takes the space.",
                                 actionTitle: "Review Files", actionID: "boxReview",
                                 act: keepsStoragePage ? { page = .storage } : nil))
        } else if storage.pressure == nil, let notice = storage.openSuggestion {
            calls.append(CatCall(signal: .box, id: "box:\(notice.id.uuidString)",
                                 text: "Your Mac is low on disk space. Review what takes the space.",
                                 actionTitle: "Review Files", actionID: "boxReview",
                                 act: keepsStoragePage ? { page = .storage } : nil))
        }
        if let note = link.workNotice, !note.attachedToOffer {
            calls.append(CatCall(signal: .box, id: "work:\(note.id)", text: note.question,
                                 actionTitle: "View Details", actionID: "work-review",
                                 act: { page = .storage }))
        }
        // What the Mac did with the answer, until the user read it; low disk space is told first.
        if link.cacheOffer == nil, let outcome = link.cache.outcome {
            calls.append(CatCall(signal: .box, id: "cache-result:\(outcome.offer):\(outcome.state.rawValue)",
                                 text: link.cache.catLine ?? outcome.catLine, title: "Build Files", actionTitle: "See What Happened",
                                 actionID: "cache-result", act: { readingCacheOutcome = true }))
        }
        // The bell waits behind every existing request and result. A later detection is only a list update.
        if calls.isEmpty, let item = link.readGap, item.announcement == .visible, page == nil, link.visit.stage == .home {
            calls.append(CatCall(signal: .bell, id: "read-gap:\(item.id)", text: "Watch for missed free space readings?",
                                 actionTitle: "Review", actionID: "gap-review", act: {
                                     if link.openReadGap(item) { reviewingReadGap = item }
                                 }))
        }
        return calls
    }

    private func openTeamDecision() {
        openedTeam = link.loungeCard?.kind == "team.v1" ? link.loungeCard : nil
        approvedTeam = false
        confirmedOpened = openedTeam != nil && link.confirmedTeam == openedTeam
        reviewingTeam = openedTeam != nil
    }

    /// The decision screen for the card the Mac shows now. A card that went away, or a lost connection, is said there
    /// instead of closing the screen under the user.
    private var teamDecision: TeamDecision {
        TeamDecision(
            screen: TeamDecisionScreen(card: link.loungeCard, opened: openedTeam, approved: approvedTeam,
                                       confirmed: link.loungeCard.map { link.confirmedTeam == $0 } ?? confirmedOpened,
                                       live: link.status == .live, sending: link.loungeReply != nil, now: now),
            decide: { [link, openedTeam] action in
                // Only the request the user opened: a different request or version that arrived meanwhile has not
                // been read here. PhoneLink checks the exact card again before anything is sent.
                guard let card = link.loungeCard, let opened = openedTeam,
                      TeamDecisionScreen.sameRequest(card, opened) else { return }
                // Recorded only when the approval really went out: PhoneLink sends nothing the card does not allow.
                if link.chooseTeam(action.rawValue, on: card), action == .approve { approvedTeam = true }
            },
            close: {
                reviewingTeam = false
                openedTeam = nil
                approvedTeam = false
                confirmedOpened = false
            })
    }

    private func openMemory(_ item: MemoryControls.Item) {
        guard reviewingMemory == nil, item == link.memoryCard else { return }
        reviewingMemory = MemoryReview(item: item)
    }

    private func answerMemory(_ review: MemoryReview, _ action: MemoryAnswer.Action, text: String?) {
        guard reviewingMemory == review, link.answerMemory(review.item, action, text: text) else { return }
        reviewingMemory = nil
    }

    private func closeMemory(_ review: MemoryReview) {
        if reviewingMemory == review { reviewingMemory = nil }
    }

    private func reconcileMemory() {
        if let review = reviewingMemory, review.item != link.currentMemoryCard { reviewingMemory = nil }
    }

    private func recordMemoryDismissal(_ previous: MemoryReview?) {
        guard reviewingMemory == nil, let previous, previous.item == link.currentMemoryCard else { return }
        closedCalls.insert(previous.item.callID)
    }

    /// The question on the board. An answer goes to the Mac with the next status; the cat does not ask again.
    private var sharingDecision: TeamDecision {
        TeamDecision(screen: .sharingQuestion(live: link.canChooseSharing),
                     decide: { [link] action in
                         guard link.macSharing == .notAsked,
                               link.chooseSharing(action == .approve ? .receive : .decline) else { return }
                         reviewingSharing = false
                     },
                     close: { closeSharing() })
    }

    /// Back to the room without an answer: nothing is sent and the question stays to answer from the wand.
    private func closeSharing() {
        reviewingSharing = false
        sharingClosed = true
    }

    /// Disk space and the storage suggestion, opened from the drive in the room or the storage signal.
    private var storagePage: some View {
        ScrollView {
            if let note = link.workNotice, !note.attachedToOffer {
                workDetails(note, link: link).padding([.top, .horizontal], 16)
            }
            StorageCard(flow: link.storage, diskFree: link.metrics?.diskFree, isLive: link.status == .live,
                        selected: $selectedFile, request: { link.requestStorage($0) },
                        reviewMove: { approval = $0 }, checkAgain: { link.checkMoveAgain() },
                        stopChecking: { link.stopCheckingMove() })
                .padding(19)
        }
        .background(LoungeStyle.page.ignoresSafeArea())
        .sheet(item: $approval) { file in
            StorageMoveApproval(file: file, folder: link.storage.listing?.folder ?? "the folder",
                                destinations: link.storage.listing?.destinations ?? []) { disk in
                link.requestStorage(.move(file: file.id, destination: disk.id))
            }
        }
    }

    /// Registration: the one screen an iPhone without a registered Mac shows.
    private var registration: some View {
        ScrollView {
            VStack(spacing: 0) {
                header.padding(.bottom, 12)
                if let error = link.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(DeviceFinish.caseWarning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 12)
                }
                pairing
                VStack(spacing: 12) {
                    Text("Try a first assignment without registering.")
                        .font(.subheadline).foregroundStyle(LoungeStyle.muted)
                        .multilineTextAlignment(.center)
                    PracticeRoomButton(.first)
                        .buttonStyle(LoungeAction(fill: LoungeStyle.surface))
                }
                .padding(.top, 28)
            }
            .frame(maxWidth: 460)
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(LoungeStyle.page.ignoresSafeArea())
    }

    /// What Keep Awake is doing on the Mac, with a way to stop it at once.
    private func keepAwakeLine(_ text: String) -> some View {
        HStack(spacing: 6) {
            // One element: the cup is decoration, and the line reads as what Keep Awake is doing.
            Label(text, systemImage: "cup.and.saucer")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
                .accessibilityIdentifier("keepAwakeStatus")
            Button("Stop") { link.stopKeepAwake() }
                .frame(minWidth: 44, minHeight: 44)
                .disabled(link.keepAwakeStop != nil && link.keepAwakeStop == link.keepAwake?.id)
                .accessibilityLabel("Stop Keep Awake")
                .accessibilityIdentifier("keepAwakeStop")
        }
    }

    /// Keep the connection and menu at the edges. The window, cat and readings stay between them.
    @ViewBuilder private var connection: some View {
        if link.status == .live {
            Button { page = .connectionHelp } label: {
                HStack(spacing: 6) {
                    Image(systemName: statusIcon)
                        .font(.system(size: 19, weight: .semibold))
                        .frame(width: 22)
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .heavy))
                        .frame(width: 22, height: 22)
                        .foregroundStyle(LoungeStyle.ink)
                        .background(LoungeStyle.lime, in: Circle())
                }
                .padding(.horizontal, 11)
                .frame(height: 44)
                .printed(LoungeStyle.page, radius: 23, depth: 2, line: LoungeStyle.text)
                .contentShape(Capsule())
            }
            .accessibilityLabel(statusTitle)
            .accessibilityHint("Opens Connection Help")
            .accessibilityIdentifier("linkStatus")
        } else {
            HStack(spacing: 8) {
                Image(systemName: link.status == .waiting ? "clock" : "pause.fill")
                    .frame(width: 26, height: 26).background(LoungeStyle.butter, in: Circle())
                    .foregroundStyle(LoungeStyle.ink).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(link.status == .waiting ? "Waiting for Mac" : "Updates Paused")
                        .accessibilityLabel(statusTitle)
                        .accessibilityIdentifier("linkStatus")
                    if link.status == .waiting {
                        Text("USB or Wi-Fi").accessibilityHidden(true)
                    } else if let last = link.lastReading {
                        Text("\(last.route.displayName) · \(last.date.formatted(date: .omitted, time: .shortened))")
                            .accessibilityLabel("Last \(last.route.displayName) update · \(last.date.formatted(date: .abbreviated, time: .shortened))")
                            .accessibilityIdentifier("lastReading")
                    }
                }
                .font(.system(.footnote, design: .rounded, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 5)
                Button { page = .connectionHelp } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 21, weight: .semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Connection Help")
                .accessibilityIdentifier("connectionHelp")
            }
            .padding(.leading, 10)
            .printed(LoungeStyle.page, radius: 23, depth: 2, line: LoungeStyle.text)
        }
    }

    private func updateCafe() {
        cafe.activate(paired: link.isPaired, active: cafePhase == .active, live: link.status == .live)
    }

    // The room keeps its open question or page. An empty publication has no entrance.
    private var cafePage: CottageEvidenceIndex.Snapshot? {
        guard link.isPaired, cafePhase == .active, page == nil, canTell, approval == nil,
              let snapshot = cafe.page, !snapshot.events.isEmpty,
              let deadline = cafe.deadline, deadline > .now,
              link.status == .live || snapshot.offline else { return nil }
        return snapshot
    }

    private func currentCafeCard(_ card: CafeRoute.Card) -> Bool {
        guard cafe.showing, link.status == .live, cafePage?.offline == false else { return false }
        switch card {
        case .cache(let review):
            return review.cafeReview(for: link.currentOffer(for: review)) != nil
        case .team(let request):
            guard link.loungeCard == request, link.loungeReply == nil, let screen = teamScreen,
                  screen.phase == .deciding, !screen.actions.isEmpty, let deadline = screen.deadline else { return false }
            return deadline > Date()
        }
    }

    private func openCafeCard(_ card: CafeRoute.Card) {
        guard cafe.inRoomReview, currentCafeCard(card) else { cafe.returned(); return }
        switch card {
        case .cache(let review):
            reviewingCache = review.cafeReview(for: link.currentOffer(for: review))
            if reviewingCache == nil { cafe.returned() }
        case .team: openTeamDecision()
        }
    }

    private var roomHeader: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                connection
                Spacer(minLength: 0)
                if !reviewingTeam, !reviewingSharing, !cafe.showing, cafePage != nil {
                    CafeEntrance(visit: cafe).fixedSize()
                }
                Group {
                    if reviewingTeam || reviewingSharing {
                        Button { if reviewingSharing { closeSharing() } else { reviewingTeam = false } } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 17, weight: .bold))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .accessibilityLabel("Back to the room")
                        .accessibilityIdentifier("team-close")
                    } else {
                        managementMenu(ink: LoungeStyle.text)
                    }
                }
                .printed(LoungeStyle.page, radius: 22, depth: 2, line: LoungeStyle.text)
            }
            .font(.system(.subheadline, design: .rounded, weight: .bold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(LoungeStyle.text)
            .buttonStyle(LoungePress())
            .padding(.horizontal, 16)
            if let error = link.errorMessage {
                Text(error).padding(7).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
            }
            // A Mac action's result stays in view while updates pause, as it did on the earlier dashboard.
            if let feedback = link.actionQueue.feedback, let action = link.actionQueue.lastAction {
                Text(feedback.title(for: action)).padding(7).background(.regularMaterial, in: Capsule())
                    .accessibilityIdentifier("actionFeedback")
            }
            if let keepAwake = link.keepAwake {
                keepAwakeLine(keepAwake.text).padding(7).background(.regularMaterial, in: Capsule())
            }
            if showsStorageSignal { storageSignal.background(.regularMaterial, in: Circle()) }
        }
        .font(.footnote.weight(.semibold))
        .tint(.primary)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "cable.connector")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
            Text("MacLounge")
                .font(.system(.headline, design: .rounded).weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .accessibilityAddTraits(.isHeader)
            Spacer()
        }
        .frame(minHeight: 32)
        .padding(.leading, 5)
        .foregroundStyle(DeviceFinish.caseInk)
    }

    // A UIKit menu whose rows are built when it opens. The once-a-second poll and a Mac coming online never replace
    // an open menu, so a row the user taps always acts; SwiftUI's Menu replaced the open menu whenever a row's state
    // changed, and the replaced menu took no taps.
    private func managementMenu(ink: Color) -> some View {
        ManagementMenu(ink: ink) { [link] in
            ManagementMenu.Rows(
                live: link.status == .live, actionPending: link.actionQueue.isPending,
                canInviteCat: link.canInviteCat)
        } choose: { [link] choice in
            switch choice {
            case let .page(target): page = target
            case let .action(action):
                if link.status == .live, !link.actionQueue.isPending { link.request(action) }
            case .invite:
                if link.canInviteCat { link.inviteCat(reduceMotion: reduceMotion) }
            }
        }
        .frame(width: 44, height: 44)
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 0) {
                Text("Register Your Mac")
                    .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                LoungeImages.swiftUI("living-mac-hello")?.resizable().scaledToFit()
                    .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? 0 : 158).accessibilityHidden(true)
            }
            .foregroundStyle(LoungeStyle.ink)
            .padding(.leading, 19).padding(.vertical, 14)
            .printed(LoungeStyle.butter)
            Text("Registration lets this iPhone see Mac readings and run Mac actions.")
                .foregroundStyle(LoungeStyle.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("registrationAccess")
            VStack(alignment: .leading, spacing: 14) {
                Label("Connect your unlocked iPhone to your Mac with a USB data cable.", systemImage: "cable.connector")
                Divider()
                Label("Open MacLounge on your Mac and select this iPhone.", systemImage: "macbook")
            }
            .fixedSize(horizontal: false, vertical: true)
            .paperCard()
            if let code = link.pairingCode {
                Text(code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(LoungeStyle.ink)
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    .accessibilityIdentifier("pairingCode")
                Text("Enter this code on your Mac within two minutes, then click Register.")
                    .foregroundStyle(LoungeStyle.text)
            }
            Button(link.pairingCode == nil ? "Show Registration Code" : "Generate New Code") {
                link.beginPairing()
            }
            .buttonStyle(LoungeAction())
            .accessibilityIdentifier("pairingButton")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(LoungeStyle.text)
    }

    private var listedFiles: [String] { (link.storage.listing?.files ?? []).map { $0.id } }

    /// While a suggestion is open the box in the room carries it and opens the same page, at every text size and
    /// wherever the cat is, so the header shows no second button for it. A move that needs a look or a finished move
    /// has no box, so only those keep the header button.
    private var showsStorageSignal: Bool {
        switch signalReason {
        case nil, .suggestion: false
        case .unconfirmedMove, .moveResult: true
        }
    }

    /// A warning or move result remains reachable even when the disk reading is absent.
    private enum SignalReason { case suggestion, unconfirmedMove, moveResult(StorageReply.Outcome) }

    private var signalReason: SignalReason? {
        let storage = link.storage
        if storage.openSuggestion != nil || storage.pressure != nil { return .suggestion }
        if storage.unresolvedMove != nil { return .unconfirmedMove }
        if let result = latestMoveResult { return .moveResult(result.outcome) }
        return nil
    }

    /// The result of the latest move while it is what the storage page shows.
    private var latestMoveResult: StorageReply? {
        let storage = link.storage
        guard let move = storage.move, let result = storage.result, result.request == move.request.id else { return nil }
        return result
    }

    /// Older Macs can send capacity without sharing files. A missing capacity sample,
    /// on the other hand, does not revoke sharing or end an active review.
    private var canReviewDisk: Bool {
        link.metrics != nil && !link.storage.hidesNames
    }

    private var keepsStoragePage: Bool {
        let storage = link.storage
        if canReviewDisk || storage.notice != nil || storage.pressure != nil || storage.unresolvedMove != nil { return true }
        return latestMoveResult != nil
    }

    /// Switches the LCD between the readings and the storage suggestion, beside the status apple.
    private var storageSignal: some View {
        Button {
            page = .storage
        } label: {
            Image(systemName: signalSymbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(signalIsCalm ? DeviceFinish.signal : DeviceFinish.warning)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A 44-point target within the apple's 42-point line height.
        .padding(.vertical, -1)
        .accessibilityLabel(signalLabel)
        .accessibilityValue(signalValue)
        .accessibilityIdentifier("storageSignal")
    }

    /// A finished move is a result, not a warning: its signal is calm, unlike a suggestion or a move that needs a look.
    private var signalIsCalm: Bool {
        if case .moveResult(.moved) = signalReason { return true }
        return false
    }

    private var signalSymbol: String {
        if case .moveResult(.moved) = signalReason { return "externaldrive.badge.checkmark" }
        return "externaldrive.badge.exclamationmark"
    }

    private var signalLabel: String {
        switch signalReason {
        case .suggestion, nil: "Show Storage Suggestion"
        case .unconfirmedMove: "Show Move Status"
        case .moveResult: "Show Move Result"
        }
    }

    /// The general state only, so it never names a file or disk, also while disk space is not shared.
    private var signalValue: String {
        switch signalReason {
        case .suggestion, nil: "Low disk space on your Mac"
        case .unconfirmedMove: "Not confirmed yet"
        case let .moveResult(outcome):
            switch outcome {
            case .moved: "File moved"
            case .needsAttention: "Needs attention"
            case .unknown: "Not confirmed yet"
            default: "Nothing was moved"
            }
        }
    }

    private var statusIcon: String {
        switch link.activeRoute {
        case .usb: "cable.connector"
        case .wifi: "wifi"
        case nil: "laptopcomputer"
        }
    }

    private var statusTitle: String {
        switch link.status {
        case .waiting: link.isPaired ? "Waiting for USB or Wi-Fi" : "Waiting for USB"
        case .live: link.activeRoute.map { "Connected via \($0.displayName)" } ?? "Connected"
        case .stale: "Updates Paused"
        }
    }

    private var memory: String {
        guard let metrics = link.metrics, let used = metrics.memoryUsed else { return "—" }
        return "\(capacity(used)) / \(capacity(metrics.memoryTotal))"
    }

    private func capacity(_ value: UInt64?) -> String {
        guard let value else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .decimal)
    }
}

private struct LastReadingLabel: View {
    let link: PhoneLink

    var body: some View {
        if let last = link.lastReading {
            Text("Last \(last.route.displayName) update · \(last.date.formatted(date: .abbreviated, time: .shortened))")
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ConnectionHelpView: View {
    @ObservedObject var link: PhoneLink

    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 10) {
                if link.status == .live {
                    Text(link.activeRoute.map { "Connected via \($0.displayName)" } ?? "Connected")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("recoveredConnection")
                    Text("Your Mac is sending readings. You can return to the dashboard.")
                } else {
                    Text(link.status == .stale ? "Updates Paused" : "Waiting for USB or Wi-Fi")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("helpConnectionStatus")
                    LastReadingLabel(link: link)
                        .accessibilityIdentifier("helpLastReading")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text("Your Mac is still registered. Open MacLounge on your Mac and keep this screen open. Readings resume automatically.")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(LoungeStyle.ink)
            .printed(link.status == .live ? LoungeStyle.leaf : LoungeStyle.butter)
            SettingsSection(title: "USB", symbol: "cable.connector") {
                Text("Use a cable that supports data. Unlock your iPhone and tap Trust if prompted.")
                    .accessibilityIdentifier("usbRecovery")
            }
            Divider()
            SettingsSection(title: "Wi-Fi", symbol: "wifi") {
                Text("Join the same Wi-Fi network as your Mac. Allow Local Network access for MacLounge on your iPhone and on your Mac if prompted.")
                    .accessibilityIdentifier("wifiRecovery")
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open iPhone Settings", destination: url)
                        .buttonStyle(LoungeAction.neutral)
                        .tint(LoungeStyle.text)
                        .accessibilityIdentifier("wifi-settings")
                }
            }
        }
    }
}

private struct MacSettingsView: View {
    @ObservedObject var link: PhoneLink
    let cafe: CafeVisit
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false
    @AccessibilityFocusState(for: .voiceOver) private var sharingFailureFocused: Bool
    @State private var choosingProjects = false
    @State private var reviewingReadGap: ReadGapPresentation?
    @AccessibilityFocusState(for: .voiceOver) private var memoryFailureFocused: Bool

    var body: some View {
        ScrollViewReader { reader in
            settings.onChange(of: link.sharingUnsaved, initial: true) { _, failed in
                if failed { reader.scrollTo("sharing-unsaved", anchor: .center) }
                sharingFailureFocused = failed
            }
            .onChange(of: link.memoryUnsaved) { _, failed in
                if failed { reader.scrollTo("memory-unsaved", anchor: .top) }
                memoryFailureFocused = failed
            }
        }
        .onDisappear { link.dismissSharingRetry() }
    }

    private var settings: some View {
        SettingsPage {
            SettingsSection(title: "Connection", symbol: "laptopcomputer") {
                if let error = link.errorMessage {
                    Text(error).foregroundStyle(LoungeStyle.warning)
                }
                NavigationLink {
                    ConnectionHelpView(link: link)
                        .navigationTitle("Connection Help")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    HStack {
                        Text("Connection Help")
                        Image(systemName: "chevron.forward").font(.subheadline.bold()).accessibilityHidden(true)
                    }
                }
                .buttonStyle(LoungeAction(fill: LoungeStyle.sky))
                .accessibilityLabel("Connection Help")
                Button("Remove Registered Mac", role: .destructive) { confirmReset = true }
                    .buttonStyle(LoungeAction.destructive)
            }
            // The Mac reports the current setting. Saving it may still have failed.
            if let saved = link.macSharing {
                SettingsSection(title: "Requests", symbol: "tray") {
                    Toggle("Receive requests and updates from your Mac",
                           isOn: Binding(get: { (link.sharingAnswer?.choice ?? saved).sends },
                                         set: { link.chooseSharing($0 ? .receive : .decline) }))
                        .tint(Color(red: 0.16, green: 0.43, blue: 0.26))
                        .frame(minHeight: 44)
                        .fixedSize(horizontal: false, vertical: true)
                        .disabled(!link.canChooseSharing)
                        .accessibilityIdentifier("sharing-toggle")
                        .accessibilityHint("Turn off to stop receiving requests and updates on this iPhone.")
                    if link.sharingAnswer != nil {
                        Text("Waiting for your Mac to confirm this choice.").foregroundStyle(LoungeStyle.muted)
                            .accessibilityIdentifier("sharing-waiting")
                    } else if let problem = link.sharingProblem {
                        Text(problem).foregroundStyle(LoungeStyle.warning)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("sharing-unsaved")
                            .accessibilityFocused($sharingFailureFocused)
                            .id("sharing-unsaved")
                        if let id = link.sharingRetryID {
                            Button { link.retrySharingStop(id) } label: {
                                Text("Save the Off Setting").frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(LoungeAction())
                            .accessibilityLabel("Save the off setting for requests and updates")
                            .accessibilityHint("Asks your Mac to save the off setting without turning it on.")
                            .accessibilityIdentifier("sharing-retry-stop")
                        }
                    }
                    Text("Receiving a request doesn’t approve it.")
                        .font(.callout).foregroundStyle(LoungeStyle.muted)
                }
                .paperCard()
            }
            if let item = link.readGap {
                ReadGapSetting(link: link, item: item) {
                    if link.openReadGap(item) { reviewingReadGap = item }
                }
            } else if let issue = link.readGapIssue {
                ReadGapListSection {
                    ReadGapHistoryNotice(issue: issue, check: link.recheckReadGapHistory)
                }
            }
            if let question = link.macProjects {
                SettingsSection(title: "Projects", symbol: "folder") {
                    let names = question.projects.filter { question.reading.contains($0.id) }.map(\.name)
                    Text(names.isEmpty ? "MacLounge reads no projects."
                         : "MacLounge reads when commits were made, and by whom, in: " + names.joined(separator: ", "))
                        .accessibilityIdentifier("projects-summary")
                    if link.projectAnswer != nil {
                        Text("Sending your choice to your Mac.").foregroundStyle(LoungeStyle.muted)
                    } else if question.paused == true {
                        Text("Reading paused. Your Mac couldn’t verify the last choice. Choose Projects again to save a choice, including Read None.")
                            .foregroundStyle(LoungeStyle.warning)
                            .accessibilityIdentifier("projects-paused")
                    } else if question.unsaved ?? link.projectsUnsaved {
                        Text("Your Mac couldn’t save this choice. No new projects were added. Use Choose Projects to try again, or tap Read None there to stop all reading. If your Mac can’t write any changes, your previous choice may return on restart.")
                            .foregroundStyle(LoungeStyle.warning)
                            .accessibilityIdentifier("projects-unsaved")
                    }
                    if !names.isEmpty {
                        Text("To stop reading all projects, choose Read None.")
                            .font(.callout).foregroundStyle(LoungeStyle.muted)
                    }
                    Button("Choose Projects…") { choosingProjects = true }
                        .buttonStyle(LoungeAction.neutral)
                        .disabled(link.status != .live || question.projects.isEmpty)
                        .accessibilityIdentifier("projects-choose")
                }
            }
            // A receipt describes one answer, not a line we can safely name here.
            // Only the Mac's current list below tells what was kept or deleted.
            if link.memoryAnswer != nil {
                Text("Waiting for your Mac to save your choice about a line.")
                    .foregroundStyle(LoungeStyle.muted)
                    .accessibilityIdentifier("memory-sending")
            } else if link.memoryUnsaved {
                Text("Your Mac couldn’t save your choice about a line. This iPhone won’t resend it automatically. Choose again to retry.")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(LoungeStyle.warning)
                    .accessibilityIdentifier("memory-unsaved")
                    .accessibilityFocused($memoryFailureFocused)
                    .id("memory-unsaved")
            }
            if let memory = link.memoryControls {
                if !memory.kept.isEmpty {
                    SettingsSection(title: "What MacLounge Understood", symbol: "quote.opening") {
                        ForEach(memory.kept) { item in
                            VStack(alignment: .leading, spacing: 12) {
                                Divider()
                                Text(item.entry.text)
                                Button("Delete", role: .destructive) { link.answerMemory(item, .delete) }
                                    .buttonStyle(LoungeAction.destructive)
                                    .disabled(link.status != .live || link.memoryAnswer != nil)
                                    .accessibilityValue(Text(item.entry.text))
                                    .accessibilityIdentifier("memory-kept-delete")
                            }
                        }
                    }
                }
                if !memory.deleted.isEmpty {
                    SettingsSection(title: "Deleted Lines", symbol: "trash") {
                        ForEach(memory.deleted) { item in
                            VStack(alignment: .leading, spacing: 12) {
                                Divider()
                                Text(item.entry.suggestAgain ? "Will be suggested again when there is new evidence."
                                     : "A line you deleted. It won’t be suggested again.")
                                if !item.entry.suggestAgain {
                                    Button("Suggest Again") { link.answerMemory(item, .suggestAgain) }
                                        .buttonStyle(LoungeAction.neutral)
                                        .disabled(link.status != .live || link.memoryAnswer != nil)
                                        .accessibilityIdentifier("memory-suggest-again")
                                }
                            }
                        }
                    }
                }
            }
            SettingsSection(title: "Team Café", symbol: "cup.and.saucer.fill") {
                Text(cafe.activityStatus)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cafe-availability")
            }
        }
        .sheet(item: $reviewingReadGap) { opened in
            ReadGapReview(link: link, opened: opened)
        }
        .sheet(isPresented: $choosingProjects) {
            if let question = link.macProjects {
                ProjectReadingSheet(question: question, choose: { link.chooseProjects($0, for: question.id); choosingProjects = false },
                                    close: { choosingProjects = false })
                    .id(question.id)
            }
        }
        .alert("Remove this Mac?", isPresented: $confirmReset) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Mac", role: .destructive) {
                link.forgetMac()
                if !link.isPaired { dismiss() }
            }
        } message: {
            Text("To connect again, you’ll need a USB data cable and a new registration code. If updates paused, try Connection Help first.")
        }
    }
}

extension MacAction {
    var title: String {
        switch self {
        case .openFolder: "Open Folder"
        case .showWindows: "Show All Windows"
        case .captureScreen: "Capture Screen"
        }
    }

    var icon: String {
        switch self {
        case .openFolder: "folder"
        case .showWindows: "rectangle.3.group"
        case .captureScreen: "camera"
        }
    }
}

private extension ActionQueue.Feedback {
    func title(for action: MacAction) -> String {
        switch self {
        case .sending: "Waiting for the Mac…"
        case .result(.completed):
            switch action {
            case .openFolder: "Folder opened on Mac."
            case .showWindows: "Mission Control opened."
            case .captureScreen: "Screenshot saved on Mac."
            }
        case .result(.screenRecordingDenied): "Allow screen recording on your Mac to take a screenshot."
        case .result(.failed): "\(action.title) failed. Check MacLounge on your Mac."
        case .unconfirmed: "MacLounge could not confirm \(action.title)."
        }
    }
}

/// Hides a view from VoiceOver only while `hidden` is set. An explicit `accessibilityHidden(false)` would override
/// the readings card's hidden layer and expose both CPU and Memory graphs at once.
private struct HiddenFromVoiceOver: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden {
            content.accessibilityHidden(true)
        } else {
            content
        }
    }
}

/// The dashboard's menu. Its rows are read when it opens, from the state as it is then, and the menu object itself
/// stays the same across updates, so an open menu is never swapped out under the user's finger.
private struct ManagementMenu: UIViewRepresentable {
    struct Rows {
        var live: Bool
        var actionPending: Bool
        var canInviteCat: Bool
    }

    enum Choice {
        case page(DashboardView.ManagementPage)
        case action(MacAction)
        case invite
    }

    let ink: Color
    let rows: () -> Rows
    let choose: (Choice) -> Void

    final class Coordinator {
        var rows: () -> Rows
        var choose: (Choice) -> Void

        init(rows: @escaping () -> Rows, choose: @escaping (Choice) -> Void) {
            self.rows = rows
            self.choose = choose
        }

        func elements() -> [UIMenuElement] {
            let now = rows()
            let pick = choose
            func item(_ title: String, _ icon: String, disabled: Bool = false, _ choice: Choice) -> UIAction {
                UIAction(title: title, image: UIImage(systemName: icon), attributes: disabled ? .disabled : []) { _ in
                    pick(choice)
                }
            }
            let actionsOff = !now.live || now.actionPending
            var out: [UIMenuElement] = [
                item("Mac Agent", "sparkles", .page(.agent)),
                item("Weekly Review", "calendar", .page(.weekly)),
                UIMenu(title: "Mac Actions", image: UIImage(systemName: "macwindow"),
                       children: MacAction.allCases.map { item($0.title, $0.icon, disabled: actionsOff, .action($0)) }),
                item("Invite to Your Mac", "pawprint", disabled: !now.canInviteCat, .invite),
            ]
            out.append(item("Decorate Lounge", "paintbrush", .page(.decorate)))
            out.append(item("Settings", "gearshape", .page(.settings)))
            return out
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(rows: rows, choose: choose) }

    func makeUIView(context: Context) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "ellipsis")
        configuration.contentInsets = .zero
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20, weight: .bold)
        let button = UIButton(configuration: configuration)
        let coordinator = context.coordinator
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { completion in
            completion(coordinator.elements())
        }])
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = "MacLounge Menu"
        button.accessibilityIdentifier = "managementMenu"
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
            button.setContentHuggingPriority(.required, for: axis)
            button.setContentCompressionResistancePriority(.required, for: axis)
        }
        return button
    }

    // The same 44 point square the SwiftUI label had, whatever height the header row offers.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        CGSize(width: 44, height: 44)
    }

    func updateUIView(_ button: UIButton, context: Context) {
        // The closures change with every update; the menu does not.
        context.coordinator.rows = rows
        context.coordinator.choose = choose
        button.tintColor = UIColor(ink)
    }
}

/// A new presentation always starts with fresh SwiftUI editing state, even for the same line.
private struct MemoryReview: Identifiable, Equatable {
    let id = UUID()
    let item: MemoryControls.Item
}

/// Which projects MacLounge may read, chosen once on this iPhone. What is read and what never is is said first; nothing
/// is chosen for the user.
struct ProjectReadingSheet: View {
    let question: ProjectQuestion
    let choose: ([String]) -> Void
    let close: () -> Void
    @State private var chosen: Set<String>

    init(question: ProjectQuestion, choose: @escaping ([String]) -> Void, close: @escaping () -> Void) {
        self.question = question
        self.choose = choose
        self.close = close
        _chosen = State(initialValue: Set(question.reading))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Activity access", systemImage: "lock.shield")
                            .font(.system(.title2, design: .rounded, weight: .bold))
                        Text("MacLounge can look at when commits were made in these projects, and by whom, to learn how you work.")
                        Text("It never reads code, changes, commit messages, conversations, passwords or files.")
                            .font(.callout.weight(.medium))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(18).foregroundStyle(LoungeStyle.ink).printed(LoungeStyle.sky)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("projects-explain")
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Projects on Your Mac", systemImage: "folder").font(.headline)
                        ForEach(question.projects, id: \.id) { project in
                            Divider()
                            Toggle(project.name, isOn: Binding(
                                get: { chosen.contains(project.id) },
                                set: { if $0 { chosen.insert(project.id) } else { chosen.remove(project.id) } }))
                                .tint(Color(red: 0.16, green: 0.43, blue: 0.26))
                                .frame(minHeight: 44)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("project-toggle")
                        }
                    }
                    .paperCard()
                    Text("Projects added later are asked about here first. You can change this in Settings.")
                        .foregroundStyle(LoungeStyle.muted)
                    Button("Read Selected Projects") { choose(question.projects.map(\.id).filter(chosen.contains)) }
                        .buttonStyle(LoungeAction()).disabled(chosen.isEmpty)
                        .accessibilityIdentifier("projects-read")
                    Button("Read None") { choose([]) }
                        .buttonStyle(LoungeAction(fill: .white))
                        .accessibilityIdentifier("projects-none")
                }
                .padding(19)
            }
            .foregroundStyle(LoungeStyle.text).background(LoungeStyle.page.ignoresSafeArea())
            .navigationTitle("Projects to Read")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { close() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Back to the room")
                        .accessibilityIdentifier("projects-close")
                }
            }
        }
        .accessibilityIdentifier("projectsBoard")
    }
}

/// One line MacLounge understood, with how much it rests on. Right keeps it, Fix keeps the user's own words, Delete
/// keeps it from being suggested again.
struct MemoryCardSheet: View {
    let entry: MemoryEntry
    let canAnswer: Bool
    let answer: (MemoryAnswer.Action, String?) -> Void
    let close: () -> Void
    @State private var fixing = false
    @State private var text = ""

    private var from: String {
        let sources = entry.sources.map(\.label).joined(separator: ", ")
        return entry.evidenceCount == 1 ? "From 1 record in \(sources)." : "From \(entry.evidenceCount) records in \(sources)."
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 9) {
                        if !fixing { Image(systemName: "quote.opening").font(.largeTitle).accessibilityHidden(true) }
                        Text(entry.text).font(.system(.title2, design: .rounded, weight: .bold))
                            .accessibilityIdentifier("memory-line")
                        Divider()
                        Text(from).font(.callout).accessibilityIdentifier("memory-evidence")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(fixing ? 14 : 20).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(LoungeStyle.ink).printed(LoungeStyle.butter)
                    if fixing {
                        VStack(alignment: .leading, spacing: 14) {
                            Label("In Your Words", systemImage: "pencil").font(.headline)
                            TextField("What is right", text: $text, axis: .vertical)
                                .padding(10).background(LoungeStyle.page, in: RoundedRectangle(cornerRadius: 10))
                                .accessibilityIdentifier("memory-fix-text")
                                .lineLimit(1...3)
                        }
                        .paperCard()
                    }
                    Text("MacLounge uses a line only after you say it’s right. A deleted line isn’t suggested again.")
                        .foregroundStyle(LoungeStyle.muted)
                    if !fixing {
                        Button("That’s Right") { answer(.confirm, nil) }
                            .buttonStyle(LoungeAction()).accessibilityIdentifier("memory-confirm")
                        Button("Fix It") { fixing = true; text = entry.text }
                            .buttonStyle(LoungeAction(fill: .white)).accessibilityIdentifier("memory-fix")
                        Button("Delete", role: .destructive) { answer(.delete, nil) }
                            .buttonStyle(LoungeAction(fill: LoungeStyle.paper, ink: LoungeStyle.brick, line: LoungeStyle.brick))
                            .accessibilityIdentifier("memory-delete")
                    }
                }
                .padding(19)
            }
            .scrollDismissesKeyboard(.interactively)
            .foregroundStyle(LoungeStyle.text).background(LoungeStyle.page.ignoresSafeArea())
            .disabled(!canAnswer)
            .navigationTitle(canAnswer ? (fixing ? "Edit Line" : "Something I Noticed") : "Reconnect to Answer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { close() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Back to the room")
                        .accessibilityIdentifier("memory-close")
                }
                if fixing {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { answer(.correct, text.trimmingCharacters(in: .whitespacesAndNewlines)) }
                            .disabled(!canAnswer || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("memory-fix-save")
                    }
                }
            }
        }
        .accessibilityIdentifier("memoryBoard")
    }
}

/// Two measured label bounds from a single preference pass, in the decision sheet's coordinates.
/// A footer outside the viewport is fine. A clipped label or an uncertain pinned control is not.
struct CacheLabelFrame: Equatable {
    let project, amount: CGRect

    static func matches(_ offer: CacheOffer, project: String, amount: String) -> Bool {
        let formatted = ByteCountFormatter.string(fromByteCount: offer.allocated, countStyle: .file)
        return project.utf8.elementsEqual(offer.project.utf8) && amount.utf8.elementsEqual(formatted.utf8)
    }

    init?(project: CGRect, amount: CGRect, viewport: CGRect, controls: CGRect?, inline: Bool) {
        func valid(_ rect: CGRect) -> Bool {
            rect.size.width > 0 && rect.size.height > 0 && !rect.isNull && !rect.isInfinite
                && [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite)
        }
        guard valid(viewport), valid(project), valid(amount), project.maxY <= amount.minY,
              viewport.contains(project), viewport.contains(amount) else { return nil }
        if !inline {
            guard let controls, valid(controls), amount.maxY <= controls.minY else { return nil }
        } else if controls != nil { return nil }
        self.project = project
        self.amount = amount
    }
}

/// An inert overlay on an opted-in question. At most two refreshes per changed geometry.
/// The existing timeline, a layout pass or a sheet appearance alone can never report a frame.
private struct CacheFrameWitness: UIViewRepresentable {
    /// Link the witness to this poster inside the scroll view. Another sheet cannot stand in for it.
    @MainActor final class Mount { weak var panel: UIView? }
    struct Marker: UIViewRepresentable {
        let mount: Mount

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            return view
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
            proposal.replacingUnspecifiedDimensions(by: .zero)
        }

        func updateUIView(_ view: UIView, context: Context) { mount.panel = view }
    }

    let mount: Mount
    let ticket: UUID
    let frame: CacheLabelFrame
    let witnessed: @MainActor () -> Void

    func makeUIView(context: Context) -> Witness {
        let view = Witness()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: Witness, context: Context) {
        view.mount = mount
        view.update(ticket: ticket, frame: frame, witnessed: witnessed)
    }

    static func dismantleUIView(_ view: Witness, coordinator: ()) { view.cancel() }

    final class Witness: UIView {
        weak var mount: Mount?
        private var watchingTransition = false
        private var ticket: UUID?
        private var labels: CacheLabelFrame?
        private var report: (@MainActor () -> Void)?
        private var refresh: CADisplayLink?
        private var prior: [CGRect]?

        func update(ticket: UUID, frame: CacheLabelFrame, witnessed: @escaping @MainActor () -> Void) {
            report = witnessed
            guard ticket != self.ticket || frame != labels else { return }
            self.ticket = ticket
            labels = frame
            arm()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            arm()
        }

        func cancel() {
            refresh?.invalidate()
            refresh = nil
            prior = nil
            report = nil
            ticket = nil
            labels = nil
        }

        private var controller: UIViewController? {
            var responder: UIResponder? = self
            while let next = responder?.next {
                if let owner = next as? UIViewController { return owner }
                responder = next
            }
            return nil
        }

        private func arm() {
            refresh?.invalidate()
            refresh = nil
            prior = nil
            guard window != nil, let ticket, report != nil else { return }
            if let transition = controller?.transitionCoordinator, transition.isAnimated {
                guard !watchingTransition else { return }
                watchingTransition = transition.animate(alongsideTransition: nil) { [weak self] context in
                    guard let self else { return }
                    self.watchingTransition = false
                    guard self.ticket == ticket, !context.isCancelled else { return }
                    self.schedule()
                }
            } else {
                schedule()
            }
        }

        private func schedule() {
            guard window != nil, report != nil, refresh == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(check(_:)))
            refresh = link
            link.add(to: .main, forMode: .common)
        }

        /// The same scroll surface must be frontmost across both labels. Use only geometry and
        /// view identity. Never inspect another view's text, take a screenshot or synthesize a tap.
        private func visibleRects() -> [CGRect]? {
            guard let labels, let window, window.isKeyWindow,
                  let scene = window.windowScene, scene.activationState == .foregroundActive,
                  UIApplication.shared.applicationState == .active,
                  let owner = controller, !owner.isBeingPresented, !owner.isBeingDismissed,
                  owner.transitionCoordinator == nil, owner.presentedViewController == nil,
                  let panel = mount?.panel, panel.window === window, panel.isDescendant(of: owner.view) else { return nil }
            let safe = window.bounds.inset(by: window.safeAreaInsets)
            let rects = [labels.project, labels.amount].map { convert($0, to: window) }
            guard rects.allSatisfy(safe.contains) else { return nil }
            for other in scene.windows where other !== window && !other.isHidden
                && other.alpha > 0 && other.windowLevel >= window.windowLevel {
                if rects.contains(where: { other.convert($0, from: window).intersects(other.bounds) }) {
                    return nil
                }
            }
            var ancestor: UIView? = panel
            var surface: UIScrollView?
            while let view = ancestor {
                guard !view.isHidden, view.alpha == 1, view.transform.isIdentity else { return nil }
                if (view === panel || view.clipsToBounds)
                    && !rects.allSatisfy({ view.bounds.contains(view.convert($0, from: window)) }) {
                    return nil
                }
                if let scroll = view as? UIScrollView {
                    guard !scroll.isDragging, !scroll.isDecelerating, !scroll.isTracking,
                          rects.allSatisfy({ scroll.bounds.inset(by: scroll.adjustedContentInset)
                            .contains(scroll.convert($0, from: window)) }) else { return nil }
                    if surface == nil { surface = scroll }
                }
                ancestor = view.superview
            }
            guard let surface else { return nil }
            for rect in rects {
                for x in [rect.minX + 0.5, rect.midX, rect.maxX - 0.5] {
                    for y in [rect.minY + 0.5, rect.midY, rect.maxY - 0.5] {
                        guard let front = window.hitTest(CGPoint(x: x, y: y), with: nil),
                              front === surface || (front.isDescendant(of: surface) && panel.isDescendant(of: front))
                        else { return nil }
                    }
                }
            }
            return rects
        }

        @objc private func check(_ link: CADisplayLink) {
            guard link === refresh else { link.invalidate(); return }
            if controller?.transitionCoordinator?.isAnimated == true { arm(); return }
            let current = visibleRects()
            if prior == nil, let current { prior = current; return }
            link.invalidate()
            refresh = nil
            guard let current, prior == current, let report else { return }
            cancel()
            report()
        }
    }
}

/// The one build cache the Mac offers, as it was opened. The choice goes to the Mac, which checks the cache again before
/// anything moves; after the Mac stopped taking an answer for it, there is nothing to choose.
struct CacheOfferSheet: View {
    @ObservedObject var link: PhoneLink
    let review: PhoneCacheChoice.Review
    private var offer: CacheOffer { review.offer }
    let close: () -> Void

    private var size: String { ByteCountFormatter.string(fromByteCount: offer.allocated, countStyle: .file) }

    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var height

    private var inline: Bool { type > .xLarge || height == .compact }

    @Environment(\.scenePhase) private var phase
    @Environment(\.layoutDirection) private var direction
    @State private var ticket: UUID?
    @State private var witnessed = false
    @State private var mount = CacheFrameWitness.Mount()

    private func stopTiming() {
        link.closeCacheDisplay(ticket)
        ticket = nil
    }

    private func frame(_ labels: [CachePosterLabels.LabelBounds], in geometry: GeometryProxy) -> CacheLabelFrame? {
        guard labels.count == (inline ? 2 : 3),
              let project = labels.first(where: { $0.field == .project }),
              let amount = labels.first(where: { $0.field == .amount }),
              CacheLabelFrame.matches(offer, project: project.text, amount: amount.text) else { return nil }
        let inset = geometry.safeAreaInsets
        let viewport = CGRect(x: direction == .leftToRight ? inset.leading : inset.trailing, y: inset.top,
                              width: geometry.size.width - inset.leading - inset.trailing,
                              height: geometry.size.height - inset.top - inset.bottom)
        let controls = labels.first(where: { $0.field == .controls }).map { geometry[$0.bounds] }
        return CacheLabelFrame(project: geometry[project.bounds], amount: geometry[amount.bounds],
                               viewport: viewport, controls: controls, inline: inline)
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let current = link.currentOffer(for: review)
                let open = current != nil
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        BuildPoster(project: offer.project, value: size, caption: "Build cache") {
                            Rectangle().fill(LoungeStyle.ink).frame(height: 1.5)
                            let layout = type > .large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                                       : AnyLayout(HStackLayout(spacing: 12))
                            layout {
                                Text(offer.kind).font(.headline)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityIdentifier("cache-kind")
                                if let changed = offer.lastChanged {
                                    VStack(alignment: type > .large ? .leading : .trailing, spacing: 3) {
                                        Text("Last changed").foregroundStyle(LoungeStyle.muted)
                                        Text(changed, style: .date).bold()
                                    }
                                    .font(.subheadline)
                                    .accessibilityElement(children: .combine)
                                    .accessibilityIdentifier("cache-changed")
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(16)
                        }
                        .background {
                            if let ticket, link.cacheDisplayTicket == ticket, !witnessed {
                                CacheFrameWitness.Marker(mount: mount)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        Text("Your Mac can rebuild this cache. It checks again and skips anything that changed. Moving it frees no space until the Trash is emptied.")
                            .fixedSize(horizontal: false, vertical: true)
                        if let kept = current?.keptByActivity, !kept.isEmpty {
                            Text("Not offered from " + kept.joined(separator: ", ")
                                 + ": you confirmed recent activity there.")
                                .accessibilityIdentifier("cache-kept-activity")
                        }
                        if open, let note = link.workNotice, case let .buildFiles(_, _, id) = note.detail, id == offer.id {
                            workDetails(note, link: link)
                        }
                        if let previous = current?.experience {
                            BuildEvidence(title: previous.reading == nil ? "Team experience" : "Based on a previous move",
                                          team: previous, prefix: "cache-prior")
                        }
                        if inline { decision(open) }
                    }
                    .padding(19)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !inline {
                        decision(open).padding(.horizontal, 19).padding(.vertical, 14)
                            .background(LoungeStyle.page)
                            .anchorPreference(key: CachePosterLabels.self, value: .bounds) {
                                [.init(field: .controls, text: "", bounds: $0)]
                            }
                    }
                }
                .overlayPreferenceValue(CachePosterLabels.self) { labels in
                    if let ticket, link.cacheDisplayTicket == ticket, open, !witnessed, phase == .active {
                        GeometryReader { geometry in
                            if let frame = frame(labels, in: geometry) {
                                CacheFrameWitness(mount: mount, ticket: ticket, frame: frame) {
                                    guard self.ticket == ticket, phase == .active else { return }
                                    witnessed = true
                                    link.sawCacheDisplay(review, ticket: ticket)
                                }
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                            }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(LoungeStyle.text)
                .background(LoungeStyle.page.ignoresSafeArea())
            }
            .navigationTitle("Build Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { stopTiming(); close() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Back to the room")
                        .accessibilityIdentifier("cache-close")
                }
            }
        }
        .onAppear {
            if ticket == nil, phase == .active { ticket = link.watchCacheDisplay(review) }
        }
        .onChange(of: phase) { _, next in if next != .active { stopTiming() } }
        .onDisappear { stopTiming() }
        .accessibilityIdentifier("cacheBoard")
    }

    private func decision(_ open: Bool) -> some View {
        VStack(spacing: 12) {
            Divider()
            if open {
                if let approve = link.cacheChoice.answerUnsaved(offer) {
                    Text("\(approve ? "Move to Trash" : "Keep") couldn’t be saved on this iPhone, so it wasn’t sent. Nothing moved. Choose again to try once more.")
                        .foregroundStyle(LoungeStyle.warning).accessibilityIdentifier("cache-unsaved")
                }
                Label {
                    Text("Decide by \(offer.expires, style: .time)")
                } icon: { Image(systemName: "clock") }
                .font(.subheadline.bold()).accessibilityIdentifier("cache-expires")
                let layout = inline ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    Button("Keep") {
                        if link.answerCache(review, approve: false, display: ticket) { close() }
                    }
                    .buttonStyle(LoungeAction(fill: LoungeStyle.ink, ink: LoungeStyle.lime, line: LoungeStyle.text))
                    .frame(maxWidth: inline ? .infinity : 108)
                    .accessibilityIdentifier("cache-keep")
                    Button(role: .destructive) {
                        if link.answerCache(review, approve: true, display: ticket) { close() }
                    } label: { Label("Move to Trash", systemImage: "trash") }
                    .buttonStyle(LoungeAction(fill: LoungeStyle.paper, ink: LoungeStyle.brick, line: LoungeStyle.brick))
                    .accessibilityIdentifier("cache-approve")
                }
            } else {
                Text(link.cache.answer?.offer == offer.id || link.cache.outcome?.offer == offer.id
                     ? "You already answered this. Your Mac tells what it did."
                     : "Your Mac no longer takes an answer for these files. Nothing moved.")
                    .accessibilityIdentifier("cache-closed")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What the Mac did with the user's answer, from the Mac's own record: each folder and where it is.
struct CacheOutcomeSheet: View {
    @ObservedObject var link: PhoneLink
    let close: () -> Void
    /// The folder the user is asked about before it goes back.
    @State private var confirming: PhoneCacheChoice.PutBackAsk?
    @State private var reviewing: PhoneCacheChoice.Prompt?
    @Environment(\.scenePhase) private var phase

    private var latest: CacheReturnView? {
        guard link.status == .live, let check = link.cacheChoice.folderCheck,
              check.offer == link.cache.outcome?.offer else { return nil }
        return check
    }

    private func moveLines(_ outcome: CacheOutcome) -> [String] {
        if outcome.state == .moved, link.cache.secondResult != nil {
            // These readings describe the earlier move only. Never promise any space back.
            var lines = ["Moving files to the Trash alone doesn’t free space."]
            if let moved = outcome.moved, let planned = outcome.planned {
                lines.insert("Moved to the Trash: \(moved) of \(planned).", at: 0)
            }
            if let before = outcome.freeBefore, let after = outcome.freeAfter {
                let first = ByteCountFormatter.string(fromByteCount: before, countStyle: .file)
                let last = ByteCountFormatter.string(fromByteCount: after, countStyle: .file)
                lines.append("Free space before the move: \(first). After the move: \(last).")
            }
            return lines
        }
        let lines = outcome.lines { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        // The poster already reports the original count. The rows below describe a separate check.
        if outcome.state == .moved, outcome.moved != nil, outcome.planned != nil {
            return Array(lines.dropFirst())
        }
        return lines
    }

    private func resultHeading(_ state: CacheOutcome.State) -> some View {
        let caption: (String, String) = switch state {
        case .working: ("Checking files", "clock")
        case .kept: ("Kept", "folder")
        case .notMoved: ("Move stopped", "hand.raised")
        case .partial: ("Partial move", "exclamationmark.triangle")
        case .unknown: ("Earlier answer", "questionmark.circle")
        case .moved: ("Original move to Trash", "trash")
        }
        return Label(caption.0, systemImage: caption.1)
            .font(.system(.title2, design: .rounded, weight: .bold))
            .accessibilityAddTraits(.isHeader)
            .foregroundStyle(LoungeStyle.ink)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .printed(state == .partial || state == .unknown ? LoungeStyle.butter : LoungeStyle.sky)
            .padding(.bottom, 10)
    }

    private func status(_ index: Int, _ folder: CacheOutcome.Folder) -> String {
        if link.cache.returning?.choice?.indices.contains(index) == true { return "Asking your Mac to put it back." }
        return folder.state.title + (folder.why.map { ". " + $0 } ?? "")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let outcome = link.cache.outcome {
                        let checked = latest?.reason == nil && latest?.inFlight == false ? latest?.folders : nil
                        let canRestore = checked != nil && !link.cacheChoice.waiting
                        let folders = checked ?? (outcome.state == .moved ? nil : outcome.folders)
                        if outcome.state == .moved, let moved = outcome.moved, let planned = outcome.planned {
                            MovePoster(moved: moved, planned: planned, team: outcome.team)
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            if outcome.state != .moved || outcome.moved == nil || outcome.planned == nil {
                                resultHeading(outcome.state)
                            }
                            if (outcome.state == .partial || outcome.state == .unknown), folders?.isEmpty != false {
                                Label("Folder details unavailable", systemImage: "eye.slash")
                                    .font(.headline).accessibilityIdentifier("cache-no-folders")
                            }
                            ForEach(Array(moveLines(outcome).enumerated()), id: \.offset) { item in
                                Text(item.element).lineSpacing(3).accessibilityIdentifier("cache-outcome-\(item.offset)")
                            }
                            if let reason = latest?.reason {
                                Text(reason).accessibilityIdentifier("cache-return-reason")
                            }
                            if let folder = link.cacheChoice.putBackUnsaved(outcome) {
                                Text("Putting back \(folder.name) couldn’t be saved on this iPhone, so it wasn’t sent. Nothing moved. Tap Put Back to try once more.")
                                    .accessibilityIdentifier("cache-putback-unsaved")
                            }
                            if link.cacheChoice.putBackChanged == outcome.offer {
                                Text("What your Mac shows changed before you confirmed, so nothing was sent and nothing moved. Choose again from the folders as they are now.")
                                    .accessibilityIdentifier("cache-putback-changed")
                            }
                        }
                        if link.cacheChoice.waiting {
                            Text("Waiting for your Mac to check this choice.").accessibilityIdentifier("cache-second-waiting")
                        } else if link.cacheQuestion != nil {
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                if let (prompt, remaining) = link.timedCacheQuestion {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text("One more choice").font(.headline).accessibilityAddTraits(.isHeader)
                                        Text(prompt.subject)
                                        CacheReviewTime(remaining: remaining)
                                            .accessibilityIdentifier("cache-second-time")
                                        Text("You can leave this folder in the Trash. Deleting it is permanent.")
                                        Button("Review Permanent Deletion") { reviewing = prompt }
                                            .buttonStyle(LoungeAction.neutral)
                                            .accessibilityLabel("Review permanent deletion of \(prompt.subject)")
                                            .accessibilityIdentifier("cache-second-review")
                                    }
                                    .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        // Remember only the disclosure, never an older generation's explanation.
                        BuildEvidence(title: "How your team checked", team: outcome.team, prefix: "cache-team")
                            .id(outcome.offer)
                        if latest?.inFlight == true {
                            Text("Your Mac hasn’t confirmed the result yet.")
                        } else if checked == nil, outcome.state == .moved, link.cache.secondResult == nil {
                            // A repeated move receipt says nothing about where those folders are now.
                            if let previous = link.cache.returned, previous.offer == outcome.offer,
                               !previous.inFlight, previous.folders?.count == 1, let row = previous.folders?.first {
                                Text("Last check: \(row.state.title). Current location unconfirmed.")
                                    .accessibilityIdentifier("cache-previous-check")
                            } else {
                                Text("Current folder locations unconfirmed.")
                                    .accessibilityIdentifier("cache-previous-check")
                            }
                        } else if let folders, !folders.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                if checked != nil { Divider() }
                                Label(checked != nil ? "Latest folder check by your Mac" : "Folders", systemImage: "folder")
                                    .font(.headline).accessibilityAddTraits(.isHeader)
                                    .accessibilityIdentifier(checked != nil ? "cache-folder-check" : "cache-folders")
                                ForEach(Array(folders.enumerated()), id: \.offset) { item in
                                    VStack(alignment: .leading, spacing: 8) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.element.name).font(.body.weight(.medium))
                                            let result = link.cacheChoice.resultLine(for: item.offset)
                                            if let result {
                                                Text(result).accessibilityIdentifier("cache-second-result-\(item.offset)")
                                            }
                                            if result == nil || (link.cache.secondResult?.state != .completed &&
                                                                 link.cache.secondResult?.state != .unknown) {
                                                let held = item.element.state == .held || item.element.state == .unknown
                                                Text(status(item.offset, item.element))
                                                    .font(.body.weight(.medium))
                                                    .foregroundStyle(held ? LoungeStyle.warning : LoungeStyle.muted)
                                            }
                                        }
                                        .fixedSize(horizontal: false, vertical: true)
                                        .accessibilityElement(children: .combine)
                                        .accessibilityIdentifier("cache-folder-\(item.offset)")
                                        if canRestore && link.cache.canPutBack(item.offset) {
                                            Button("Put Back") { confirming = link.askPutBack(item.offset) }
                                                .buttonStyle(LoungeAction())
                                                .accessibilityLabel("Put back \(item.element.name)")
                                                .accessibilityIdentifier("cache-putback-\(item.offset)")
                                        }
                                    }
                                    .paperCard()
                                }
                                if canRestore && folders.indices.contains(where: link.cache.canPutBack) {
                                    Text("Put Back sends a new request for just the folder you choose.")
                                }
                            }
                        }
                    } else {
                        Text("Your Mac hasn’t said what happened yet.").accessibilityIdentifier("cache-outcome-none")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(19)
            }
            .foregroundStyle(LoungeStyle.text)
            .background(LoungeStyle.page.ignoresSafeArea())
            .sheet(item: $reviewing) { prompt in
                CacheDeletionReview(link: link, prompt: prompt)
            }
            .confirmationDialog("Put this folder back?",
                                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                                titleVisibility: .visible, presenting: confirming) { ask in
                Button("Put Back") {
                    link.putBackCache(ask)
                    confirming = nil
                }
                .accessibilityIdentifier("cache-putback-confirm")
                Button("Cancel", role: .cancel) { confirming = nil }
            } message: { ask in
                // The folder as it was shown when Put Back was tapped: that is what the confirmation puts back.
                Text("Your Mac checks that \(ask.row.folder.name) is still in the Trash and its original location is empty.")
            }
            .navigationTitle("Build Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { close() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Back to the room")
                        .accessibilityIdentifier("cache-outcome-close")
                }
            }
        }
        .onChange(of: phase) { _, phase in
            if phase != .active { link.interruptCacheQuestion() }
        }
        .accessibilityIdentifier("cacheOutcomeBoard")
    }
}


/// The clock is a separate text element so ticks do not replace the subject under VoiceOver.
private struct CacheReviewTime: View {
    let remaining: TimeInterval

    private var label: String {
        guard let total = Int(exactly: remaining.rounded(.down)) else { return "Time left unavailable" }
        if total == 0 { return "Less than 1 second left" }
        if total < 60 { return "\(total) sec left" }
        return "\(total / 60) min \(total % 60) sec left"
    }

    var body: some View {
        Text(label).font(.headline).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Opening, swiping away or postponing this page never queues a reply.
private struct CacheDeletionReview: View {
    @ObservedObject var link: PhoneLink
    let prompt: PhoneCacheChoice.Prompt
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    private enum Notice { case folder, closed }
    @AccessibilityFocusState(for: .voiceOver) private var notice: Notice?

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let question = link.timedCacheQuestion
                let available = question?.prompt == prompt
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if available, let question {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(prompt.subject)
                                    .font(.system(.title3, design: .rounded, weight: .bold))
                                    .accessibilityAddTraits(.isHeader)
                                    .accessibilityIdentifier("cache-second-folder")
                                    .accessibilityFocused($notice, equals: .folder)
                                CacheReviewTime(remaining: question.secondsLeft)
                                    .accessibilityIdentifier("cache-second-review-time")
                                Text(prompt.warning).lineSpacing(2)
                                    .accessibilityIdentifier("cache-second-warning")
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(LoungeStyle.ink).printed(LoungeStyle.butter)
                            Text("Leave in Trash declines. Close lets you reopen while time remains. Not Now hides this request for this session. No answer is sent if you close, tap Not Now or let time run out.")
                                .font(.callout).foregroundStyle(LoungeStyle.muted)
                                .accessibilityIdentifier("cache-second-options")
                            Button("Leave in Trash") {
                                link.answerSecond(prompt, .decline)
                                dismiss()
                            }
                            .buttonStyle(LoungeAction())
                            .accessibilityLabel("Leave \(prompt.name) in the Trash")
                            .accessibilityIdentifier("cache-second-decline")
                            Button("Not Now") {
                                link.postponeSecond(prompt)
                                dismiss()
                            }
                            .buttonStyle(LoungeAction.neutral)
                            .accessibilityHint("Hides this request for this session without sending an answer.")
                            .accessibilityIdentifier("cache-second-postpone")
                            Divider()
                            Button(role: .destructive) {
                                link.answerSecond(prompt, .approvePermanently)
                                dismiss()
                            } label: {
                                HStack {
                                    if !type.isAccessibilitySize {
                                        Image(systemName: "trash").accessibilityHidden(true)
                                    }
                                    Text("Delete Permanently")
                                }
                            }
                            .buttonStyle(LoungeAction.destructive)
                            .accessibilityLabel("Permanently delete \(prompt.subject) and its contents")
                            .accessibilityHint("This can’t be undone.")
                            .accessibilityIdentifier("cache-second-confirm")
                        } else {
                            Text("This choice is no longer available. Check the latest result from your Mac.")
                                .font(.headline)
                                .paperCard()
                                .accessibilityIdentifier("cache-second-closed")
                                .accessibilityFocused($notice, equals: .closed)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(19)
                }
                .foregroundStyle(LoungeStyle.text)
                .background(LoungeStyle.page.ignoresSafeArea())
                // Move to the subject or its replacement once, never on each clock tick.
                .onChange(of: available, initial: true) { _, current in
                    notice = current ? .folder : .closed
                }
            }
            .navigationTitle("Build Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("cache-second-close")
                }
            }
        }
    }
}

private extension WorkNotice {
    var attachedToOffer: Bool {
        if case .buildFiles(_, _, .some) = detail { return true }
        return false
    }

    var question: String {
        switch detail {
        case .buildFiles: "Build files have piled up. Review them?"
        case .parent: "A Mac job still has finished children."
        case .runner: "Stop the idle CI runner on this Mac?"
        }
    }
}

@MainActor @ViewBuilder
private func workDetails(_ note: WorkNotice, link: PhoneLink) -> some View {
    if let project = link.macProjects?.projects.first(where: { $0.id == note.project }) {
        VStack(alignment: .leading, spacing: 7) {
            Group {
                switch note.detail {
                case .buildFiles: Label("\(project.name) · Survey total", systemImage: "shippingbox")
                case .parent: Label("\(project.name) · Parent process", systemImage: "point.3.connected.trianglepath.dotted")
                case .runner: Label("\(project.name) · CI runner", systemImage: "desktopcomputer")
                }
            }
            .font(.system(.headline, design: .rounded, weight: .bold))
            switch note.detail {
            case let .buildFiles(count, bytes, offer):
                let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                Text("Rebuildable caches (\(count)) use \(size). At least 1% of disk space in two checks 15 minutes or more apart.")
                Text(offer == nil ? "This check moved no files." : "Only the item above is offered.")
                    .font(.callout.bold())
            case let .parent(count, since):
                Text(count == 1 ? "A parent process still has one finished child to collect." : "One parent process still has \(count) finished children to collect.")
                Text("First observed \(Date(timeIntervalSince1970: Double(since)).formatted()). The parent may still be in use. Nothing was stopped.")
            case .runner:
                Text("The last job finished at least 3 hours ago. No jobs are running or waiting for this runner.")
                Text("Decide on your Mac whether to stop it. Nothing stops from this screen.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(13).frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(LoungeStyle.ink).printed(LoungeStyle.sky)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("work-details")
    }
}
