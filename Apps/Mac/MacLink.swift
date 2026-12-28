import AppKit
import Combine
import Foundation
import MacFreeSpace
import MacLoungeHost
import MacLoungeKit
import OSLog

@MainActor
final class MacLink: ObservableObject {
    /// Whether the phone said it reads rooms in its last status.
    private var phoneReadsRooms = false
    /// Disabled until an installation supplies the local weekly authority.
    let weekly = WeeklyHost()
    enum Status: Equatable { case waiting, paired, live, disconnected, rejected }

    @Published private(set) var devices: [USBDevice] = []
    @Published private(set) var status: Status = .waiting
    @Published private(set) var activeRoute: ConnectionRoute?
    @Published private(set) var metrics: Metrics?
    @Published private(set) var pollCount = 0
    @Published private(set) var message: String?
    @Published private(set) var pairing = false
    @Published private(set) var folder: URL {
        didSet {
            guard oldValue.standardizedFileURL != folder.standardizedFileURL else { return }
            storageSession.invalidateReview()
            endFileVisit()
        }
    }
    @Published var sharesDiskSpace = UserDefaults.standard.bool(forKey: "sharesDiskSpace") {
        didSet {
            UserDefaults.standard.set(sharesDiskSpace, forKey: "sharesDiskSpace")
            // A request that arrives after sharing stopped is refused, even while a poll is under way.
            storageSession.sharing = sharesDiskSpace
            // Turned off here: the cache offer and any question about a moved item end now, not at the next poll.
            if !sharesDiskSpace {
                weekly.interrupt()
                pauseReadGap()
                cacheTeam.reset()
                cacheDesk.update(nil)
                storageRaisedAt = nil
                endFileVisit()
            }
        }
    }
    /// The open or last resolved low-space suggestion.
    /// The cat stays on the iPhone while this is on.
    @Published var quietVisits = UserDefaults.standard.bool(forKey: "quietVisits") {
        didSet { UserDefaults.standard.set(quietVisits, forKey: "quietVisits") }
    }
    /// The cat stays on the iPhone during a Focus, read only after the person allows it.
    @Published var quietDuringFocus = UserDefaults.standard.bool(forKey: "quietDuringFocus") {
        didSet { UserDefaults.standard.set(quietDuringFocus, forKey: "quietDuringFocus") }
    }
    let focus = FocusStatus()
    let agent = MacAgent()
    let keepAwake = KeepAwakeController()
    /// The Keep Awake offer the cat has raised, by task.
    private var raisedOffer: String?
    /// The offer the menu bar shows: only once the cat has said it, so never while the user is focused, typing or
    /// locked, and gone once it is answered or its task ends.
    @Published private(set) var keepAwakeNotice: String?
    @Published private(set) var storageNotice: StorageNotice?
    /// How close the disk is to running out, on the Mac alone: it needs neither the model nor a phone.
    @Published private(set) var storageAlert: StorageAlert?
    /// The person's own free space goal; nil (the default) until they set one.
    @Published private(set) var storageTarget: UInt64?
    /// Cleanup proposals: the one folder the person chose (none, closed, until they choose one), whether the lounge has
    /// applied it, and what the lounge's ledger says it can put back. Saved as chosen, applied or not.
    @Published private(set) var cleanup: CleanupState = UserDefaults.standard.data(forKey: "cleanupState")
        .flatMap { try? JSONDecoder().decode(CleanupState.self, from: $0) } ?? CleanupState() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(cleanup), forKey: "cleanupState") }
    }
    var cleanupFolder: URL? { cleanup.wanted.map { URL(fileURLWithPath: $0) } }
    /// When the shown stage was raised in this run, by uptime; unknown for one restored after a relaunch, so a phone
    /// shows it without sending the cat for an old warning.
    private var storageRaisedAt: TimeInterval?
    /// The room saved on this Mac, and whether the registered iPhone confirmed it.
    @Published private(set) var loungeRoom: LoungeRoom?
    @Published private(set) var loungeSync: MacLoungeKeeper.Sync = .none
    /// Why the saved lounge room could not be shown, when it could not.
    @Published private(set) var loungeProblem: String?
    @Published private(set) var lowSpaceThreshold: UInt64 = StorageLimits.defaultThreshold
    private let actions: MacActions
    private let store = RegistrationStore<Registration>(service: "org.maclounge.mac.usb")
    private let logger = Logger(subsystem: "org.maclounge.mac", category: "Connection")
    private let queue = DispatchQueue(label: "org.maclounge.mac.usb")
    private let wifiPeer = WiFiPeer()
    private var registration: Registration? {
        didSet { if oldValue != registration { weekly.interrupt() } }
    }
    private var draft: Registration?
    private var sampler = MetricsSampler()
    private let readGap: ReadGapHost
    private let readGapAuthority: ReadGapAuthority
    private let pressure = MemoryPressureMonitor()
    private var lastSeen: TimeInterval?
    private var updateRun: UpdateRun?
    private var actionSession: ActionSession
    private var visits = MacVisitLedger(file: .applicationSupport("CatVisitHistory.json", folder: "org.maclounge.mac"))
    private var lounge = MacLoungeKeeper(file: .applicationSupport("Lounge.json", folder: "org.maclounge.mac"))
    private let overlay = VisitOverlay()
    // A poll must never restore a notice from one volume with another volume's pressure.
    private struct DiskState: Codable {
        let watch: StorageWatch
        let pressure: StoragePressure
    }
    private let diskStateFile = DurableFile.applicationSupport("StorageDisk.json", folder: "org.maclounge.mac")
    @Published private(set) var diskSettingsSave = DiskSettingsSave.unreadable
    private var diskSavePending = false
    private var diskStateReadable = true
    private var storageWatch = StorageWatch()
    /// Counted test simulators for the phone, read every ten minutes off the main thread; nil when the list or the
    /// job record could not be read.
    private var simulatorSummary: SimulatorSummary?
    private var simulatorsReadAt: TimeInterval?
    private var readingSimulators = false

    private func refreshSimulators() {
        let now = ProcessInfo.processInfo.systemUptime
        guard !readingSimulators, simulatorsReadAt.map({ now - $0 >= 600 }) ?? true else { return }
        readingSimulators = true
        Task.detached(priority: .utility) {
            let summary: SimulatorSummary? = {
                guard let devices = try? SimulatorCleanup.list(nil), let record = try? SimulatorLedger.standard.read()
                else { return nil }
                let rows = Simulators.classify(devices, set: SimulatorCleanup.userSet, owners: record.owners, failures: record.evidence(alive: SimulatorLedger.alive),
                                               runningJobs: record.runningJobs(alive: SimulatorLedger.alive), now: Date())
                let ready = rows.filter { $0.status == .ready }
                return SimulatorSummary(candidates: ready.count,
                                        candidateBytes: ready.compactMap(\.device.dataBytes).reduce(0, +),
                                        kept: rows.count - ready.count)
            }()
            await MainActor.run {
                self.simulatorSummary = summary
                self.simulatorsReadAt = ProcessInfo.processInfo.systemUptime
                self.readingSimulators = false
            }
        }
    }
    private let storageWatchFile = DurableFile.applicationSupport("StorageWatch.json", folder: "org.maclounge.mac")
    private var storagePressure = StoragePressure()
    /// The one build cache offered to the registered iPhone, and what became of the answer to it.
    // Orca names the chosen project again just before anything moves out of or back into its folder.
    // One owner for the offer, its result, the lookup of a moved item and any separate choice. Without a handler that
    // can act on one exact item, the separate choice is never asked; moves still keep their same-volume readings.
    private let survey = CacheSurvey(
        file: .applicationSupport("SurveySequence.json", folder: "org.maclounge.mac"),
        windows: .applicationSupport("SurveyWindows.json", folder: "org.maclounge.mac"))
    private let cacheDesk: PhoneCacheExactItem
    private let cacheTeam: CacheTeamLink
    private var cacheWatch: [AnyCancellable] = []
    private var storageTrend = StorageTrend()
    /// Jobs started through maclounge-job; read every few seconds, never written by the app.
    private let storageJobs = StorageJobLedger.standard
    private let projectJobs: ProjectJobMonitor
    private var runningJobs: (read: TimeInterval, jobs: StorageJobs)?
    private let storagePressureFile = DurableFile.applicationSupport("StoragePressure.json", folder: "org.maclounge.mac")
    private var storageAssistant: StorageAssistant
    private var storageSession: StorageSession
    private var storageAvailable = true
    private var loadingDevices = false
    /// Visits waiting for Finder to confirm the file they point at before they are drawn.
    private let pendingShows = PendingVisitDraws()

    private struct UpdateRun {
        let startedAt: TimeInterval
        var count = 0
        var longestGap: TimeInterval = 0
    }

    private struct Registration: Codable, Equatable, Sendable {
        let deviceID: String
        let key: Data
    }

    init(inventory: ProjectJobMonitor.Inventory? = nil, readGap: ReadGapHost,
         installTrial: ((CacheSurvey, CacheLedger) -> CacheTrialLink)? = nil) {
        self.readGap = readGap
        readGapAuthority = ReadGapAuthority(host: readGap)
        projectJobs = ProjectJobMonitor(file: .applicationSupport("WorkAdvice.json", folder: "org.maclounge.mac"),
                                        inventory: inventory)
        // A change of sharing or of the chosen projects ends the cache offer and any question about a moved item at
        // once, so turning one off and on again between two polls is never taken for no change.
        let team = CacheTeamLink { action, key, current, finished, reply in
            Task { @MainActor in
                defer { finished() }
                guard let bridge = BridgeClient.started, let data = try? JSONEncoder().encode(key), current() else {
                    reply(nil)
                    return
                }
                bridge.cacheWork(action, key: data) { response in
                    reply(response.flatMap { try? JSONDecoder().decode(CacheTeamLink.Reply.self, from: $0) })
                }
            }
        }
        var tools = PhoneCacheDesk.Tools(confirm: { ActionGate.shared.confirms($0) })
        tools.survey = survey
        // Only a paired installation can supply a trial. It must keep the link
        // installed across interruptions and return unknown enrollment on loss
        // of authority. Use this desk's survey and receipts for observations.
        tools.trial = installTrial?(survey, tools.ledger)
        team.attach(to: &tools)
        cacheTeam = team
        cacheDesk = PhoneCacheExactItem(tools: tools)
        let desk = cacheDesk
        cacheWatch = [
            PhoneSharingChoice.shared.$value.dropFirst().removeDuplicates().sink { _ in team.reset(); desk.update(nil) },
            KnowingYou.shared.$projectChoiceUnsaved.dropFirst().sink { if $0 { team.reset(); desk.update(nil) } },
            KnowingYou.shared.$reading.dropFirst().removeDuplicates().sink { _ in team.reset(); desk.update(nil) },
        ]
        // What the desktop cat shows when Mac Agent and the lounge both have news.
        var catPhase = CatPhaseMixer()
        overlay.agentPhase = { [weak agent] in
            catPhase.phase(agent: agent?.phase ?? .ready, lounge: BridgeClient.started?.phase)
        }
        let actions = MacActions()
        self.actions = actions
        actionSession = ActionSession(execute: actions.execute)
        folder = actions.folder
        let assistant = StorageAssistant(folder: { actions.folder })
        storageAssistant = assistant
        storageSession = StorageSession(assistant: assistant)
        cacheWatch.append(PhoneSharingChoice.shared.$value.dropFirst().sink { [weak self] value in
            if !value.sends { self?.pauseReadGap() }
        })
        cacheWatch.append(PhoneSharingChoice.shared.$problem.dropFirst().sink { [weak self] problem in
            if problem != nil { self?.pauseReadGap() }
        })
        cacheWatch.append(PhoneSharingChoice.shared.$value.dropFirst().sink { [weak self] value in
            if !value.sends { self?.weekly.interrupt() }
        })
        cacheWatch.append(PhoneSharingChoice.shared.$problem.dropFirst().sink { [weak self] problem in
            if problem != nil { self?.weekly.interrupt() }
        })
        cacheWatch.append(KnowingYou.shared.$reading.removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.weekly.interrupt()
        })
        cacheWatch.append(KnowingYou.shared.$projectChoiceUnsaved.dropFirst().sink { [weak self] failed in
            if failed { self?.weekly.interrupt() }
        })
        do {
            let decoder = JSONDecoder()
            if let data = try diskStateFile.read() {
                let state = try decoder.decode(DiskState.self, from: data)
                storageWatch = state.watch
                storagePressure = state.pressure
            } else {
                // Only a missing checkpoint permits migration. Never replay stale v2 files on a read error.
                let watch = try storageWatchFile.read().map { try decoder.decode(StorageWatch.self, from: $0) }
                let pressure = try storagePressureFile.read().map { try decoder.decode(StoragePressure.self, from: $0) }
                storageWatch = watch ?? StorageWatch()
                storagePressure = pressure ?? StoragePressure()
            }
        } catch {
            diskStateReadable = false
            logger.error("Could not read disk state. Changes will stay in memory until relaunch.")
        }
        storageNotice = storageWatch.notice
        lowSpaceThreshold = storageWatch.threshold
        storageAlert = Self.shown(storagePressure.alert)
        storageTarget = storagePressure.policy.target
        if diskStateReadable {
            diskSettingsSave = .current(goal: storageTarget, threshold: lowSpaceThreshold)
        }
        storageSession.onReply = { [weak self] request, reply in self?.logStorage(request, reply) }
        BridgeClient.shared.storageState = { [weak self] body in self?.cleanupHost(body) }
        // An error naming the frame that carries the current choice makes it sendable again; others change nothing.
        BridgeClient.shared.frameRefused = { [weak self] ref in self?.cleanup.refused(frame: ref) }
        // A choice the lounge has not applied goes again once the bridge is back.
        BridgeClient.shared.connectedAgain = { [weak self] in
            guard let self, self.cleanup.needsSending else { return }
            self.sendCleanupChoice()
        }
        overlay.onShown = { [weak self] id in
            self?.logger.notice("Cat visit on screen: \(id.uuidString, privacy: .public)")
            self?.visits.overlayShown(id)
        }
        overlay.onFailed = { [weak self] id in
            self?.logger.error("Cat visit could not be drawn: \(id.uuidString, privacy: .public)")
            self?.visits.drawingFailed(id)
        }
        overlay.onEnded = { [weak self] id in self?.visits.overlayEnded(id) }
        overlay.onSkipped = { [weak self] id in
            self?.skipDrawing(id, because: "the file's row was gone or had moved before the visit showed")
        }
        // Earlier test builds kept the visit history in UserDefaults.
        UserDefaults.standard.removeObject(forKey: "catVisitHistory")
        do {
            registration = try store.load()
            lounge.usePhone(registration: registration.map { VisitRegistration.tag(for: $0.key) })
            PhoneSharingChoice.shared.use(registration: registration.map { VisitRegistration.tag(for: $0.key) })
            KnowingYou.shared.use(registration: registration.map { VisitRegistration.tag(for: $0.key) })
            if registration != nil { status = .paired }
            visits.load(registration: registration.map { VisitRegistration.tag(for: $0.key) })
            storageAssistant.registration = registration.map { VisitRegistration.tag(for: $0.key) }
        } catch {
            storageAvailable = false
            message = "MacLounge could not read the registration from Keychain."
        }
        // The room is kept apart from the registration: show it even when Keychain cannot be read.
        refreshLounge()
    }

    var needsPairing: Bool { registration == nil }

    /// The tasks Keep Awake can follow now.
    var keepAwakeTasks: [String: KeepAwakeTask] {
        var tasks: [String: KeepAwakeTask] = [:]
        if let task = agent.keepAwakeTask { tasks[task.key] = task.state }
        tasks.merge(BridgeClient.started?.tasks.tasks ?? [:]) { _, lounge in lounge }
        return tasks
    }

    /// Hands a new Keep Awake offer to the cat, and takes back one that was answered or whose task ended.
    private func raiseKeepAwakeOffer() {
        let open = keepAwake.offer.open?.key
        if open != raisedOffer {
            if let raised = raisedOffer { BridgeClient.started?.withdrawOffer(task: raised) }
            if let open, let text = keepAwake.offer.text(title: keepAwakeTitle(open)) {
                BridgeClient.started?.offerKeepAwake(task: open, text: text)
            }
            raisedOffer = open
        }
        // Every pass: an offer held while the user was busy appears here once the cat has said it.
        let said = BridgeClient.started?.standingOffers.first { $0 == open }
        let notice = said.flatMap { keepAwake.offer.text(title: keepAwakeTitle($0)) }
        if notice != keepAwakeNotice { keepAwakeNotice = notice }
    }

    /// A name for each task the user can pick in Keep Awake.
    func keepAwakeTitle(_ key: String) -> String {
        if key.hasPrefix("agent:") { return agent.question.isEmpty ? "Mac Agent request" : "Mac Agent: \(agent.question)" }
        return BridgeClient.started?.tasks.title(key) ?? "Lounge task"
    }
    var canPair: Bool { storageAvailable && !pairing && registration == nil }

    func run() async {
        defer { weekly.interrupt() }
        defer { pauseReadGap() }
        while !Task.isCancelled {
            if !pairing { await poll() }
            keepAwake.update(tasks: keepAwakeTasks, estimates: BridgeClient.started?.tasks.estimates ?? [:])
            raiseKeepAwakeOffer()
            if let command = visits.tick(now: ProcessInfo.processInfo.systemUptime, lastReply: lastSeen) {
                apply([command])
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func pair(deviceID: String, code: String) async {
        guard canPair, code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) else { return }
        pairing = true
        message = nil
        defer { pairing = false }
        let existing = draft.flatMap { $0.deviceID == deviceID ? $0 : nil }
        let candidate = existing ?? Registration(deviceID: deviceID, key: SessionCipher.makeKey())
        draft = candidate
        do {
            let reply = try await perform {
                guard let device = try USBMux.devices().first(where: { $0.id == deviceID }) else {
                    throw USBMux.Failure.deviceUnavailable
                }
                let (reply, _) = try USBMux.exchange(device: device) { _ in
                    .pair(code: code, key: candidate.key)
                }
                return reply
            }
            guard reply == .paired else {
                message = "Check the code and make sure the iPhone is not already registered to another Mac."
                return
            }
            try store.save(candidate)
            pauseReadGap(removing: true)
            // A new registration starts unasked: what an earlier one chose never reaches this iPhone.
            PhoneSharingChoice.shared.use(registration: VisitRegistration.tag(for: candidate.key))
            KnowingYou.shared.use(registration: VisitRegistration.tag(for: candidate.key))
            cacheTeam.reset(); cacheDesk.update(nil)
            cacheDesk.interruptReturns()
            agent.allowPhone = false
            agent.location = .unknown
            registration = candidate
            lounge.usePhone(registration: VisitRegistration.tag(for: candidate.key))
            storageAssistant.registration = VisitRegistration.tag(for: candidate.key)
            if let command = visits.use(registration: VisitRegistration.tag(for: candidate.key)) { apply([command]) }
            refreshLounge()
            draft = nil
            status = .paired
        } catch let error as RegistrationStore<Registration>.Failure {
            logger.error("Could not write pairing to Keychain (\(error.status, privacy: .public)).")
            message = "MacLounge could not save the registration to Keychain."
        } catch {
            message = "Connect the iPhone by USB and leave MacLounge open on it."
        }
    }

    func forgetDevice() {
        guard !pairing else { return }
        do {
            try store.remove()
            pauseReadGap(removing: true)
            PhoneSharingChoice.shared.forget()
            KnowingYou.shared.forget()
            cacheTeam.reset(); cacheDesk.update(nil)
            cacheDesk.interruptReturns()
            agent.allowPhone = false
            agent.location = .unknown
            registration = nil
            draft = nil
            lastSeen = nil
            updateRun = nil
            pollCount = 0
            actionSession = ActionSession(execute: actions.execute)
            storageAssistant.registration = nil
            storageSession.invalidateReview()
            storageSession = StorageSession(assistant: storageAssistant)
            storageSession.onReply = { [weak self] request, reply in self?.logStorage(request, reply) }
            pendingShows.cancel(nil)
            if let command = visits.use(registration: nil) { apply([command]) }
            lounge.forgetPhone()
            refreshLounge()
            status = .waiting
            activeRoute = nil
            wifiPeer.discover(key: nil)
            message = nil
            storageAvailable = true
            sharesDiskSpace = false
        } catch {
            message = "MacLounge could not remove the registration from Keychain."
        }
    }

    private func endFileVisit() {
        guard let id = visits.visit.showing, storageSession.pointsAtFile(visit: id) else { return }
        pendingShows.cancel(id)
        overlay.withdraw(id)
        visits.drawingSkipped(id)
    }

    func pickFolder() {
        if let chosen = actions.chooseFolder() { folder = chosen }
    }

    func useDownloads() {
        folder = actions.useDownloads()
    }

    func setLowSpaceThreshold(_ value: UInt64) {
        storageWatch.setThreshold(value)
        lowSpaceThreshold = storageWatch.threshold
        storageNotice = storageWatch.notice
        saveDiskState()
    }

    /// Checks the disk reading once a second, whether or not an iPhone is connected.
    private func watchStorage(_ metrics: Metrics) {
        let now = ProcessInfo.processInfo.systemUptime
        // The share of the disk, the trend and the user's own level, judged here whatever the phone or the model do.
        let sample = StorageSample(volume: sampler.volume, total: metrics.diskTotal, free: metrics.diskFree, now: now)
        storageTrend.add(sample)
        var runsOut: TimeInterval?
        let outlook = storageTrend.outlook(now: now)
        if case let .runsOut(seconds, _, _) = outlook { runsOut = seconds }
        if runningJobs.map({ now - $0.read >= 5 }) ?? true {
            // A jobs file that cannot be read gives no job reason; the share, the trend and the level still apply.
            runningJobs = (try? storageJobs.read()).map { (now, $0) }
        }
        // What jobs under way still expect to use: their reservation against what is free, or unknown when one runs
        // with nothing known about it.
        var job: UInt64??
        if let jobs = runningJobs?.jobs, !jobs.running.isEmpty {
            job = jobs.reserved > 0 ? .some(jobs.reserved) : (jobs.runningUnknown ? .some(nil) : nil)
        }
        let disk = storagePressure.observeDisk(sample, watch: &storageWatch, runsOut: runsOut, job: job)
        if storageNotice != storageWatch.notice { storageNotice = storageWatch.notice }
        storageAlert = Self.shown(storagePressure.alert)
        if disk.needsSave || diskSavePending { saveDiskState() }
        switch disk.watch {
        case let .opened(id):
            logger.notice("Low disk space suggestion opened: \(id.uuidString, privacy: .public), level \(self.storageWatch.threshold, privacy: .public) bytes")
        case let .resolved(id):
            logger.notice("Low disk space suggestion resolved: \(id.uuidString, privacy: .public)")
        case nil: break
        }
        if let old = disk.replacedEpisode {
            storageRaisedAt = nil
            logger.notice("Disk pressure withdrawn on volume change: \(old.uuidString, privacy: .public)")
        }
        if disk.investigate {
            // A local assessment of existing readings only. Never open a review, scan files or ask the agent.
            let review = StorageAnswer.make(trend: storageTrend, now: now, free: sample.free, total: sample.total,
                                            target: storagePressure.policy.target, jobs: runningJobs?.jobs,
                                            volume: sample.volume, reserve: storagePressure.policy.jobReserve)
            let summary = review.lines(korean: false).joined(separator: " ")
            logger.info("Quiet disk assessment: \(summary, privacy: .private)")
        }
        guard let change = disk.pressure else { return }
        switch change {
        case let .raised(alert):
            storageRaisedAt = sharesDiskSpace ? now : nil
            tellLounge(alert, outlook: outlook)
            logger.notice("Disk pressure raised to \(String(describing: alert.stage), privacy: .public): free \(alert.free, privacy: .public) of \(alert.total ?? 0, privacy: .public) bytes, \(alert.why.joined(separator: "; "), privacy: .public), episode \(alert.episode.uuidString, privacy: .public), policy \(alert.policy, privacy: .public)")
        case .updated, .lowered:
            break
        case let .ended(episode):
            storageRaisedAt = nil
            logger.notice("Disk pressure ended: episode \(episode.uuidString, privacy: .public)")
        }
    }

    /// Use the phone cue stage for identity. Two different cues can both display as warning.
    /// Numbers and reasons only, no paths.
    private func tellLounge(_ alert: StorageAlert, outlook: StorageTrend.Outlook) {
        let record = runningJobs?.jobs
        let jobs = record.map { StorageEvidence.jobs($0) } ?? StorageEvidence.jobsUnknown
        let event: [String: Any] = [
            "source": "mac_storage", "kind": "storage_pressure", "subject": alert.title,
            "payload": [
                "external_id": "storage:\(alert.episode.uuidString):\(alert.cueStage.rawValue)",
                "stage": alert.stage.rawValue,
                "read_disk_pressure": StorageEvidence.pressure(alert, outlook: outlook),
                "read_storage_jobs": jobs,
                // Whether the job record could be read, and nothing runs that it knows nothing about.
                "jobs": record.map { $0.runningUnknown ? "unknown" : "known" } ?? "unknown",
            ] as [String: Any],
        ]
        BridgeClient.shared.send("event", event)
    }

    /// The answer to "how is the disk doing?" right now, from the readings kept here: free now and an hour ago, the
    /// person's own goal, the rate and time to run out, what running jobs still expect and, for a job named, the room it
    /// leaves, judged as `maclounge-job check` does. Nothing is asked of a model.
    /// With no job chosen, a need typed is checked as a first run of a new job.
    func storageAnswer(korean: Bool, next: StorageJobKey? = nil, need: String = "") -> [String] {
        let now = ProcessInfo.processInfo.systemUptime
        let jobs = try? storageJobs.read()
        let typed = DiskNowPanel.need(need)
        var stated: UInt64?
        if case let .bytes(n) = typed { stated = n }
        // No job chosen means a new one: with its need blank the answer says to type it.
        let job = next ?? .firstRun
        return StorageAnswer.make(trend: storageTrend, now: now, free: metrics?.diskFree, total: metrics?.diskTotal,
                                  target: storagePressure.policy.target, jobs: jobs, next: job, stated: stated,
                                  statedInvalid: typed == .invalid, statedAmbiguous: typed == .ambiguous, volume: sampler.volume,
                                  reserve: storagePressure.policy.jobReserve).lines(korean: korean)
    }

    /// Jobs that have run before, for choosing the next one; the record is only read.
    var storageJobKeys: [StorageJobKey] {
        guard let jobs = try? storageJobs.read() else { return [] }
        var seen = Set<StorageJobKey>()
        return jobs.done.map(\.key).reversed().filter { seen.insert($0).inserted }
    }

    /// Allows the lounge to propose cleanup in one folder, or closes it (nil). The lounge keeps the folder beside its
    /// ledger; nothing moves until a card for one file is approved there.
    func allowCleanup(in folder: URL?) {
        cleanup.choose(folder)
        sendCleanupChoice()
    }

    /// Sends the chosen folder (or the closing) as the lounge has not yet applied it. A frame the bridge could not take
    /// stays marked unsent and goes again on the next connection; until the lounge applies it, nothing new is asked.
    func sendCleanupChoice() {
        cleanup.sent(BridgeClient.shared.send("storage_roots", StorageCleanup.roots(cleanupFolder)))
    }

    /// The lounge's own account of cleanup: what it applied and what its ledger can put back.
    private func cleanupHost(_ body: [String: Any]) {
        cleanup.host(
            applied: body["applied"] as? String, roots: body["roots"] as? [String] ?? [],
            shelved: CleanupState.shelved(body))
    }

    /// Asks the lounge about one file in the allowed folder: look at it, move it to the shelf, or put it back. Returns
    /// why it was not sent, or nil once it was.
    @discardableResult
    func proposeCleanup(_ file: URL, want: String) -> String? {
        guard let folder = cleanupFolder else { return "No folder has been approved for cleanup suggestions." }
        guard let path = StorageCleanup.relative(file, in: folder) else { return "Choose a file inside the approved folder." }
        return proposeCleanup(path: path, want: want)
    }

    @discardableResult
    func proposeCleanup(path: String, want: String) -> String? {
        guard cleanup.canPropose else { return cleanup.wanted == nil ? "No folder has been approved for cleanup suggestions." : cleanup.status }
        guard let frame = StorageCleanup.candidate(path, want: want) else { return "This cleanup action is unavailable." }
        // What can be put back changes only when the lounge reports a finished move or put-back.
        guard BridgeClient.shared.send("storage_candidate", frame) != nil else { return "Could not send to Lounge." }
        return nil
    }

    /// The person's own free space goal; none unless they set one. Saved with the disk pressure state.
    func setStorageTarget(_ value: UInt64?) {
        storagePressure.policy.target = value
        storageTarget = value
        saveDiskState()
    }

    /// The menu shows pressure from caution up; attention alone stays quiet.
    private static func shown(_ alert: StorageAlert?) -> StorageAlert? {
        alert.flatMap { $0.stage >= .caution ? $0 : nil }
    }

    private func saveDiskState() {
        guard diskStateReadable else { return }
        let status: DiskSettingsSave
        do {
            try diskStateFile.write(JSONEncoder().encode(DiskState(watch: storageWatch, pressure: storagePressure)))
            diskSavePending = false
            status = .current(goal: storageTarget, threshold: lowSpaceThreshold)
        } catch {
            diskSavePending = true
            status = diskSettingsSave.afterFailure(goal: storageTarget, threshold: lowSpaceThreshold)
            logger.error("Could not save the disk state.")
        }
        if diskSettingsSave != status { diskSettingsSave = status }
    }

    private func logStorage(_ request: StorageRequest, _ reply: StorageReply) {
        let kind: String
        switch request.kind {
        case .scan: kind = "list"
        case .reveal: kind = "reveal"
        case .move: kind = "move"
        }
        let freed = reply.freedBytes.map { " freed \($0) bytes" } ?? ""
        let measured = reply.freeBefore.map { " free \($0) -> \(reply.freeAfter.map(String.init) ?? "unknown")" } ?? ""
        logger.notice("Storage \(kind, privacy: .public): \(reply.outcome.rawValue, privacy: .public)\(measured, privacy: .public)\(freed, privacy: .public) \(request.id.uuidString, privacy: .public)")
    }

    private func poll() async {
        guard !loadingDevices else { return }
        loadingDevices = true
        defer { loadingDevices = false }

        // Registration, sharing and project changes invalidate the link during this await.
        // Read the rest of the poll only after refreshing the single-use note.
        if sharesDiskSpace && PhoneSharingChoice.shared.value.sends {
            // A catalog refresh can replace the project behind an unchanged folder selection.
            cacheDesk.update(cacheLive(registration))
            await cacheTeam.refresh()
        }
        let current = registration
        wifiPeer.discover(key: current?.key)
        let metrics = sampler.snapshot(pressure: pressure.current())
        let reading = sampler.disk
        let measured = ReadGapHost.Time.current
        self.metrics = metrics
        watchStorage(metrics)
        let receipt = actionSession.pendingReceipt
        let outboundMetrics = sharesDiskSpace ? metrics : metrics.withoutDiskSpace()
        // The suggestion and the files are part of disk space, so they go to the phone only while it is shared.
        // Without sharing, only what happened to a move the phone already started is sent.
        storageSession.sharing = sharesDiskSpace
        let noticeAge = storageWatch.notice?.openedAt.map { max(0, Date().timeIntervalSince($0)) }
        if sharesDiskSpace { refreshSimulators() }
        let storage = storageSession.outbound(
            notice: storageWatch.notice, noticeAge: noticeAge, pressure: Self.shown(storagePressure.confirmedAlert),
            pressureAge: storageRaisedAt.map { ProcessInfo.processInfo.systemUptime - $0 },
            simulators: simulatorSummary)
        // The saved room goes whole with every poll, so a phone that missed a reply or relaunched catches up.
        // Rooms go only to a phone that said it reads them, and never push the poll past what the wire carries.
        let roomFrame = phoneReadsRooms ? BridgeClient.started?.roomFrame() : nil
        // One build cache in a folder the user chose on this iPhone, only while disk space and requests are shared
        // with it, and looked for only when disk space runs low.
        let live = cacheLive(current)
        let cacheShared = live != nil
        cacheDesk.update(live)
        survey.sample(volume: UUID(uuidString: sampler.volume), capacity: metrics.diskFree == nil ? nil : metrics.diskTotal)
        if cacheShared, storagePressure.confirmedAlert != nil { cacheDesk.searchIfNeeded() }
        // Checks, off the main thread, whether the move this connection just made may be asked about once more.
        cacheDesk.prepareInvitation()
        var cacheCard = cacheDesk.cacheOffer
        if let id = cacheCard?.id { cacheCard?.experience = cacheTeam.note(id) }
        let gapFrame = readGapFrame(reading, at: measured)
        let request = MacPoll(metrics: outboundMetrics, receipt: receipt, visit: visits.outbound, storage: storage,
                              lounge: lounge.room, agent: agent.outbound, loungeCard: BridgeClient.started.flatMap { $0.shareWithPhone ? $0.phoneCard : nil },
                              darkAppearance: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
                              keepAwake: keepAwake.phoneStatus, roomCapabilities: [RoomSync.capability],
                              room: roomFrame,
                              loungeConfirm: BridgeClient.started.flatMap { $0.shareWithPhone ? $0.phoneConfirm : nil },
                              loungeRefused: BridgeClient.started.flatMap { $0.shareWithPhone ? $0.refusals.phoneNotice : nil },
                              loungeAccess: BridgeClient.started.flatMap { $0.shareWithPhone ? $0.phoneAccess : nil },
                              phoneSharing: PhoneSharingChoice.shared.value,
                              sharingReceipt: PhoneSharingChoice.shared.receipt,
                              sharingRevision: PhoneSharingChoice.shared.revision,
                              sharingStopPending: PhoneSharingChoice.shared.stopRetryID != nil,
                              projectQuestion: KnowingYou.shared.question,
                              projectReceipt: KnowingYou.shared.projectReceipt,
                              memory: KnowingYou.shared.view,
                              memoryReceipt: KnowingYou.shared.memoryReceipt,
                              cacheOffer: cacheCard, cacheOutcome: cacheDesk.cacheOutcome,
                              cacheShared: cacheShared, cacheReturn: cacheDesk.cacheReturn,
                              workNotice: observation(live, offer: cacheCard))
            .withReadGap(gapFrame).fittingRoom()
        let checkedPoll: @MainActor @Sendable () -> MacPoll = { [weak self] in
            guard let gapFrame else { return request }
            guard let self else { return request.withoutReadGap() }
            do {
                guard try self.readGap.maySend(gapFrame, current: self.readGapLive),
                      self.registration == current else { return request.withoutReadGap() }
                return request
            } catch {
                self.pauseReadGap()
                return request.withoutReadGap()
            }
        }
        let weeklyGeneration = weekly.generation
        let needsCheck = gapFrame != nil || weekly.hasPage
        let requestAtSend: @MainActor @Sendable (ConnectionRoute) -> MacPoll = { [weak self] route in
            let ready = checkedPoll()
            guard let self, self.weekly.hasPage, self.registration == current else { return ready }
            return ready.includingWeekly(self.weekly.page(registration: self.weeklyRegistration(route, matching: live)))
        }
        let result = try? await perform {
            let devices = try USBMux.devices()
            guard let current, let device = devices.first(where: { $0.id == current.deviceID }) else {
                return (devices, nil as (PhoneReply, Data)?)
            }
            let exchange = try? USBMux.exchange(device: device) { challenge in
                // Recheck live permissions after the phone challenge arrives on the USB queue.
                let ready = needsCheck ? DispatchQueue.main.sync { requestAtSend(.usb) } : request
                return try ready.sealedWeeklyPoll(key: current.key, context: .usb(challenge))
            }
            return (devices, exchange)
        }
        guard !Task.isCancelled else { return }
        let detected = result?.0 ?? []
        if devices != detected { devices = detected }
        guard let current, current == registration else { return }

        let response = await PollResponse.preferred(usb: result?.1) {
            try? await wifiPeer.exchange({ requestAtSend(.wifi) }, key: current.key)
        }
        guard !Task.isCancelled, current == registration else { return }

        guard let response else {
            markDisconnected()
            return
        }
        let phoneStatus = try? actionSession.receiveStatus(response.reply, key: current.key,
                                                           context: response.context, acknowledging: receipt)
        guard let phoneStatus else {
            weekly.interrupt()
            if response.route == .wifi { logger.debug("Discarded a Wi-Fi reply that did not authenticate.") }
            if response.route == .usb, response.reply == .rejected {
                markDisconnected()
                status = .rejected
            } else if ConnectionStatus.resolve(lastReceivedAt: lastSeen, now: ProcessInfo.processInfo.systemUptime) != .live {
                markDisconnected()
            }
            return
        }

        let time = ProcessInfo.processInfo.systemUptime
        wifiPeer.authenticated(phoneStatus, via: response.route)
        let gap = lastSeen.map { time - $0 } ?? 0
        let newSession = PhoneCacheSession.breaks(previous: activeRoute, route: response.route,
                                                  lastSeen: lastSeen, now: time)
        lastSeen = time
        pollCount += 1
        let route = response.route
        // Another authenticated session, on another route or the same one after the connection was lost: a question
        // about a moved item is never carried over to it, before any answer in this reply is read.
        if newSession { cacheTeam.reset(); cacheDesk.interruptReturns() }
        if newSession { readGap.interrupt() }
        if activeRoute != route {
            logger.notice("\(route.displayName, privacy: .public) updates active. Gap in seconds: \(gap, privacy: .public)")
            activeRoute = route
        }
        recordUpdate(metrics: outboundMetrics, at: time, gap: gap)
        if !sharesDiskSpace, phoneStatus.storage?.request != nil {
            logger.notice("Storage request not started because disk space is not shared.")
        }
        storageSession.sharing = sharesDiskSpace
        storageSession.receive(phoneStatus.storage, respondingTo: storage.reviewID)
        let pendingWrite = lounge.needsWrite
        if lounge.receive(phoneStatus.loungeAcknowledgement, registration: VisitRegistration.tag(for: current.key))
            || pendingWrite != lounge.needsWrite {
            refreshLounge()
        }
        // Recheck an extended invitation while it is on screen.
        let offered = phoneStatus.visit?.phase == .arrive ||
            (phoneStatus.visit?.phase == .stay && phoneStatus.visit?.interactive == true)
        let quiet = offered && VisitQuiet.holds(quietVisits: quietVisits, quietDuringFocus: quietDuringFocus,
                                                focused: focus.isFocused)
        let canShow = offered && !quiet && VisitOverlay.canShowVisit()
        // The ledger saves a visit before it may be drawn, so a restarted Mac never draws it again.
        let commands = visits.receive(phoneStatus.visit, now: time, canShow: canShow)
        if let unsaved = visits.unsaved {
            logger.error("Cat visit not drawn because its record could not be saved: \(unsaved.uuidString, privacy: .public)")
        }
        apply(commands, interactive: phoneStatus.visit?.interactive == true)
        agent.location = CatLocation(stage: phoneStatus.catStage, shown: visits.outbound?.phase == .arrived)
        // Only this registration's authenticated status gets here, so its answer is the user's choice on that iPhone.
        if let answer = phoneStatus.sharingAnswer {
            PhoneSharingChoice.shared.receive(answer, respondingTo: request.sharingRevision)
        }
        if let answer = phoneStatus.projectAnswer { KnowingYou.shared.receive(answer) }
        if let answer = phoneStatus.memoryAnswer { KnowingYou.shared.receive(answer) }
        weekly.receive(phoneStatus, registration: weeklyRegistration(route, matching: live),
                       interrupted: newSession || weeklyGeneration != weekly.generation)
        if let gapFrame {
            do {
                try readGap.receive(phoneStatus, from: VisitRegistration.tag(for: current.key),
                                    for: gapFrame, current: readGapLive)
            } catch {
                pauseReadGap()
                logger.error("Could not verify the saved disk reading choice.")
            }
        }
        // The sharing and projects this same reply just changed apply before its cache answer, never the copy the
        // Mac computed before sending.
        cacheDesk.receive(phoneStatus.cacheAnswer, phoneStatus.cacheReturn, live: cacheLive(current, reply: phoneStatus),
                          registration: VisitRegistration.tag(for: current.key))
        KnowingYou.shared.refreshIfStale()
        if let lounge = BridgeClient.started, lounge.shareWithPhone, let reply = phoneStatus.loungeReply { lounge.phone(reply) }
        phoneReadsRooms = RoomSync.supported(phoneStatus.roomCapabilities)
        if let lounge = BridgeClient.started, let room = phoneStatus.room { lounge.phone(room) }
        BridgeClient.started?.phoneConfirmed(phoneStatus.loungeConfirmed)
        agent.receive(phoneStatus.agent)
        // A stop names the choice the phone saw, so one sent for an earlier choice cannot end a newer one.
        if let stop = phoneStatus.keepAwakeStop { keepAwake.send(.stopChoice(stop)) }
        if let cpu = outboundMetrics.cpuPercent, let memory = outboundMetrics.memoryUsed,
           let disk = outboundMetrics.diskFree {
            logger.debug("\(route.displayName, privacy: .public) sample CPU \(cpu, privacy: .public) percent, memory \(memory, privacy: .public)/\(outboundMetrics.memoryTotal, privacy: .public) bytes, disk \(disk, privacy: .public) bytes, pressure \(outboundMetrics.memoryPressure?.rawValue ?? "unavailable", privacy: .public)")
        }
        status = .live
    }

    /// Saves the room as the next revision; the next poll offers it to the iPhone.
    @discardableResult
    func saveLounge(_ layout: LoungeLayout) throws -> LoungeRoom {
        let room = try lounge.save(layout)
        logger.notice("Lounge room saved as revision \(room.revision, privacy: .public)")
        refreshLounge()
        return room
    }

    private func refreshLounge() {
        // Only the editor follows the recovery draft. Polls always use lounge.room.
        let room = lounge.room ?? lounge.recoveryDraft
        let sync = lounge.sync(registration: registration.map { VisitRegistration.tag(for: $0.key) })
        if loungeRoom != room { loungeRoom = room }
        if loungeSync != sync { loungeSync = sync }
        let problem: String?
        if lounge.problem == .unreadable {
            problem = "MacLounge could not read the saved lounge room. Saving replaces it."
        } else if lounge.recoveryDraft != nil {
            problem = "This room came from your iPhone. MacLounge couldn’t save it on this Mac. Check storage and try Save again."
        } else if lounge.needsWrite {
            problem = "MacLounge couldn’t save the latest iPhone sync status. Check your Mac’s available storage."
        } else {
            problem = nil
        }
        if loungeProblem != problem { loungeProblem = problem }
    }

    private func apply(_ commands: [MacVisit.Command], interactive: Bool = false) {
        for command in commands {
            switch command {
            case let .show(id):
                // Any visit other than one started to point at a file appears in the corner.
                guard storageSession.pointsAtFile(visit: id) else {
                    logger.notice("Cat visit drawing: \(id.uuidString, privacy: .public)")
                    overlay.show(id, interactive: interactive)
                    continue
                }
                // A visit started for a file Finder confirmed points at that file, once, only while Finder still
                // shows exactly that file selected. When it cannot, it ends quietly rather than appearing
                // somewhere else as if it had found the file.
                guard storageSession.sharing, let pointer = storageSession.pointer, pointer.visit == id,
                      let file = storageAssistant.fileToPointAt(reveal: pointer.reveal) else {
                    skipDrawing(id, because: "the file is no longer the one Finder confirmed")
                    continue
                }
                pendingShows.begin(id)
                Task { [weak self] in
                    guard let self else { return }
                    // Finder and its row are asked while the visit stays pending, so one ended, dismissed or
                    // disconnected during either question is not drawn.
                    let assistant = storageAssistant
                    guard let (confirmed, found) = await pendingShows.resolve(id, {
                        let confirmed = await assistant.confirmSelection(file)
                        let found = confirmed == nil || Task.isCancelled ? nil : await FinderTarget.locate(file: file)
                        return (confirmed, found)
                    }) else { return }
                    // Sharing, quiet visits and the screen can change while Finder answers: they are checked again.
                    guard storageSession.sharing, let still = storageSession.pointer, still == pointer else {
                        skipDrawing(id, because: "disk space is no longer shared or the visit no longer points at the file")
                        return
                    }
                    guard !VisitQuiet.holds(quietVisits: quietVisits, quietDuringFocus: quietDuringFocus,
                                            focused: focus.isFocused),
                          VisitOverlay.canShowVisit() else {
                        skipDrawing(id, because: "visits are quiet or the screen cannot show one now")
                        return
                    }
                    guard let identity = confirmed, FileIdentity(file) == identity else {
                        skipDrawing(id, because: "Finder no longer shows the file selected")
                        return
                    }
                    // Only the file's own row counts: a Finder window without it is not touched instead.
                    guard let target = found else {
                        skipDrawing(id, because: "Finder does not show the file's row")
                        return
                    }
                    guard overlay.canPoint(at: target) else {
                        skipDrawing(id, because: "there is no room beside the file to point at it")
                        return
                    }
                    logger.notice("Cat visit drawing: \(id.uuidString, privacy: .public) beside the file selected in Finder")
                    // While the cat is beside the row, Finder must still select this same file, by path and identity,
                    // not another file with its name in another tab, and show it in the same place.
                    overlay.show(id, at: target, recheck: { [weak self] in
                        guard let self, !Task.isCancelled, storageSession.sharing, storageSession.pointer == pointer,
                              let current = await FinderTarget.locate(file: file),
                              !Task.isCancelled, storageSession.sharing, storageSession.pointer == pointer,
                              assistant.isCurrentPointingFile(file, identity: identity) else { return nil }
                        return current
                    })
                    logger.notice("Cat visit placed: \(self.overlay.placement, privacy: .public)")
                }
            case let .dismiss(id):
                logger.notice("Cat visit dismissed: \(id.uuidString, privacy: .public)")
                pendingShows.cancel(id)
                overlay.dismiss(id)
            }
        }
    }

    /// Ends an accepted visit without drawing it. The phone hears the same answer as from a busy Mac.
    private func skipDrawing(_ id: UUID, because reason: String) {
        logger.notice("Cat visit not drawn, \(reason, privacy: .public): \(id.uuidString, privacy: .public)")
        visits.drawingSkipped(id)
    }

    private func readGapLocal() -> ReadGapAuthority.Local {
        let choice = PhoneSharingChoice.shared
        let tag = registration.map { VisitRegistration.tag(for: $0.key) }
        return .init(registration: tag, diskShared: sharesDiskSpace,
                     sharing: choice.problem == nil ? choice.value : .unreadable, volume: sampler.disk.volumeID)
    }

    // Only an installed owner service with a live revocation subscription may
    // start and finish these checks. No query is made by a poll or ledger callback.
    func beginReadGapCheck(_ source: ReadGapAuthority.Source?) throws -> ReadGapAuthority.Request? {
        try readGapAuthority.begin(source, local: readGapLocal(), at: .current)
    }

    @discardableResult
    func finishReadGapCheck(_ data: Data?, for request: ReadGapAuthority.Request,
                            current: ReadGapAuthority.Source?) throws -> Bool {
        try readGapAuthority.finish(data, for: request, current: current, local: readGapLocal(), at: .current)
    }

    // The service ends its Validity first, even while the main actor is saving.
    func endReadGapCheck(revoked: Bool) throws {
        try readGapAuthority.pause(removing: revoked)
    }

    private func readGapLive() -> ReadGapHost.Live {
        readGapAuthority.live(readGapLocal(), at: .current)
    }

    private func readGapFrame(_ disk: DiskReading, at time: ReadGapHost.Time) -> ReadGapHost.Frame? {
        let connected = activeRoute != nil && ConnectionStatus.resolve(lastReceivedAt: lastSeen, now: time.uptime) == .live
        do {
            return try readGap.observe(disk, at: time, connected: connected, current: readGapLive)
        } catch {
            pauseReadGap()
            logger.error("Could not verify the saved disk reading suggestion.")
            return nil
        }
    }

    private func pauseReadGap(removing: Bool = false) {
        do { try endReadGapCheck(revoked: removing) }
        catch { logger.error("Could not record the interruption of disk reading suggestions.") }
    }

    /// What the cache desk may offer now: only while disk space and requests are shared with this registration, inside
    /// the folders of the projects the user chose on it.
    private func cacheLive(_ current: Registration?, reply: PhoneStatus? = nil) -> PhoneCacheDesk.Live? {
        guard let current else { return nil }
        return .current(registration: VisitRegistration.tag(for: current.key),
                        folders: KnowingYou.shared.chosenFolders, diskShared: sharesDiskSpace,
                        sharing: PhoneSharingChoice.shared.value, reply: reply)
    }

    /// Only the current phone selection, using the existing job reading and
    /// a local recheck. A missing runner inventory supplies no queue counts.
    private func observation(_ selected: PhoneCacheDesk.Live?, offer: CacheOffer?) -> WorkNotice? {
        guard let selected, !selected.folders.isEmpty else { return nil }
        let at = Int64(Date().timeIntervalSince1970)
        if let notice = projectJobs.notice(folders: selected.folders, at: at, jobs: runningJobs?.jobs,
            current: { self.survey.jobScope(project: $0) },
            reread: { try? self.storageJobs.recorded() }) { return notice }
        guard let notice = survey.current(at: Date()), selected.folders[notice.project] != nil,
              case let .buildFiles(_, _, match) = notice.detail, match == nil || match == offer?.id
        else { return nil }
        return notice
    }

    private func weeklyRegistration(_ route: ConnectionRoute, matching expected: PhoneCacheDesk.Live?) -> String? {
        let now = ProcessInfo.processInfo.systemUptime
        let sharing = PhoneSharingChoice.shared
        guard let registration, storageAvailable, activeRoute == route, status == .live,
              let lastSeen, lastSeen <= now, ConnectionStatus.resolve(lastReceivedAt: lastSeen, now: now) == .live,
              sharesDiskSpace, sharing.value.sends, sharing.problem == nil,
              !KnowingYou.shared.projectChoiceUnsaved,
              let expected, cacheLive(registration) == expected else { return nil }
        return expected.registration
    }

    private func markDisconnected() {
        weekly.interrupt()
        readGap.interrupt()
        cacheTeam.reset()
        BridgeClient.started?.phoneLost()
        cacheDesk.interruptReturns()
        agent.location = .unknown
        pendingShows.disconnect { id in visits.drawingSkipped(id) }
        if let id = visits.visit.showing, storageSession.pointsAtFile(visit: id) {
            overlay.withdraw(id)
        }
        updateRun = nil
        if let activeRoute {
            logger.notice("Authenticated \(activeRoute.displayName, privacy: .public) updates interrupted.")
        }
        activeRoute = nil
        status = .disconnected
    }

    private func recordUpdate(metrics: Metrics, at time: TimeInterval, gap: TimeInterval) {
        guard metrics.cpuPercent != nil, metrics.memoryUsed != nil, metrics.diskFree != nil else {
            updateRun = nil
            return
        }
        if gap >= 5 { updateRun = nil }
        var run = updateRun ?? UpdateRun(startedAt: time)
        if run.count > 0 { run.longestGap = max(run.longestGap, gap) }
        run.count += 1
        updateRun = run
        let duration = time - run.startedAt
        if run.count.isMultiple(of: 60) || (duration >= 3600 && duration - gap < 3600) {
            logger.notice("Complete samples: \(run.count, privacy: .public), seconds: \(duration, privacy: .public), longest gap: \(run.longestGap, privacy: .public)")
        }
    }

    private func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }
}
