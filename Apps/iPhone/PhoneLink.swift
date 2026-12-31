import Foundation
import MacLoungeKit
import Network
import OSLog
import UIKit

/// These identities belong to the visible controls on this phone. They never enter a reply.
struct MemoryControls {
    struct Item: Identifiable, Equatable {
        let id = UUID()
        let entry: MemoryEntry
        var callID: String { "memory:\(id)" }
    }

    fileprivate let registration: String
    let card: Item?
    let kept: [Item]
    let deleted: [Item]

    fileprivate init(_ view: MemoryView, registration: String, previous: Self?) {
        self.registration = registration
        let prior = previous?.registration == registration ? previous : nil
        // An unrelated list change must leave the open draft alone.
        if let old = prior?.card, old.entry == view.card {
            card = old
        } else {
            card = view.card.map { Item(entry: $0) }
        }
        kept = Self.rows(view.kept, prior?.kept)
        deleted = Self.rows(view.deleted, prior?.deleted)
    }

    private static func rows(_ entries: [MemoryEntry], _ old: [Item]?) -> [Item] {
        var prior = Dictionary(grouping: old ?? [], by: \.entry.id)
        return entries.map { entry in
            if let item = prior.removeValue(forKey: entry.id)?.first, item.entry == entry { return item }
            return Item(entry: entry)
        }
    }

    fileprivate func allows(_ item: Item, _ action: MemoryAnswer.Action) -> Bool {
        switch (item.entry.state, action) {
        case (.proposed, .confirm), (.proposed, .correct), (.proposed, .delete):
            return card == item
        case (.confirmed, .delete), (.corrected, .delete):
            return kept.contains(item)
        case (.deleted, .suggestAgain):
            return !item.entry.suggestAgain && deleted.contains(item)
        default:
            return false
        }
    }
}

@MainActor
final class PhoneLink: ObservableObject {
    @Published private(set) var metrics: Metrics?
    @Published private(set) var darkAppearance: Bool?
    /// The room's light or dark look as this registration's Mac last sent it, kept across launches so a registered
    /// iPhone opens on the same room before the Mac answers. nil until that Mac has sent its appearance once.
    @Published private(set) var roomDark: Bool?
    /// Whether the saved registration has been read. Until then the home screen shows neither the room nor the
    /// registration screen.
    @Published private(set) var registrationKnown = false
    /// Opening Weekly Review is the only way a question is queued.
    private(set) lazy var weekly = WeeklyReceiver { [weak self] in
        guard let self, self.currentCacheSession, self.activeRoute != nil,
              self.macSharing == .receive, !self.storage.withheld, let key = self.key,
              let last = self.lastReceivedAt, last <= self.now() else { return nil }
        return VisitRegistration.tag(for: key)
    }
    private let savedLook = SavedRoomLook()
    /// The Mac's Keep Awake line, present only while it is on there.
    @Published private(set) var keepAwake: KeepAwakeStatus?
    /// The choice the user asked to stop. Sent with every reply while the Mac still reports that choice.
    @Published private(set) var keepAwakeStop: UUID?

    func stopKeepAwake() { keepAwakeStop = keepAwake?.id }
    /// Queues something the user wrote in a room. It goes with the next status until the Mac confirms it.
    func writeRoom(_ text: String, in roomID: String, to address: RoomAddress) -> Bool {
        rooms.write(text, in: roomID, to: address)
    }
    /// A step on a room task from the phone. A handoff asked for here is copied to this phone's clipboard when it comes.
    func actOnRoomTask(_ action: RoomTaskAction, task: String, in roomID: String, text: String? = nil) -> Bool {
        guard rooms.act(action, on: task, in: roomID, text: text) else { return false }
        if action == .handoff {
            askedHandoffs.insert(task)
            copiedHandoff = nil
        }
        return true
    }
    /// The task whose handoff this phone copied in this session, or that was too long to copy here.
    @Published private(set) var copiedHandoff: (task: String, copied: Bool)?
    /// What the Mac's lounge host refused, and how to send it again from the Mac.
    @Published private(set) var loungeRefused: String?
    /// What a held lounge item waits on, source by source, as the Mac says it. Not a card: nothing to answer.
    @Published private(set) var loungeAccess: [String] = []
    private var askedHandoffs: Set<String> = []
    @Published private(set) var metricsHistory = MetricsHistory()
    /// Compare sample ages on the same monotonic clock used by metricsHistory.record.
    var metricsNow: TimeInterval { now() }
    @Published private(set) var status: ConnectionStatus = .waiting
    @Published private(set) var activeRoute: ConnectionRoute?
    @Published private(set) var actionQueue = ActionQueue()
    @Published private(set) var loungeCard: LoungeCard?
    /// Rooms the Mac shares, filled in order one frame per poll.
    @Published private(set) var rooms = RoomInbox()
    /// Whether the Mac said it sends rooms in its last poll.
    private var macSendsRooms = false
    @Published var loungeReply: LoungeReply? {
        didSet {
            if let reply = loungeReply, reply.choice == "approve", !reply.id.hasPrefix("team:") {
                approvedInSession.insert(reply.id)
            }
        }
    }
    /// Runs this phone approved since it launched. Only these are confirmed when the host asks after the cancel wait.
    private var approvedInSession: Set<String> = []
    private var loungeConfirmed: String?
    /// A team approval is scoped to one exact card on this foreground connection.
    private var teamApproval: LoungeCard?
    /// The exact card whose approval this iPhone confirmed in a reply to the Mac. From then on the Mac may be making
    /// the change and an undo would be refused, so nothing offers Undo for it. It stays through a lost connection, so
    /// coming back to the same card does not offer Undo again. The next card or a reset clears it, so it never applies
    /// to another card.
    @Published private(set) var confirmedTeam: LoungeCard?
    @Published private var sharing = PhoneSharingRetry()
    var macSharing: PhoneSharing? { sharing.current }
    var sharingAnswer: SharingAnswer? { sharing.answer }
    var sharingUnsaved: Bool { sharing.unsaved }
    var sharingRetryID: UUID? { liveSharingRegistration == nil ? nil : sharing.retryID }
    var sharingProblem: String? {
        guard sharing.unsaved else { return nil }
        return liveSharingRegistration == nil
            ? "Reconnect to check your Mac’s current setting. Your last change may not be saved."
            : sharing.problem
    }

    /// Which Orca projects the Mac may read, as the Mac saved it; nil from a Mac that predates the question.
    @Published private(set) var macProjects: ProjectQuestion?
    /// The user's project choice, sent until the Mac reports it by ID.
    @Published private(set) var projectAnswer: ProjectAnswer?
    @Published private(set) var projectsUnsaved = false
    /// What MacLounge understood: one line to answer, the lines kept and the lines deleted.
    @Published private(set) var macMemory: MemoryView? {
        didSet {
            guard let macMemory, let key else { memoryControls = nil; return }
            memoryControls = MemoryControls(macMemory, registration: VisitRegistration.tag(for: key), previous: memoryControls)
        }
    }
    private(set) var memoryControls: MemoryControls?
    /// The user's answer about a line, sent until the Mac reports it by ID.
    @Published private(set) var memoryAnswer: MemoryAnswer?
    @Published private(set) var memoryUnsaved = false
    /// The one build cache the Mac offers to move to the Trash, the user's answer until the Mac's final outcome names
    /// it, and that outcome. The answer and outcome are kept for this registration across a relaunch, so an answer
    /// tapped before a lost connection still reaches the Mac and gets its one result.
    @Published private(set) var cacheChoice = PhoneCacheChoice()
    @Published private var lastWork: WorkNotice?
    @Published private(set) var announcingWork: UUID?
    @Published private(set) var announcingPressure: UUID?
    private var seenWork = SeenSuggestions(file: .applicationSupport("WorkSuggestions.json"))
    private static let readGapHistory = DurableFile.applicationSupport("ReadGapHistory.json")
    private var seenReadGaps = SeenSuggestions(file: {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestReadGapSeenWriteFails") {
            // The atomic draft's name exceeds the filename limit. Keep it inside the test app's temp folder.
            let name = String(repeating: "x", count: 230)
            return DurableFile(url: FileManager.default.temporaryDirectory.appendingPathComponent(name))
        }
        #endif
        return DurableFile.applicationSupport("ReadGapSuggestions.json")
    }())
    private var readGapPhone: ReadGapPhone?
    private var readGapRegistration: String?
    /// Keep only the IDs needed to recognize a late save after interruption. Neither ID can queue an answer.
    /// A relaunch can start with a stored acceptance before this iPhone has seen a question in this run.
    private var offeredReadGap: (proposal: UUID, acceptance: UUID?)?
    /// Ending sharing retires this pending reminder. It was never necessarily seen or answered.
    private var retiredReadGapReminder: UUID?
    @Published private var displayedGap: ReadGapPresentation?
    @Published private var displayedGapIssue: ReadGapPhone.HistoryIssue?
    #if DEBUG
    private var failRevokeSave = ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestReadGapHistoryFailsOnce")
    private let failLaterSaves = ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestReadGapHistoryUnavailable")
    #endif

    /// A question belongs to this live registration. Project permissions and the storage move are separate choices.
    private func canUseReadGap(_ tag: String) -> Bool {
        guard foreground, UIApplication.shared.applicationState == .active, isPaired, storageAvailable, let key,
              status == .live, ConnectionStatus.resolve(lastReceivedAt: lastReceivedAt, now: now()) == .live,
              macSharing == .receive, sharingAnswer == nil, !sharingUnsaved, !storage.withheld else { return false }
        return VisitRegistration.tag(for: key) == tag
    }

    var readGap: ReadGapPresentation? {
        guard let shown = displayedGap, let tag = readGapRegistration, canUseReadGap(tag),
              shown.card.valid(at: Date().timeIntervalSince1970) else { return nil }
        return shown
    }

    var readGapIssue: ReadGapPhone.HistoryIssue? {
        guard let tag = readGapRegistration, canUseReadGap(tag) else { return nil }
        return displayedGapIssue
    }

    func recheckReadGapHistory() {
        guard readGapIssue != nil else { return }
        readGapPhone?.recheckHistory()
        displayedGapIssue = readGapPhone?.historyIssue
    }

    private func markReadGapSeen(_ current: ReadGapPresentation) -> Bool {
        guard let tag = readGapRegistration, readGap?.id == current.id else { return false }
        return readGapPhone?.announce(current.card, registration: tag, now: Date().timeIntervalSince1970) {
            seenReadGaps.markSeen($0, registration: tag) == .new
        } == .bell
    }

    /// The room has a visible, unobstructed place for the bell, and no earlier call is waiting.
    func announceReadGap(_ id: UUID) {
        guard var current = readGap, current.id == id, current.announcement == .waiting,
              current.card.phase == .pending, visit.stage == .home else { return }
        let first = markReadGapSeen(current)
        // The file write may have crossed the original measurement or decision deadline.
        guard readGap?.id == id else { return }
        current.announcement = first ? .visible : .quiet
        displayedGap = current
    }

    /// Direct review in Settings consumes the first display without a bell or a decision.
    func openReadGap(_ shown: ReadGapPresentation) -> Bool {
        guard var current = readGap, current.id == shown.id, current.card.phase == .pending else { return false }
        if current.announcement != .visible { _ = markReadGapSeen(current) }
        guard readGap?.id == current.id else { return false }
        current.announcement = .quiet
        displayedGap = current
        return true
    }

    func chooseReadGap(_ choice: ReadGapConsent.Choice, for shown: ReadGapPresentation) {
        guard var current = readGap, current.id == shown.id, current.sending == nil,
              readGapPhone?.choose(choice, for: shown.card, now: Date().timeIntervalSince1970) == true else { return }
        current.announcement = .quiet
        current.sending = choice
        current.unsaved = false
        displayedGap = current
    }

    func interruptReadGap(issue: ReadGapPhone.HistoryIssue? = nil) {
        readGapPhone?.interrupt()
        if displayedGap != nil { displayedGap = nil }
        if displayedGapIssue != issue { displayedGapIssue = issue }
    }

    /// Called only after authenticating this poll. No saved or queued answer crosses a break in the exchange.
    private func readGapResponse(to poll: MacPoll, registration tag: String, continuous: Bool) -> ReadGapAnswer? {
        if continuous, readGapRegistration == tag,
           poll.phoneSharing == .decline || poll.sharingStopPending == true || poll.storage?.withheld == true {
            retiredReadGapReminder = offeredReadGap?.proposal
        }
        guard continuous, canUseReadGap(tag), poll.phoneSharing == .receive, poll.sharingStopPending != true,
              let storage = poll.storage, storage.withheld != true, poll.readGap != nil else {
            interruptReadGap()
            return nil
        }
        if readGapRegistration != tag {
            interruptReadGap()
            offeredReadGap = nil
            retiredReadGapReminder = nil
            readGapRegistration = tag
            readGapPhone = ReadGapPhone(registration: tag, history: Self.readGapHistory)
        }
        guard var phone = readGapPhone else { return nil }
        #if DEBUG
        if (failRevokeSave && displayedGap?.sending == .revoke)
            || (failLaterSaves && (phone.card?.phase == .accepted || phone.historyIssue != nil)) {
            failRevokeSave = false
            phone.failNextHistoryWriteForTesting()
        }
        #endif
        // A duplicate, stale or contradictory poll cannot carry a queued tap. Receipt never records a bell.
        guard phone.receive(poll, registration: tag, now: Date().timeIntervalSince1970) else {
            readGapPhone = phone
            if phone.card == nil || readGap == nil { interruptReadGap(issue: phone.historyIssue) }
            return nil
        }
        if displayedGapIssue != nil { displayedGapIssue = nil }
        // The history write may have taken time. Check the registration and expiry again.
        let reply = canUseReadGap(tag) ? phone.outbound(registration: tag, now: Date().timeIntervalSince1970) : nil
        readGapPhone = phone
        guard let card = phone.card, card.valid(at: Date().timeIntervalSince1970), canUseReadGap(tag) else {
            interruptReadGap()
            return nil
        }
        if card.phase == .accepted, let known = offeredReadGap,
           known.proposal != card.id || known.acceptance != card.answer {
            interruptReadGap()
            return nil
        }
        if card.phase == .pending {
            if offeredReadGap?.proposal != card.id { offeredReadGap = (card.id, nil) }
            if let reply { offeredReadGap = (card.id, reply.choice == .accept ? reply.id : nil) }
        } else {
            offeredReadGap = (card.id, card.phase == .accepted ? card.answer : nil)
        }
        let previous = displayedGap.flatMap { $0.card.id == card.id && $0.card.revision == card.revision ? $0 : nil }
        let canAnnounce = card.phase == .pending && retiredReadGapReminder != card.id
        let next = ReadGapPresentation(id: previous?.id ?? UUID(), card: card, sending: reply?.choice,
                                       unsaved: phone.unsaved != nil && (card.phase == .pending || card.phase == .accepted),
                                       announcement: canAnnounce ? (previous?.announcement ?? .waiting) : .quiet)
        if displayedGap != next { displayedGap = next }
        return reply
    }

    var workNotice: WorkNotice? {
        guard currentCacheSession, let note = lastWork, !storage.withheld else { return nil }
        if case let .buildFiles(_, _, offer?) = note.detail, cacheOffer?.id != offer { return nil }
        return note
    }

    var cache: CacheDecision { cacheChoice.cache }

    private var cacheSettingsSettled: Bool {
        sharingAnswer == nil && projectAnswer == nil && !sharingUnsaved && !(macProjects?.unsaved ?? projectsUnsaved)
            && macProjects?.paused != true
    }

    private func pauseCacheForSettings() {
        weekly.interrupt()
        breakCacheDisplay()
        let previous = cache.saved
        cacheChoice.pause(now: now())
        if previous != cache.saved { saveCache() }
    }

    private var currentCacheSession: Bool {
        guard foreground, UIApplication.shared.applicationState == .active, isPaired, storageAvailable, status == .live, let key,
              cacheSettingsSettled,
              ConnectionStatus.resolve(lastReceivedAt: lastReceivedAt, now: now()) == .live else { return false }
        return cacheChoice.registration == VisitRegistration.tag(for: key)
    }

    var cacheQuestion: PhoneCacheChoice.Prompt? {
        currentCacheSession ? cacheChoice.question(now: now()) : nil
    }

    /// Read the prompt and its time together. Ticks must not change the identity of an open review.
    var timedCacheQuestion: (prompt: PhoneCacheChoice.Prompt, secondsLeft: TimeInterval)? {
        guard currentCacheSession else { return nil }
        let instant = now()
        guard let prompt = cacheChoice.question(now: instant),
              let remaining = cache.secondTimeRemaining(for: prompt.key, now: instant) else { return nil }
        return (prompt, remaining)
    }

    func answerSecond(_ prompt: PhoneCacheChoice.Prompt, _ choice: CacheSecondReply.Choice) {
        guard cacheQuestion == prompt else { return }
        cacheChoice.select(prompt, choice: choice, now: now())
    }

    func interruptCacheQuestion() { cacheChoice.interrupt() }

    func postponeSecond(_ prompt: PhoneCacheChoice.Prompt) {
        if cacheQuestion == prompt { cacheChoice.interrupt() }
    }

    private struct SavedCache: Codable {
        var registration: String
        var saved: CacheDecision.Saved
    }
    #if DEBUG
    /// UI tests: the next cache write fails once, as a full or failing disk would.
    private var cacheWriteFails = ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestCacheStorageFailsOnce")
    #endif
    private var cacheLocation: DurableFile {
        #if DEBUG
        if cacheWriteFails { return DurableFile(url: URL(fileURLWithPath: "/dev/null/CacheDecision.json")) }
        #endif
        return .applicationSupport("CacheDecision.json")
    }

    /// The cache the cat tells about now, while the Mac shows it and it can still be answered here.
    var cacheOffer: CacheOffer? {
        guard !cacheChoice.waiting, currentCacheSession, let offer = cache.offer, cache.canAnswer(offer, now: now()) else { return nil }
        return offer
    }

    /// Whether the user can still answer this offer as it was opened.
    func canAnswerCache(_ review: PhoneCacheChoice.Review) -> Bool {
        currentOffer(for: review) != nil
    }

    func currentOffer(for review: PhoneCacheChoice.Review) -> CacheOffer? {
        currentCacheSession ? cacheChoice.currentOffer(for: review, now: now()) : nil
    }

    /// One owner-supplied registration for an original C4 offer. There is no default provider.
    /// The owner authenticates the phone, current clock/sequence, grant and retention on every read.
    /// It retains the probe for later independent receipt checks, and retires it on withdrawal/expiry
    /// even after a successful save or when the app leaves this sheet.
    struct CacheTiming {
        let probe: PhoneCacheTime
        let current: @MainActor () -> PhoneCacheTime.Access?
        let watch: @MainActor (@escaping @MainActor () -> Void) -> (() -> Void)?
    }

    var cacheTimeSource: (@MainActor (UUID) -> CacheTiming?)? {
        didSet {
            cacheSourceGeneration &+= 1
            endCacheDisplay()
        }
    }

    /// A sheet owns a single chance to witness the original question. Reopening or replacing
    /// its source cannot move the first timestamp. Keep only process-local suppression hashes,
    /// never the names, identifiers, timestamps or answers. The owner handles relaunches.
    private var attemptedCacheOffers = Set<Int>()
    private var cacheSourceGeneration: UInt = 0
    @Published private(set) var cacheDisplayTicket: UUID?
    private var canMeasureCache = false
    // This gate belongs to the currently offered sheet. A late grant cannot establish
    // the first opening. Without authorization it keeps no ID, display fact or clock.
    private var canStartCacheDisplay = true
    private var cacheDisplay: CacheDisplay?

    @MainActor
    private final class CacheDisplay {
        let ticket = UUID()
        let input: CacheTiming
        let signature: Int
        var shown = false
        var stop: (() -> Void)?
        var expiry: Task<Void, Never>?
        var expiresAt: Int64?

        init(_ input: CacheTiming, offer: CacheOffer) {
            self.input = input
            signature = Self.signature(of: offer)
        }

        /// Detect a change and return before the next frame, including A → B → A.
        /// This in-process value is never a substitute for the authenticated offer and target.
        static func signature(of offer: CacheOffer) -> Int {
            var h = Hasher()
            h.combine(offer.id)
            h.combine(offer.target)
            h.combine(offer.revision)
            h.combine(Data(offer.project.utf8))
            h.combine(Data(offer.kind.utf8))
            h.combine(offer.allocated)
            h.combine(offer.expires)
            return h.finalize()
        }
    }

    private func endCacheDisplay(saved: Bool = false) {
        guard let old = cacheDisplay else { return }
        cacheDisplay = nil
        if cacheDisplayTicket != nil { cacheDisplayTicket = nil }
        old.expiry?.cancel()
        if !saved { old.input.probe.invalidate() }
        old.stop?()
    }

    private func breakCacheDisplay() {
        canMeasureCache = false
        endCacheDisplay()
    }

    private func updateCacheDisplay(permitted: Bool, next: PhoneCacheChoice) {
        if next.cache.offer?.id != cacheChoice.cache.offer?.id { canStartCacheDisplay = true }
        canMeasureCache = permitted
        guard let display = cacheDisplay else { return }
        guard permitted, let latest = next.cache.offer, !next.waiting,
              next.registration == cacheChoice.registration, next.session == cacheChoice.session,
              next.cache.canAnswer(latest, now: now()), latest.secondsLeft.isFinite, latest.secondsLeft > 0,
              CacheDisplay.signature(of: latest) == display.signature else {
            endCacheDisplay()
            return
        }
    }

    private func cacheAccess(_ display: CacheDisplay, review: PhoneCacheChoice.Review) -> PhoneCacheTime.Access? {
        let offer = review.offer
        guard cacheDisplay === display, canMeasureCache, currentCacheSession, canAnswerCache(review),
              let current = display.input.current(), cacheDisplay === display, canMeasureCache,
              currentCacheSession, canAnswerCache(review), current.card.scope.tag == cacheChoice.registration,
              current.card.offer == offer.id, current.card.target == offer.target,
              current.card.scope.selection == offer.revision,
              CacheDisplay.signature(of: offer) == display.signature else { return nil }
        return current
    }

    /// Only arm a pending display. No time is counted until UIKit has confirmed both labels.
    func watchCacheDisplay(_ review: PhoneCacheChoice.Review) -> UUID? {
        let offer = review.offer
        guard canStartCacheDisplay, cacheDisplay == nil, review.session == cacheChoice.session,
              cacheChoice.cache.offer?.id == offer.id else { return nil }
        canStartCacheDisplay = false
        guard let source = cacheTimeSource, canMeasureCache,
              currentCacheSession, canAnswerCache(review), !attemptedCacheOffers.contains(offer.id.hashValue) else { return nil }
        let generation = cacheSourceGeneration
        guard let input = source(offer.id) else { return nil }
        guard cacheSourceGeneration == generation, cacheDisplay == nil else {
            input.probe.invalidate()
            return nil
        }
        let display = CacheDisplay(input, offer: offer)
        cacheDisplay = display
        guard let current = cacheAccess(display, review: review), input.probe.refresh(current),
              let end = Int64(exactly: (offer.expires.timeIntervalSince1970 * 1_000).rounded(.down)),
              current.point.utcMS < end else {
            if cacheDisplay === display { endCacheDisplay() }
            return nil
        }
        expireCacheDisplay(display, access: current, offerEnd: end)
        // The installation service must signal any change, including revocation or a shorter window.
        let stop = input.watch { [weak self, weak display] in
            guard let self, let display, self.cacheDisplay === display else { return }
            self.endCacheDisplay()
        }
        guard cacheDisplay === display else { stop?(); return nil }
        guard let stop else { endCacheDisplay(); return nil }
        display.stop = stop
        attemptedCacheOffers.insert(offer.id.hashValue)
        cacheDisplayTicket = display.ticket
        return display.ticket
    }

    private func expireCacheDisplay(_ display: CacheDisplay, access: PhoneCacheTime.Access, offerEnd: Int64) {
        let end = min(offerEnd, access.authorizedUntil, access.retainedUntil)
        if let old = display.expiresAt, old <= end { return }
        display.expiresAt = end
        display.expiry?.cancel()
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(end - access.point.utcMS))
        display.expiry = Task { [weak self, weak display] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, let display, self.cacheDisplay === display else { return }
            self.endCacheDisplay()
        }
    }

    func closeCacheDisplay(_ ticket: UUID?) {
        guard let ticket, cacheDisplay?.ticket == ticket else { return }
        endCacheDisplay()
    }

    /// The frame witness belongs to the original sheet. Repaints and late callbacks do nothing.
    func sawCacheDisplay(_ review: PhoneCacheChoice.Review, ticket: UUID) {
        let offer = review.offer
        guard let display = cacheDisplay, display.ticket == ticket, !display.shown else { return }
        guard let current = cacheAccess(display, review: review), let end = display.expiresAt,
              current.point.utcMS < end else { closeCacheDisplay(ticket); return }
        display.input.probe.displayed(offer, on: cacheChoice, folder: offer.project,
                                      bytes: offer.allocated, current: current)
        guard display.input.probe.refresh(current) else { closeCacheDisplay(ticket); return }
        display.shown = true
        expireCacheDisplay(display, access: current, offerEnd: end)
    }

    /// Records the user's choice on the offer as opened. Nothing moves here: the Mac checks it all again first.
    @discardableResult
    func answerCache(_ review: PhoneCacheChoice.Review, approve: Bool, display ticket: UUID? = nil) -> Bool {
        guard canAnswerCache(review) else { closeCacheDisplay(ticket); return false }
        var next = cacheChoice
        let offer = review.offer
        let display = cacheDisplay.flatMap { $0.ticket == ticket && $0.shown ? $0 : nil }
        let saved = next.answer(offer, approve: approve, now: now(), timing: display?.input.probe, observed: {
            guard let display else { return nil }
            return self.cacheAccess(display, review: review)
        }, persist: { self.saveCache($0) })
        cacheChoice = next
        if saved {
            endCacheDisplay(saved: display != nil)
        } else if display == nil, next.answerUnsaved(offer) != nil {
            // A frame after the first failed tap cannot establish the first display time.
            closeCacheDisplay(ticket)
        }
        return saved
    }

    /// The question for putting back one folder, on the Mac's latest look.
    func askPutBack(_ index: Int) -> PhoneCacheChoice.PutBackAsk? {
        guard !cacheChoice.waiting, currentCacheSession else { return nil }
        return cacheChoice.askPutBack(index)
    }

    /// Asks the Mac to put back the folder the question showed. The Mac checks it all again.
    @discardableResult
    func putBackCache(_ ask: PhoneCacheChoice.PutBackAsk) -> Bool {
        guard !cacheChoice.waiting, currentCacheSession else {
            cacheChoice.changedWhileAsked(ask)
            return false
        }
        var next = cacheChoice
        let saved = next.putBack(ask) { self.saveCache($0) }
        cacheChoice = next
        return saved
    }

    /// The user read what the Mac did; the cat does not tell it again, also after a relaunch.
    func closeCacheOutcome() {
        cacheChoice.interrupt()
        var next = cache
        next.forgetOutcome()
        guard next != cache else { return }
        cacheChoice.cache = next
        saveCache()
    }

    private func loadCache(_ registration: String) {
        breakCacheDisplay()
        let saved = (try? cacheLocation.read()).flatMap { try? JSONDecoder().decode(SavedCache.self, from: $0) }
        cacheChoice = PhoneCacheChoice(registration: registration,
                                      restoring: saved?.registration == registration ? saved!.saved : .init())
    }

    @discardableResult
    private func saveCache(_ lookup: CacheDecision.Saved? = nil) -> Bool {
        guard let tag = cacheChoice.registration else { return false }
        do {
            let data = try JSONEncoder().encode(SavedCache(registration: tag, saved: lookup ?? cache.saved))
            try cacheLocation.write(data)
            return true
        } catch {
            #if DEBUG
            cacheWriteFails = false
            #endif
            logger.error("Could not save the cache answer.")
            return false
        }
    }

    /// Whether the cat asks which projects MacLounge may read: some project has not been answered yet.
    var asksAboutProjects: Bool {
        isPaired && status == .live && macProjects?.asking.isEmpty == false && projectAnswer == nil
    }

    /// Keep an unfinished draft through a temporary pause only while its original card is still current.
    var currentMemoryCard: MemoryControls.Item? {
        guard isPaired, let key, memoryAnswer == nil, let memoryControls,
              memoryControls.registration == VisitRegistration.tag(for: key),
              let card = memoryControls.card, card.entry.state == .proposed else { return nil }
        return card
    }

    var memoryCard: MemoryControls.Item? { status == .live ? currentMemoryCard : nil }

    /// Records which projects the user lets the Mac read, for the Mac's question as shown.
    func chooseProjects(_ reading: [String], for id: UUID) {
        guard isPaired, let question = macProjects, question.id == id else { return }
        let known = Set(question.projects.map(\.id))
        pauseCacheForSettings()
        projectAnswer = ProjectAnswer(question: question.id, reading: reading.filter(known.contains))
        projectsUnsaved = false
    }

    /// Only the button shown for this registration, line and revision can queue a new answer.
    @discardableResult
    func answerMemory(_ item: MemoryControls.Item, _ action: MemoryAnswer.Action, text: String? = nil) -> Bool {
        guard memoryAnswer == nil, let memoryControls, liveSharingRegistration == memoryControls.registration,
              memoryControls.allows(item, action) else { return false }
        let correction = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        if action == .correct {
            guard let correction, !correction.isEmpty else { return false }
        } else if text != nil { return false }
        memoryAnswer = MemoryAnswer(line: item.entry.id, revision: item.entry.revision, action: action, text: correction)
        memoryUnsaved = false
        return true
    }

    /// Whether the cat should ask the user, once, whether to receive requests and updates.
    var asksAboutSharing: Bool { isPaired && status == .live && macSharing?.asks == true && sharingAnswer == nil }

    private var liveSharingRegistration: String? {
        guard foreground, UIApplication.shared.applicationState == .active, isPaired, storageAvailable,
              let key, activeRoute != nil, status == .live,
              ConnectionStatus.resolve(lastReceivedAt: lastReceivedAt, now: now()) == .live else { return nil }
        return VisitRegistration.tag(for: key)
    }

    var canChooseSharing: Bool { liveSharingRegistration != nil }

    @discardableResult
    func chooseSharing(_ choice: PhoneSharing) -> Bool {
        guard let tag = liveSharingRegistration else { return false }
        guard sharing.choose(choice, registration: tag) else { return false }
        if choice == .decline { retiredReadGapReminder = offeredReadGap?.proposal }
        interruptReadGap()
        pauseCacheForSettings()
        return true
    }

    func retrySharingStop(_ id: UUID) {
        guard let tag = liveSharingRegistration else { return }
        if sharing.retryStop(id, registration: tag) {
            interruptReadGap()
            pauseCacheForSettings()
        }
    }

    func dismissSharingRetry() { sharing.dismiss() }

    private func receiveSharing(_ poll: MacPoll, registration: String, route: ConnectionRoute, openedAt: TimeInterval) {
        let continuous = liveSharingRegistration == registration && activeRoute == route
            && (lastReceivedAt.map { openedAt >= $0 } ?? false)
        var next = sharing
        next.receive(poll.phoneSharing, receipt: poll.sharingReceipt, registration: registration, continuous: continuous,
                     revision: poll.sharingRevision, stopPending: poll.sharingStopPending)
        if next != sharing { sharing = next }
    }

    private func outboundSharing(for registration: String) -> SharingAnswer? {
        guard sharing.answer != nil else { return nil }
        guard liveSharingRegistration == registration else { sharing.disconnect(); return nil }
        var next = sharing
        let answer = next.outbound(registration: registration)
        if next != sharing { sharing = next }
        return answer
    }

    /// Sends the choice when `TeamDecisionScreen.allows` does on this exact card, live. Returns whether it did.
    @discardableResult
    func chooseTeam(_ choice: String, on card: LoungeCard) -> Bool {
        guard foreground, isPaired, status == .live, loungeCard == card, loungeReply == nil,
              let action = TeamDecisionScreen.Action(rawValue: choice),
              TeamDecisionScreen.allows(action, on: card, confirmed: confirmedTeam == card) else { return false }
        let reply = LoungeReply(card: card, choice: choice)
        teamApproval = choice == "approve" ? card : nil
        loungeConfirmed = nil
        loungeReply = reply
        return true
    }

    /// A lost connection ends what this iPhone may still send on the card. It keeps which card it confirmed, so coming
    /// back to the same card does not offer Undo again; that is no reason to send a confirmation (`teamApproval` is
    /// cleared). A different card, or removing the registration, clears it.
    private func endTeamSession() {
        teamApproval = nil
        if loungeCard?.kind == "team.v1" {
            loungeReply = nil
            loungeConfirmed = nil
            loungeCard = nil
        }
    }

    private func confirmation(for challenge: LoungeConfirm?) -> String? {
        if let approval = teamApproval {
            guard let card = loungeCard, card.kind == "team.v1",
                  LoungeReply(card: approval, choice: "approve").answers(card),
                  ["Target", "Change", "Version"].allSatisfy({ approval.fields[$0] == card.fields[$0] }),
                  ["awaiting_decision", "pending_undo"].contains(card.fields["State"]) else {
                teamApproval = nil
                return nil
            }
        }
        guard let challenge else { return nil }
        if challenge.requestID.hasPrefix("team:") {
            guard let card = loungeCard, card.fields["State"] == "pending_undo",
                  teamApproval?.id == challenge.requestID, challenge.receiptID == card.digest
            else { return nil }
            return challenge.nonce
        }
        return approvedInSession.contains(challenge.requestID) ? challenge.nonce : nil
    }
    @Published private(set) var agent: AgentUpdate?
    @Published private(set) var pendingAgent: AgentRequest?
    private var agentDeadline: TimeInterval = 0
    @Published private(set) var pairingCode: String?
    @Published private(set) var isPaired = false
    @Published private var registrationError: String?
    @Published private var usbUnavailable = false
    @Published private var roomCleanupPending = false

    var errorMessage: String? {
        if let registrationError { return registrationError }
        if usbUnavailable { return "USB reception could not start. Trying again…" }
        if roomCleanupPending { return "This iPhone couldn’t remove the previous room." }
        return nil
    }
    @Published private(set) var visit = PhoneVisit()
    @Published private(set) var storage = StorageFlow()
    /// The room the Mac decorated, or the standard room in the theme an earlier app chose.
    @Published private(set) var loungeLayout = LoungeLayout.standard(
        theme: UserDefaults.standard.string(forKey: "loungeTheme").flatMap(LoungeTheme.init(rawValue:)) ?? .terracotta)
    /// A reason for the cat to visit the Mac by itself. Each cue appears once.
    @Published private(set) var catCue: CatCue?
    private var visitFile = PhoneVisitFile(file: PhoneLink.visitLocation)
    private var loungeKeeper = PhoneLoungeKeeper(file: .applicationSupport("Lounge.json"), cleanupDefaults: { .standard })
    private var seenSuggestions = SeenSuggestions(file: .applicationSupport("StorageSuggestions.json"))
    private let savedMove = SavedStorageMove(file: PhoneLink.moveLocation)
    /// The cue still waiting for the cat to be home, until it expires.
    private var pendingCue: CatCue?
    /// The visit started for a file Finder confirmed, so the Mac points only that visit at it.
    private var pointing: StoragePointer?
    var isPointingVisit: Bool { pointing != nil && pointing?.visit == visit.id }
    private var foreground = false
    private var listeners: [ConnectionRoute: NWListener] = [:]
    private var wifiServiceRegistered = false
    private let localWiFi = LocalWiFi()
    private var connections: [ObjectIdentifier: (connection: NWConnection, route: ConnectionRoute)] = [:]
    private var deadlines: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var lastReceivedAt: TimeInterval?
    // Kept with the readings across backgrounding. Only the monotonic clock
    // above decides whether Mac actions are available.
    private(set) var lastReading: (date: Date, route: ConnectionRoute)?
    private var challenge: PairingChallenge?
    private var key: Data?
    private var storageAvailable = false
    private let store = RegistrationStore<Data>(service: "org.maclounge.phone.usb")
    private let logger = Logger(subsystem: "org.maclounge.phone", category: "Connection")
    #if DEBUG
    // UI tests can hold the link's clock still to check pending actions without racing slow XCUITest menus.
    private let now: () -> TimeInterval = ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestFrozenClock")
        ? { [start = ProcessInfo.processInfo.systemUptime] in start }
        : { ProcessInfo.processInfo.systemUptime }
    // UI tests can hold the visit clock while the cat is away, so slow XCUITest steps cannot outlast a visit.
    // Leaving, coming home and every other clock run normally.
    private let holdsVisitClock = ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestHeldVisitClock")
    private var heldVisitTime: TimeInterval?
    #else
    private let now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    #endif

    /// The clock for the visit's own limits.
    private func visitNow() -> TimeInterval {
        let time = now()
        #if DEBUG
        if holdsVisitClock {
            guard visit.awayFromCushion else {
                heldVisitTime = nil
                return time
            }
            if heldVisitTime == nil { heldVisitTime = time }
            return heldVisitTime ?? time
        }
        #endif
        return time
    }

    var canInviteCat: Bool { status == .live && visit.stage == .home }

    struct CatCue: Equatable {
        enum Reason: Equatable {
            /// A new low disk space suggestion: one short visit per suggestion.
            case lowSpace
            /// Finder confirmed the chosen file: the cat points at it on the Mac.
            case pointAtFile
        }

        let id: UUID
        let reason: Reason
        /// False for a suggestion that was already old when the phone first saw it: the card shows it,
        /// but the cat stays home.
        let visits: Bool
        /// After this the cue no longer brings a visit.
        let expiresAt: TimeInterval
    }

    /// Asks the Mac about a move it could not confirm right away. The move is never sent again.
    func checkMoveAgain() {
        storage.checkAgain()
        saveMove()
    }

    /// Stops asking the Mac about a move it could not confirm. Its last answer stays, marked unconfirmed.
    func stopCheckingMove() {
        storage.stopChecking()
        saveMove()
    }

    private func disconnectStorage() {
        lastWork = nil
        announcingWork = nil
        announcingPressure = nil
        let previous = storage.move
        storage.disconnected()
        if storage.move != previous { saveMove() }
    }

    private func saveMove() {
        guard let key, let record = storage.move else { return }
        if !savedMove.keep(record, registration: VisitRegistration.tag(for: key)) {
            logger.error("Could not save storage move \(record.request.id.uuidString, privacy: .public).")
        }
    }

    func requestStorage(_ kind: StorageRequest.Kind) {
        guard status == .live else { return }
        storage.submit(kind, now: now())
    }

    /// Starts the visit a cue asked for, once, if the cat is home and the cue has not expired.
    /// A cue that expires while the cat is away ends without a visit.
    func visitForCue(reduceMotion: Bool) {
        guard let cue = pendingCue else { return }
        let time = now()
        guard time < cue.expiresAt else {
            pendingCue = nil
            return
        }
        if cue.reason == .lowSpace, storage.openSuggestion?.id != cue.id, storage.pressure?.cueID != cue.id {
            pendingCue = nil
            return
        }
        guard canInviteCat else { return }
        pendingCue = nil
        inviteCat(reduceMotion: reduceMotion, interactive: false)
        if cue.reason == .pointAtFile, let visit = visit.id {
            pointing = StoragePointer(visit: visit, reveal: cue.id)
        }
    }

    private static var moveLocation: DurableFile {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestMoveStorageFails") {
            return DurableFile(url: URL(fileURLWithPath: "/dev/null/StorageMove.json"))
        }
        #endif
        return .applicationSupport("StorageMove.json")
    }
    func inviteCat(reduceMotion: Bool, interactive: Bool = true) {
        guard canInviteCat else { return }
        let time = visitNow()
        visit.invite(now: time, departure: reduceMotion ? CatChoreography.still : CatChoreography.departure,
                     homecoming: reduceMotion ? CatChoreography.still : CatChoreography.homecoming,
                     interactive: interactive)
        logger.notice("Cat visit invited: \(self.visit.id?.uuidString ?? "", privacy: .public)")
    }

    func callCatHome() {
        let time = visitNow()
        visit.recall(now: time)
        keepVisitSaved()
    }

    /// Keeps an away visit in storage so a relaunch recalls it from the Mac before the cat is drawn again.
    /// The saved visit names its registration, and only removing or replacing that registration clears it.
    /// The file is written only when the away visit changes, and a visit is offered only after it is saved.
    private func keepVisitSaved() {
        let wanted = key.flatMap { key in
            visit.mustSurviveRestart.map { SavedPhoneVisit(registration: VisitRegistration.tag(for: key), id: $0) }
        }
        guard !visitFile.keep(wanted) else { return }
        guard let wanted else {
            logger.error("Could not clear the saved cat visit.")
            return
        }
        logger.error("Could not save cat visit \(wanted.id.uuidString, privacy: .public), so it is not offered.")
        let time = visitNow()
        visit.couldNotSave(now: time)
    }

    private func restoreVisit() {
        // Earlier test builds kept the visit in UserDefaults; earlier releases could switch to a split dashboard.
        UserDefaults.standard.removeObject(forKey: "classicDashboard")
        UserDefaults.standard.removeObject(forKey: "catVisitAway")
        UserDefaults.standard.removeObject(forKey: "catVisitInProgress")
        guard visit.id == nil, let key, let id = visitFile.visit(for: VisitRegistration.tag(for: key)) else { return }
        visit = PhoneVisit(restoring: id, now: visitNow(), homecoming: CatChoreography.homecoming)
        logger.notice("Recalling an earlier cat visit: \(id.uuidString, privacy: .public)")
    }

    /// The theme picked on the iPhone before the Mac decorated the room. A Mac without a saved room starts from it.
    private var earlierTheme: LoungeTheme? {
        UserDefaults.standard.string(forKey: "loungeTheme").flatMap(LoungeTheme.init(rawValue:))
    }

    /// Whether the room shown came from this Mac.
    @Published private(set) var hasMacLounge = false
    @Published private(set) var loungeStorageProblem: PhoneLoungeKeeper.StorageProblem?

    private func showLounge() {
        if loungeStorageProblem != loungeKeeper.storageProblem {
            loungeStorageProblem = loungeKeeper.storageProblem
        }
        let registration = key.map(VisitRegistration.tag(for:))
        let layout = loungeKeeper.layout(for: registration, earlierTheme: earlierTheme)
        if loungeLayout != layout { loungeLayout = layout }
        let fromMac = registration.flatMap { loungeKeeper.room(for: $0) } != nil
        if hasMacLounge != fromMac { hasMacLounge = fromMac }
    }

    private static var visitLocation: DurableFile {
        #if DEBUG
        // UI tests check that a visit that cannot be saved is never offered.
        if ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestVisitStorageFails") {
            return DurableFile(url: URL(fileURLWithPath: "/dev/null/CatVisit.json"))
        }
        #endif
        return .applicationSupport("CatVisit.json")
    }

    init() {
        // Read the registration before the first frame, so a registered iPhone never shows the registration screen.
        // If the keychain cannot be read yet, the home screen waits for the read at activation.
        do {
            let stored = try store.load()
            key = stored
            isPaired = stored != nil
            roomDark = savedLook.look(for: stored)
            registrationKnown = true
        } catch {}
        // The saved room and a visit in progress show from the first frame too, not after activation.
        showLounge()
        if isPaired { restoreVisit() }
    }

    func setForeground(_ active: Bool) {
        guard active != foreground else { return }
        foreground = active
        if !active { weekly.interrupt() }
        if !active { breakCacheDisplay() }
        if active {
            do {
                let storedKey = try store.load()
                if storedKey != key {
                    resetReadings()
                    roomDark = savedLook.look(for: storedKey)
                }
                key = storedKey
                isPaired = key != nil
                registrationKnown = true
                storageAvailable = true
                registrationError = nil
                retryRoomCleanup()
            } catch {
                storageAvailable = false
                registrationKnown = true
                registrationError = "MacLounge could not read the saved registration."
            }
            showLounge()
            if isPaired {
                restoreVisit()
                restoreStorageMove()
            }
            startListeners()
        } else {
            sharing.disconnect()
            interruptReadGap()
            cacheChoice.disconnect()
            endTeamSession()
            stopListener(on: .usb)
            stopListener(on: .wifi)
            challenge = nil
            pairingCode = nil
            actionQueue.disconnected()
            disconnectStorage()
            let time = visitNow()
            visit.interrupted(now: time)
            keepVisitSaved()
            metricsHistory.endSegment()
            status = metrics == nil ? .waiting : .stale
            activeRoute = nil
            lastReceivedAt = nil
        }
    }

    func tick() {
        guard foreground else { return }
        startListeners()
        weekly.check()
        if displayedGap != nil, readGap == nil { interruptReadGap() }
        if cacheDisplay != nil, cacheOffer == nil { endCacheDisplay() }
        let time = now()
        if let challenge, !challenge.isAvailable(now: time) {
            self.challenge = nil
            pairingCode = nil
        }
        let next: ConnectionStatus = lastReceivedAt == nil && metrics != nil
            ? .stale : ConnectionStatus.resolve(lastReceivedAt: lastReceivedAt, now: time)
        if next != status {
            status = next
            if next == .stale {
                sharing.disconnect()
                weekly.interrupt()
                breakCacheDisplay()
                cacheChoice.disconnect()
                endTeamSession()
                activeRoute = nil
                actionQueue.disconnected()
                disconnectStorage()
                metricsHistory.endSegment()
            }
        }
        if actionQueue.isPending { actionQueue.expire(now: time) }
        if pendingAgent != nil, time >= agentDeadline { pendingAgent = nil }
        if storage.isWaiting { storage.expire(now: time) }
        if visit.stage != .home {
            let visitTime = visitNow()
            visit.tick(now: visitTime)
            keepVisitSaved()
        }
    }

    func beginPairing() {
        guard !isPaired, storageAvailable else { return }
        retryRoomCleanup()
        let code = String(format: "%06d", Int.random(in: 0...999_999))
        challenge = PairingChallenge(code: code, now: now())
        pairingCode = code
    }

    // Keychain removal can outlive the process. A confirmed empty registration is
    // enough to retry cleanup, even if the app quit immediately after removal.
    private func retryRoomCleanup() {
        guard storageAvailable else { return }
        loungeKeeper.retryCleanup(paired: key != nil)
        roomCleanupPending = loungeKeeper.cleanupPending
    }

    func forgetMac() {
        do {
            try store.remove()
            registrationError = nil
            key = nil
            stopListener(on: .wifi)
            storageAvailable = true
            isPaired = false
            challenge = nil
            pairingCode = nil
            resetReadings()
            visitFile.keep(nil)
            roomDark = nil
            savedLook.forget()
            seenSuggestions.forget()
            seenWork.forget()
            seenReadGaps.forget()
            do { try Self.readGapHistory.remove() }
            catch { logger.error("Could not remove the previous watch list history.") }
            retryRoomCleanup()
            showLounge()
            if !savedMove.keep(nil, registration: "") { logger.error("Could not remove the saved storage move.") }
        } catch {
            registrationError = "MacLounge could not remove the saved registration."
        }
    }

    private func resetReadings() {
        weekly.interrupt()
        breakCacheDisplay()
        interruptReadGap()
        offeredReadGap = nil
        retiredReadGapReminder = nil
        readGapPhone = nil
        readGapRegistration = nil
        darkAppearance = nil
        keepAwake = nil
        metrics = nil
        lastReading = nil
        metricsHistory = MetricsHistory()
        lastReceivedAt = nil
        status = .waiting
        activeRoute = nil
        actionQueue = ActionQueue()
        loungeCard = nil
        loungeReply = nil
        loungeAccess = []
        sharing = PhoneSharingRetry()
        macProjects = nil
        projectAnswer = nil
        projectsUnsaved = false
        macMemory = nil
        memoryAnswer = nil
        memoryUnsaved = false
        // The saved answer stays with its registration; a relaunch of the same one sends it again.
        cacheChoice = PhoneCacheChoice()
        lastWork = nil
        rooms = RoomInbox()
        macSendsRooms = false
        askedHandoffs = []
        copiedHandoff = nil
        approvedInSession = []
        teamApproval = nil
        confirmedTeam = nil
        loungeConfirmed = nil
        agent = nil
        pendingAgent = nil
        storage = StorageFlow()
        catCue = nil
        pendingCue = nil
        pointing = nil
        // The saved visit and move stay: a new PhoneLink reloads the same registration and recalls them.
        visit = PhoneVisit()
    }

    /// Picks up the latest move after a relaunch. An unconfirmed one is asked about on the Mac by its id.
    private func restoreStorageMove() {
        guard storage.move == nil, let key,
              let record = savedMove.load(registration: VisitRegistration.tag(for: key)) else { return }
        storage = StorageFlow(restoring: record)
        logger.notice("Restored storage move \(record.request.id.uuidString, privacy: .public)\(record.reply == nil ? ", asking the Mac for its result" : "", privacy: .public)")
    }

    private func receiveStorage(_ update: MacStorage?, now time: TimeInterval, key: Data) {
        let before = storage
        storage.receive(update, now: time)
        if storage.move != before.move { saveMove() }
        let registration = VisitRegistration.tag(for: key)
        // A Mac that judges its disk sends its stage: each stage raised in an episode is announced once, and the older
        // low space suggestion, which is one of its reasons, only marks itself seen so the cat does not come twice.
        if storage.pressure?.cueID != announcingPressure { announcingPressure = nil }
        if let alert = storage.pressure {
            // A stage lower than one already announced in this episode is the episode easing off: it updates the
            // card, is marked seen, and brings no visit.
            let easing = seenSuggestions.announcedAny(alert.higherCueIDs, registration: registration)
            switch seenSuggestions.markSeen(alert.cueID, registration: registration) {
            case .new where easing:
                logger.notice("Disk stage \(alert.stage.rawValue, privacy: .public) in episode \(alert.episode.uuidString, privacy: .public) is lower than one announced, so it only updates the card")
            case .new:
                announcingPressure = alert.cueID
                let fresh = (storage.pressureAge ?? .infinity) <= StorageLimits.freshSuggestion
                logger.notice("Disk stage \(alert.stage.rawValue, privacy: .public) in episode \(alert.episode.uuidString, privacy: .public)\(fresh ? "" : ", too old for a visit", privacy: .public)")
                let cue = CatCue(id: alert.cueID, reason: .lowSpace, visits: fresh,
                                 expiresAt: time + StorageLimits.freshSuggestion)
                catCue = cue
                pendingCue = fresh ? cue : nil
            case .unsaved:
                logger.error("Could not save disk stage \(alert.stage.rawValue, privacy: .public), so it is not announced.")
            case .seen:
                break
            }
            if let notice = storage.openSuggestion {
                _ = seenSuggestions.markSeen(notice.id, registration: registration)
            }
        } else if let notice = storage.openSuggestion {
            switch seenSuggestions.markSeen(notice.id, registration: registration) {
            case .new:
                // A suggestion that was already old when this phone first saw it only shows on the card.
                let fresh = (storage.noticeAge ?? .infinity) <= StorageLimits.freshSuggestion
                logger.notice("Low disk space suggestion: \(notice.id.uuidString, privacy: .public)\(fresh ? "" : ", too old for a visit", privacy: .public)")
                let cue = CatCue(id: notice.id, reason: .lowSpace, visits: fresh,
                                 expiresAt: time + StorageLimits.freshSuggestion)
                catCue = cue
                pendingCue = fresh ? cue : nil
            case .unsaved:
                logger.error("Could not save low disk space suggestion \(notice.id.uuidString, privacy: .public), so it is not announced.")
            case .seen:
                break
            }
        }
        // Each confirmed Finder selection gets one visit that points at the file, within the pointing window.
        if let result = storage.result, result.outcome == .revealed, result.request != before.result?.request {
            let cue = CatCue(id: result.request, reason: .pointAtFile, visits: true,
                             expiresAt: time + StorageLimits.pointWindow)
            catCue = cue
            pendingCue = cue
        }
        if storage.withheld || storage.reviewChanged {
            // No new visit starts for a file. A visit already started for one keeps saying so, so the Mac,
            // which no longer points at files, ends it instead of drawing it in a corner as if it found it.
            if pendingCue?.reason == .pointAtFile { pendingCue = nil }
        }
    }

    func askAgent(_ prompt: String) {
        guard status == .live, pendingAgent == nil, let agent, agent.phase.available else { return }
        let request = AgentRequest(session: agent.session, prompt: prompt)
        guard !request.prompt.isEmpty, request.prompt.utf8.count <= AgentRequest.limit else { return }
        pendingAgent = request
        agentDeadline = now() + 10
    }

    func request(_ action: MacAction) {
        guard status == .live else { return }
        actionQueue.submit(action, now: now())
    }

    private func startListeners() {
        startListener(on: .usb)
        startListener(on: .wifi)
    }

    private func startListener(on route: ConnectionRoute) {
        guard listeners[route] == nil, foreground else { return }
        let parameters = NWParameters.tcp
        let serviceName: String?
        switch route {
        case .usb:
            // usbmuxd forwards into the separate iPhone loopback listener.
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Wire.usbPort)!)
            serviceName = nil
        case .wifi:
            guard storageAvailable, let key, let name = try? SessionCipher.wifiServiceName(key: key) else { return }
            parameters.requiredInterfaceType = .wifi
            serviceName = name
        }
        do {
            // Keep the Wi-Fi port stable even while a previous Bonjour record is cached.
            let port: NWEndpoint.Port = route == .wifi ? NWEndpoint.Port(rawValue: Wire.wifiPort)! : .any
            let opened = try NWListener(using: parameters, on: port)
            listeners[route] = opened
            if let serviceName {
                opened.service = NWListener.Service(name: serviceName, type: Wire.wifiServiceType)
                opened.serviceRegistrationUpdateHandler = { [weak self, weak opened] update in
                    Task { @MainActor in
                        guard let self, let opened, self.listeners[.wifi] === opened else { return }
                        switch update {
                        case .add:
                            self.wifiServiceRegistered = true
                            self.logger.notice("Wi-Fi Bonjour service registered.")
                        case .remove:
                            self.wifiServiceRegistered = false
                            self.logger.notice("Wi-Fi Bonjour service removed.")
                            self.closeConnections(on: .wifi)
                        @unknown default: break
                        }
                    }
                }
            }
            opened.stateUpdateHandler = { [weak self, weak opened] state in
                Task { @MainActor in
                    guard let self, let opened, self.listeners[route] === opened else { return }
                    switch state {
                    case .failed, .cancelled:
                        self.stopListener(on: route)
                        if route == .usb { self.usbUnavailable = true }
                    case .ready:
                        if route == .wifi { self.logger.notice("Wi-Fi listener ready on port \(Wire.wifiPort, privacy: .public).") }
                        if route == .usb { self.usbUnavailable = false }
                    default: break
                    }
                }
            }
            opened.newConnectionHandler = { [weak self, weak opened] connection in
                Task { @MainActor in
                    guard let self, let opened, self.listeners[route] === opened else {
                        connection.cancel()
                        return
                    }
                    self.accept(connection, route: route)
                }
            }
            opened.start(queue: .main)
        } catch {
            if route == .usb { usbUnavailable = true }
        }
    }

    private func stopListener(on route: ConnectionRoute) {
        listeners.removeValue(forKey: route)?.cancel()
        if route == .wifi { wifiServiceRegistered = false }
        closeConnections(on: route)
    }

    private func closeConnections(on route: ConnectionRoute) {
        if activeRoute == route { weekly.interrupt() }
        if activeRoute == route { interruptReadGap() }
        if activeRoute == route {
            breakCacheDisplay()
            cacheChoice.disconnect()
        }
        let matching = connections.values.filter { $0.route == route }
        for entry in matching { finish(entry.connection) }
    }

    private func accept(_ connection: NWConnection, route: ConnectionRoute) {
        guard foreground, route == .usb || wifiServiceRegistered,
              connections.values.filter({ $0.route == route }).count < 4 else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = (connection, route)
        deadlines[id] = Task { [weak self, weak connection] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let connection else { return }
            self?.finish(connection)
        }
        connection.start(queue: .main)
        let openedAt = now()
        let nonce = SessionCipher.makeChallenge()
        connection.send(content: nonce, completion: .contentProcessed { [weak self, weak connection] error in
            Task { @MainActor in
                guard let self, let connection, self.connections[id] != nil else { return }
                guard error == nil else { self.finish(connection); return }
                if route == .usb {
                    self.receiveRequest(connection, context: .usb(nonce), openedAt: openedAt)
                } else {
                    self.read(connection, count: SessionCipher.challengeLength) { [weak self, weak connection] macChallenge in
                        guard let connection else { return }
                        self?.receiveRequest(connection, context: .wifi(mac: macChallenge, phone: nonce), openedAt: openedAt)
                    }
                }
            }
        })
    }

    private func receiveRequest(_ connection: NWConnection, context: SessionCipher.Context, openedAt: TimeInterval) {
        read(connection, count: Wire.headerLength) { [weak self, weak connection] header in
            guard let self, let connection else { return }
            guard let size = try? Wire.bodyLength(header) else {
                self.finish(connection)
                return
            }
            self.read(connection, count: size) { [weak self, weak connection] body in
                guard let self, let connection else { return }
                guard let request = try? Wire.decode(MacRequest.self, body: body),
                      let reply = try? Wire.encode(self.reply(to: request, context: context, openedAt: openedAt)) else {
                    self.finish(connection)
                    return
                }
                connection.send(content: reply, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in
                    Task { @MainActor in self.finish(connection) }
                })
            }
        }
    }

    private func read(_ connection: NWConnection, count: Int, handle: @escaping (Data) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self, weak connection] data, _, _, error in
            Task { @MainActor in
                guard let self, let connection, self.connections[ObjectIdentifier(connection)] != nil else { return }
                guard error == nil, let data, data.count == count else {
                    self.finish(connection)
                    return
                }
                handle(data)
            }
        }
    }

    private func finish(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        deadlines.removeValue(forKey: id)?.cancel()
        connections.removeValue(forKey: id)
        connection.cancel()
    }

    private func reply(to request: MacRequest, context: SessionCipher.Context, openedAt: TimeInterval) -> PhoneReply {
        let route = context.route
        switch request {
        case let .pair(code, offeredKey):
            guard route == .usb, storageAvailable, SessionCipher.isValidKey(offeredKey) else { return .rejected }
            if key == offeredKey { return .paired }
            guard key == nil, challenge?.accept(code, now: now()) == true else { return .rejected }
            do {
                try store.save(offeredKey)
            } catch {
                registrationError = "MacLounge could not save the registration."
                return .rejected
            }
            key = offeredKey
            roomDark = savedLook.look(for: offeredKey)
            registrationError = nil
            isPaired = true
            registrationKnown = true
            pairingCode = nil
            challenge = nil
            startListener(on: .wifi)
            return .paired
        case let .poll(sealed):
            guard storageAvailable, route == .usb || wifiServiceRegistered, let key,
                  let poll = try? SessionCipher.open(MacPoll.self, sealed: sealed, key: key,
                                                     context: context, direction: .toPhone) else { return .rejected }
            let time = now()
            let sameWeekSession = activeRoute == route && status == .live && openedAt <= time
                && lastReceivedAt.map { $0 <= openedAt } == true
                && ConnectionStatus.resolve(lastReceivedAt: lastReceivedAt, now: time) == .live
                && poll.phoneSharing == macSharing && poll.projectQuestion == macProjects
                && cacheSettingsSettled && !projectsUnsaved
            actionQueue.expire(now: time)
            if let receipt = poll.receipt { actionQueue.receive(receipt) }
            if ConnectionStatus.resolve(lastReceivedAt: lastReceivedAt, now: time) == .stale {
                breakCacheDisplay()
                interruptReadGap()
                cacheChoice.disconnect()
                endTeamSession()
                actionQueue.disconnected()
                disconnectStorage()
            }
            receiveStorage(poll.storage, now: time, key: key)
            // Finish this poll with the standalone choice already made. The Mac
            // rechecks its revision. Do not attach the choice to the new card.
            let switchingReply: LoungeReply?
            if poll.loungeCard?.kind == "team.v1", let card = loungeCard, card.kind != "team.v1",
               let reply = loungeReply, reply.answers(card) {
                switchingReply = reply
            } else {
                switchingReply = nil
            }
            if loungeCard != poll.loungeCard { loungeReply = nil; loungeCard = poll.loungeCard }
            // A new card says where the request is now; what this iPhone confirmed was about the card before it.
            if let confirmed = confirmedTeam, confirmed != loungeCard { confirmedTeam = nil }
            receiveSharing(poll, registration: VisitRegistration.tag(for: key), route: route, openedAt: openedAt)
            if macProjects != poll.projectQuestion {
                breakCacheDisplay()
                macProjects = poll.projectQuestion
            }
            if let answer = projectAnswer, let receipt = poll.projectReceipt, receipt.id == answer.id {
                projectAnswer = nil
                projectsUnsaved = !receipt.saved
            }
            // The Mac changed the choice itself and asks a new question: the answer to the old one would undo it.
            if let answer = projectAnswer, poll.projectQuestion?.id != answer.question { projectAnswer = nil }
            if macMemory != poll.memory { macMemory = poll.memory }
            if let answer = memoryAnswer, let receipt = poll.memoryReceipt, receipt.id == answer.id {
                memoryAnswer = nil
                memoryUnsaved = !receipt.saved
            }
            // Only this registration's answer and outcome; the Mac's outcome for it ends sending the answer.
            let cacheTag = VisitRegistration.tag(for: key)
            if cacheChoice.registration != cacheTag { loadCache(cacheTag) }
            var nextCache = cacheChoice
            let sameReadGapExchange = (activeRoute == nil || activeRoute == route)
                && (lastReceivedAt.map { openedAt >= $0 } ?? true)
            // Never carry an unsent decision across routes, an older exchange or a local scope change.
            let continuous = foreground && (activeRoute == nil || activeRoute == route)
                && (lastReceivedAt.map { openedAt >= $0 } ?? true)
            let work = continuous && cacheSettingsSettled ? poll.visibleWork : nil
            if lastWork?.id != work?.id {
                announcingWork = work.flatMap { seenWork.markSeen($0.id, registration: cacheTag) == .new ? $0.id : nil }
            }
            if lastWork != work { lastWork = work }
            nextCache.receive(poll, now: now(), continuous: continuous, settingsSettled: cacheSettingsSettled)
            updateCacheDisplay(permitted: continuous && cacheSettingsSettled && poll.phoneSharing?.sends == true
                && poll.cacheShared == true && !storage.withheld, next: nextCache)
            if nextCache != cacheChoice {
                let changed = nextCache.cache.saved != cache.saved
                cacheChoice = nextCache
                if changed { saveCache() }
            }
            macSendsRooms = RoomSync.supported(poll.roomCapabilities)
            if loungeRefused != poll.loungeRefused { loungeRefused = poll.loungeRefused }
            if loungeAccess != (poll.loungeAccess ?? []) { loungeAccess = poll.loungeAccess ?? [] }
            // The confirmation repeats the user's own approval from this session. Nothing else answers it.
            loungeConfirmed = confirmation(for: poll.loungeConfirm)
            if let frame = poll.room {
                let run = rooms.sessionID
                // The Mac repeats a frame until the phone confirms it. Only a change is published, so a repeat does not
                // lay the dashboard and an open room out again.
                var next = rooms
                next.apply(frame)
                if next != rooms { rooms = next }
                if rooms.sessionID != run {
                    // Handoffs asked of another Mac run never come; the clipboard keeps what the user copied.
                    askedHandoffs = []
                    copiedHandoff = nil
                }
                if let copied = copiedHandoff,
                   let task = rooms.rooms.lazy.compactMap({ $0.info?.tasks.first { $0.id == copied.task } }).first,
                   !RoomTaskAction.handoff.fits(task), !RoomTaskAction.paste.fits(task) {
                    // The task moved on (its answer came, or it stopped): the copy notice no longer applies.
                    copiedHandoff = nil
                }
                if frame.kind == .handoff, let task = frame.taskID, askedHandoffs.remove(task) != nil {
                    // Only a copy the user asked for on this phone, in this session, touches the clipboard.
                    if let text = frame.text { UIPasteboard.general.string = text }
                    copiedHandoff = (task, frame.text != nil)
                }
            }
            if agent != poll.agent { agent = poll.agent }
            if let pendingAgent, time >= agentDeadline || pendingAgent.session != agent?.session ||
                agent?.id == pendingAgent.id || agent?.phase == .busy {
                self.pendingAgent = nil
            }
            lastReading = (Date(), route)
            self.metrics = poll.metrics
            if darkAppearance != poll.darkAppearance { darkAppearance = poll.darkAppearance }
            if let dark = poll.darkAppearance, roomDark != dark {
                roomDark = dark
                savedLook.keep(dark, for: key)
            }
            if keepAwake != poll.keepAwake { keepAwake = poll.keepAwake }
            // Once the Mac reports a different choice or none, an earlier stop is done or out of date.
            if poll.keepAwake?.id != keepAwakeStop { keepAwakeStop = nil }
            metricsHistory.record(poll.metrics, at: time)
            lastReceivedAt = time
            if activeRoute != route {
                logger.notice("Received authenticated \(route.displayName, privacy: .public) updates.")
                activeRoute = route
            }
            status = .live
            let action = actionQueue.takeForDelivery()
            // Freeze the route only if the cat was already walking. A return signal
            // can carry a final edit while the room is still empty.
            let walking = visit.stage == .leaving || visit.stage == .coming
            let visitTime = visitNow()
            visit.receive(poll.visit, exchangeOpenedAt: openedAt, now: visitTime)
            // The away visit is in storage before it is first offered.
            keepVisitSaved()
            let offerTime = visitNow()
            let visitSignal = visit.outbound(now: offerTime)
            if let pointer = pointing, pointer.visit != visit.id { pointing = nil }
            // Consume each request once. Lookups can repeat and must not block room synchronization.
            let registration = VisitRegistration.tag(for: key)
            let outboundStorage = storage.outbound(now: time, pointAt: pointing) { [savedMove] record in
                savedMove.keep(record, registration: registration)
            }
            // A newer room is saved before it is shown, and only a saved room is confirmed.
            // The Mac repeats its saved room until acknowledged.
            if !walking {
                let applied = loungeKeeper.receive(poll.lounge, registration: registration,
                                                   deliveringAction: action != nil, deliveringStorage: outboundStorage)
                if roomCleanupPending && !loungeKeeper.cleanupPending { roomCleanupPending = false }
                if applied != nil || loungeStorageProblem != loungeKeeper.storageProblem { showLounge() }
                if let applied {
                    logger.notice("Lounge room applied: revision \(applied.revision, privacy: .public)")
                }
            }
            let acknowledgement = loungeKeeper.acknowledgement(registration: registration, offered: poll.lounge != nil,
                                                               earlierTheme: earlierTheme)
            var outgoing = cacheChoice
            let canReply = currentCacheSession
            if !canReply { outgoing.interrupt() }
            let lookup = outgoing.outbound(registration: cacheTag, now: now) { self.saveCache($0) }
            if outgoing != cacheChoice { cacheChoice = outgoing }
            let readGapAnswer = readGapResponse(to: poll, registration: registration, continuous: sameReadGapExchange)
            let status = PhoneStatus(action: action, visit: visitSignal,
                                     storage: outboundStorage,
                                     loungeAcknowledgement: acknowledgement, agent: pendingAgent, loungeReply: switchingReply ?? loungeReply, catStage: visit.stage,
                                     keepAwakeStop: keepAwakeStop, roomCapabilities: [RoomSync.capability],
                                     room: macSendsRooms ? rooms.reply() : nil, loungeConfirmed: loungeConfirmed,
                                     wifiAddress: route == .usb && wifiServiceRegistered ? localWiFi.subnet?.address : nil,
                                     sharingAnswer: outboundSharing(for: registration), projectAnswer: projectAnswer,
                                     memoryAnswer: memoryAnswer, cacheAnswer: canReply ? cache.answer : nil,
                                     cacheReturn: canReply ? lookup : nil, readGapAnswer: readGapAnswer)
            let read = weekly.reply(to: poll, continuous: sameWeekSession && continuous && canReply)
            guard let sealedReply = try? status.sealedWeeklyStatus(key: key, context: context, read: read) else {
                weekly.interrupt()
                return .rejected
            }
            if read != nil && !sealedReply.included { weekly.omitted() }
            let encrypted = sealedReply.data
            if loungeConfirmed != nil, poll.loungeConfirm?.requestID.hasPrefix("team:") == true,
               confirmedTeam != loungeCard {
                confirmedTeam = loungeCard
            }
            if let action {
                logger.notice("Action in reply: \(action.id.uuidString, privacy: .public) via \(route.displayName, privacy: .public)")
            }
            if let visitSignal, visitSignal.phase != .stay {
                logger.notice("Visit \(visitSignal.phase.rawValue, privacy: .public): \(visitSignal.id.uuidString, privacy: .public) via \(route.displayName, privacy: .public)")
            }
            return .status(encrypted)
        }
    }
}
