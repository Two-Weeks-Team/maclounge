import AppKit
import MacFreeSpace
import MacLoungeKit
import Network

/// Whether requests and updates go to the registered iPhone, as chosen there once or on this Mac, saved per
/// registration. It lives apart from `BridgeClient`, which starts only with the Lounge window, so the Mac can ask the
/// iPhone without opening Lounge files or the socket.
@MainActor
final class PhoneSharingChoice: ObservableObject {
  static let shared = PhoneSharingChoice(store: .applicationSupport())
  @Published private(set) var value: PhoneSharing = .notAsked
  @Published private(set) var stopRetryID: UUID?
  @Published private(set) var problem: String?
  /// What the Mac tells the iPhone about its latest answer.
  private(set) var receipt: SharingReceipt?
  var revision: UUID { keeper.revision }
  private var keeper: PhoneSharingKeeper

  init(store: PhoneSharingStore) {
    // MacLink loads its registration before applicationDidFinishLaunching.
    keeper = PhoneSharingKeeper(startingMacWith: store)
  }

  /// The registration in use, or nil when none. A new registration has its own choice, so a choice made for one
  /// iPhone never goes to another (the reason pairing used to turn sharing off).
  func use(registration: String?) {
    keeper.use(registration: registration)
    publish()
  }

  /// The registration was removed: its choice goes with it.
  func forget() {
    keeper.forget()
    publish()
  }

  /// The user's change on this Mac's switch.
  func choose(_ choice: PhoneSharing) {
    keeper.choose(choice)
    publish()
  }

  func retryStop(_ id: UUID) {
    guard id == keeper.stopRetryID else { return }
    choose(.decline)
  }

  /// The registered iPhone's answer, from its authenticated status. Each answer is taken once.
  func receive(_ answer: SharingAnswer, respondingTo pollRevision: UUID?) {
    keeper.receive(answer, respondingTo: pollRevision)
    publish()
  }

  func finish() {
    keeper.finish()
    publish()
  }

  private func publish() {
    if value != keeper.value { value = keeper.value }
    if stopRetryID != keeper.stopRetryID { stopRetryID = keeper.stopRetryID }
    let problem: String?
    if keeper.couldResumeAfterQuit || (value == .unreadable && stopRetryID != nil) {
      let issue = keeper.failed ? "MacLounge couldn’t save your choice." : "MacLounge couldn’t confirm this setting."
      let next = keeper.couldResumeAfterQuit
        ? "The earlier setting may return on restart. Choose again before quitting."
        : "Turn sharing on or save the off setting."
      problem = "Requests and updates are paused. \(issue) \(next)"
    } else if keeper.failed && value == .decline && stopRetryID != nil {
      problem = "Requests and updates are off for now. MacLounge couldn’t save this change. Try saving it again."
    } else {
      problem = keeper.failed ? "MacLounge couldn’t save your choice to send requests and updates." : nil
    }
    if self.problem != problem { self.problem = problem }
    receipt = keeper.receipt
  }
}

/// The project folders a confirmed activity line holds now, as a copy the Disk Space window can read off the main
/// thread.
final class HeldProjects: @unchecked Sendable {
  static let shared = HeldProjects()
  private let lock = NSLock()
  private var folders: [String: String] = [:]
  private var held: Set<String> = []

  func set(folders: [String: String], held: Set<String>) {
    lock.lock(); defer { lock.unlock() }
    self.folders = folders
    self.held = held
  }

  func holds(_ project: URL) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return ActivityHold.holds(projectFolder: project.path, folders: folders, held: held)
  }
}

/// Just before the Mac moves anything out of or back into a chosen folder, Orca is asked again whether that folder is
/// still the project the user chose, as its first read named it. Asked off the main thread, so it keeps a copy of the
/// chosen projects; a folder not in it, an Orca that can't be asked or any other answer allows nothing.
final class ActionGate: @unchecked Sendable {
  static let shared = ActionGate()
  private final class Answer: @unchecked Sendable { var allowed = false }
  private let lock = NSLock()
  private var chosen: [String: (entry: ProjectCatalog.Entry, pinned: String)] = [:]
  private var orca: String?

  func set(_ entries: [(ProjectCatalog.Entry, String)], orca: String?) {
    lock.lock(); defer { lock.unlock() }
    // One folder listed for two projects names neither.
    chosen = Dictionary(grouping: entries, by: { URL(fileURLWithPath: $0.0.folder).standardizedFileURL.path })
      .compactMapValues { $0.count == 1 ? (entry: $0[0].0, pinned: $0[0].1) : nil }
    self.orca = orca
  }

  func confirms(_ root: URL) -> Bool {
    lock.lock()
    let found = chosen[root.standardizedFileURL.path]
    let orca = self.orca
    lock.unlock()
    guard let found, let orca else { return false }
    let answer = Answer()
    let done = DispatchSemaphore(value: 0)
    Task.detached(priority: .userInitiated) {
      answer.allowed = await OrcaWorkspaces.confirmsAction(found.entry, pinned: found.pinned,
                                                           runner: SystemReadRunner(orca: orca))
      done.signal()
    }
    return done.wait(timeout: .now() + 45) == .success && answer.allowed
  }
}

/// What MacLounge may read about the user's projects and what it understood from it, chosen on the registered iPhone
/// and kept per registration. Nothing in a project is read before the user chose it there; only commit heads are read
/// then, in the background, and a read started before a change is thrown away.
@MainActor
final class KnowingYou: ObservableObject {
  static let shared = KnowingYou(projects: ProjectReadingStore(folder: KnowingYou.folder),
                                 memory: UserMemoryStore(folder: KnowingYou.folder))
  private static var folder: URL { URL.applicationSupportDirectory.appending(path: "MacLounge") }
  /// Orca's command line, found where Orca installs it.
  private static let orca = ["/Applications/Orca.app/Contents/Resources/bin/orca", "/usr/local/bin/orca"]
    .first { FileManager.default.isExecutableFile(atPath: $0) }

  @Published private(set) var reading: [ReadableProject] = []
  @Published private(set) var projectReadingPaused = false
  @Published private(set) var projectChoiceUnsaved = false
  private var projects: ProjectReadingKeeper
  private var memory: UserMemoryKeeper
  private var catalog: [ProjectCatalog.Entry] = []
  private var folders: [String: String] { Dictionary(uniqueKeysWithValues: catalog.map { ($0.project.id, $0.folder) }) }
  private var registered = false
  private var refreshed: Date?
  /// The read in progress, cancelled when what may be read changes.
  private var collecting: Task<Void, Never>?

  init(projects: ProjectReadingStore, memory: UserMemoryStore) {
    self.projects = ProjectReadingKeeper(store: projects)
    self.memory = UserMemoryKeeper(store: memory)
  }

  var question: ProjectQuestion? { projects.question }
  var projectReceipt: SharingReceipt? { projects.receipt }
  var view: MemoryView? { memory.view(projects: projects) }
  var memoryReceipt: SharingReceipt? { memory.receipt }

  /// The folders of the projects the user chose on the registered iPhone, by project ID: only a list row that is the
  /// repository and remote chosen, once its first read named it in Orca, as for reading it.
  var chosenFolders: ProjectReadingKeeper.CacheFolders { projects.cacheFolders(in: catalog) }

  func use(registration: String?) {
    registered = registration != nil
    catalog = []
    collecting?.cancel()
    projects.use(registration: registration)
    memory.use(registration: registration)
    publish()
    refresh()
  }

  func forget() {
    registered = false
    collecting?.cancel()
    projects.forget()
    memory.forget()
    catalog = []
    publish()
  }

  /// Asks Orca which projects it knows, so the question lists them; then reads what the user allowed.
  func refresh() {
    guard registered else { return }
    refreshed = Date()
    let runner = SystemReadRunner(orca: Self.orca)
    let generation = projects.generation
    Task.detached(priority: .utility) {
      let entries = runner.catalog().map(ProjectCatalog.parse) ?? []
      await MainActor.run {
        guard self.registered, self.projects.accepts(generation) else { return }
        self.catalog = entries
        self.projects.update(catalog: entries)
        self.publish()
        self.collect()
      }
    }
  }

  /// Asks again at most every ten minutes, so a project added in Orca is asked about once.
  func refreshIfStale() {
    if refreshed.map({ Date().timeIntervalSince($0) > 600 }) ?? true { refresh() }
  }

  /// The registered iPhone's answer, from its authenticated status.
  func receive(_ answer: ProjectAnswer) {
    let before = projects.generation
    projects.receive(answer)
    publish()
    if projects.generation != before { collect() }
  }

  func receive(_ answer: MemoryAnswer) {
    memory.receive(answer, at: Date(), projects: projects)
    publish()
    objectWillChange.send()
  }

  func finish() {
    registered = false
    collecting?.cancel()
    projects.finish()
  }

  /// The user turned reading off on this Mac: nothing more is read, and lines from those projects are not used.
  func stopReading() {
    collecting?.cancel()
    _ = projects.choose(reading: [])
    publish()
  }

  /// One decision the user made in MacLounge, which says what kind of requests they decide themselves.
  func record(_ decision: DirectDecision) {
    guard memory.record(decision, at: Date()) else { return }
    let window = ActivityWindow.last14Days(until: Date())
    let target = decision.target
    let summary = DirectSummary(decisions: memory.decisions, activity: [], target: target, window: window)
    guard let line = summary.line(target: target) else { return }
    let evidence = memory.decisions.filter { summary.decisions.contains($0.id) }
      .map { Evidence(id: $0.id, source: .maclounge, at: $0.at, actor: .human) }
    memory.observe(.decisions(target: target), text: line, evidence: evidence, project: nil, at: Date())
    objectWillChange.send()
  }

  /// The lines a decision may use now.
  var usable: [MemoryLine] { memory.usable(projects: projects) }

  /// Whether a project folder holds a build product the user's confirmed activity line keeps.
  func keeps(projectFolder: URL) -> Bool {
    let window = ActivityWindow.last14Days(until: Date())
    let held = Set(reading.map(\.id).filter {
      ActivityHold.evaluate(project: $0, name: $0, usable: usable, window: window).held
    })
    return ActivityHold.holds(projectFolder: projectFolder.path, folders: folders, held: held)
  }

  /// Reads commit heads of the allowed projects, off the main thread, and turns them into lines to ask about.
  private func collect() {
    collecting?.cancel()
    let generation = projects.generation
    // Only a project chosen as this repository and remote; a list that changed since is asked about again first.
    let allowed = catalog.filter { projects.reading.contains($0.project.id) && projects.identity(of: $0.project.id) == $0.identity }
    guard !allowed.isEmpty else { return }
    let names = Dictionary(uniqueKeysWithValues: projects.projects.map { ($0.id, $0.name) })
    collecting = Task.detached(priority: .utility) {
      let now = Date()
      // Each read asks first whether its project may still be read now.
      let gathered = await ActivityCollector.collectRegistered(allowed, until: now,
                                                               runner: SystemReadRunner(orca: Self.orca),
                                                               confirm: { id, key in
        // A choice is for the project Orca named when it was first read; another one is asked about again.
        await MainActor.run {
          guard self.projects.accepts(generation) else { return false }
          let same = self.projects.confirm(project: id, registration: key)
          if !same { self.publish() }
          return same
        }
      }) { id in
        await MainActor.run { self.projects.accepts(generation) && self.projects.reading.contains(id) }
      }
      await MainActor.run {
        guard !Task.isCancelled, self.projects.accepts(generation) else { return }
        for (id, summary) in gathered where self.projects.reading.contains(id) {
          guard let text = summary.line(project: names[id] ?? id) else { continue }
          self.memory.observe(.activity(project: id), text: text, evidence: summary.evidence, project: id,
                              at: now, projects: self.projects)
        }
        self.publish()
        self.objectWillChange.send()
      }
    }
  }

  private func publish() {
    let now = projects.projects.filter { projects.reading.contains($0.id) }
    if reading != now { reading = now }
    if projectReadingPaused != projects.paused { projectReadingPaused = projects.paused }
    if projectChoiceUnsaved != projects.choiceUnsaved { projectChoiceUnsaved = projects.choiceUnsaved }
    // The Disk Space window asks off the main thread, so it gets a copy of what holds now.
    let window = ActivityWindow.last14Days(until: Date())
    let usable = self.usable
    let held = Set(projects.reading.filter {
      ActivityHold.evaluate(project: $0, name: $0, usable: usable, window: window).held
    })
    HeldProjects.shared.set(folders: folders, held: held)
    let chosen = projects.chosenFolders(in: catalog)
    ActionGate.shared.set(catalog.compactMap { entry in
      guard chosen[entry.project.id] == entry.folder, let pinned = projects.registration(of: entry.project.id) else { return nil }
      return (entry, pinned)
    }, orca: Self.orca)
  }
}

@MainActor
final class BridgeClient: ObservableObject {
  /// Created when the Lounge window first opens, so the Mac app never touches Lounge files or the socket before.
  private(set) static var started: BridgeClient?
  static var shared: BridgeClient {
    if let started { return started }
    let client = BridgeClient(home: home)
    started = client
    return client
  }
  static let home = URL.applicationSupportDirectory.appending(path: "Lounge")
  @Published var cards: [LoungeCard] = []
  /// The wording of each approval request shown, by ledger generation and request: a receipt in its undo window offers
  /// it for a change, and only a receipt from the same ledger.
  private var wordings = [String: [String: String]]()
  @Published var state = "sleep"
  /// Lounge tasks for Keep Awake, by event.
  private(set) var tasks = LoungeTasks()
  /// Requests and updates go to the iPhone only after it chose to receive them.
  var shareWithPhone: Bool { PhoneSharingChoice.shared.value.sends }
  /// The rooms the host sent, for the Mac window. The phone gets them through `outbox`, one frame per poll.
  @Published private(set) var rooms: [RoomOutbox.Room] = []
  /// The newest handoff text the user asked for in this run, already on the clipboard.
  @Published private(set) var copiedHandoff: String?
  private var outbox = RoomOutbox()
  /// Handoffs asked for in this run. The host replays old ones at every connection; only these touch the clipboard.
  private var askedHandoffs: Set<String> = []
  /// Handoffs the phone asked for in this run. The text goes to the phone, not to the Mac's clipboard.
  private var phoneHandoffs: Set<String> = []
  /// A run the phone approved, waiting for the phone to confirm it. Sent with every poll until answered.
  @Published private(set) var hostPhoneConfirm: LoungeConfirm?
  private var phoneConfirmDeadline: Date?
  @Published var connected = false
  /// The lounge's account of cleanup proposals (storage_state): the folders it applied and what it can put back.
  var storageState: (([String: Any]) -> Void)?
  /// The host answered one of the Mac's frames with an error or a refusal (its id): nothing it asked was applied.
  var frameRefused: ((String) -> Void)?
  /// Called each time the bridge is connected again, after the queue is written.
  var connectedAgain: (() -> Void)?
  @Published var error = ""
  /// A source the host could not read for a held item, by source and account: what it waits on, in the host's words.
  /// Not a card: there is nothing to approve and nothing failed.
  @Published private(set) var access: [String: String] = [:]
  /// The same notices for the phone, in a stable order, while the user shares the lounge with it.
  /// What the panel and the phone show: one line per distinct notice (two accounts waiting on the same thing read the
  /// same, as the account is never named), in a stable order.
  var accessLines: [String] {
    var seen = Set<String>()
    return access.keys.sorted().compactMap { access[$0] }.filter { seen.insert($0).inserted }
  }
  var phoneAccess: [String]? { access.isEmpty ? nil : accessLines }
  lazy var collector = AXCollector()
  private var socket: NWConnection?
  private var spool = [Data]()
  /// Requests an older host refused, kept until the user sends them again.
  @Published private(set) var refusals = HostRefusals()
  /// The generation of the ledger the host serves, from its hello_ack. Requests that act on the ledger carry it.
  private var generation: String?
  /// The generation the phone confirmation now waiting was asked in.
  private var confirmGeneration: String?
  private var buffer = Data()
  private var pendingPhone: String?
  /// The card each decision frame was sent for, kept across restarts, so a refusal from the ledger reaches that card.
  private var decided: LoungeDecisions
  private var attention = Attention()
  /// What VoiceOver says for each offer the cat raised.
  private var offerTexts: [String: String] = [:]
  /// The last thing the cat asked VoiceOver to say.
  private(set) var lastAnnouncement: String?
  private var cursor = 0
  private let directory: URL
  private var file: URL { directory.appending(path: "spool.ndjson") }
  private var refusedFile: URL { directory.appending(path: "refused.ndjson") }
  var phase: AgentUpdate.Phase? {
    switch state {
    case "wait": return .review
    case "work": return .thinking
    case "bring": return .done
    default: return nil
    }
  }
  // Only an explicitly installed, live Mac adapter can display a shared
  // request. Team decisions never enter the standalone socket or its spool.
  enum TeamInput {
    case choice(LoungeReply)
    case confirmation(String)
    case disconnected
  }

  struct TeamChannel {
    let card: LoungeCard
    let confirmation: LoungeConfirm?
    /// The trusted adapter rechecks the registration and session for every poll.
    let isCurrent: () -> Bool
    let receive: (TeamInput) -> Void
  }

  @Published private(set) var team: TeamChannel?

  func presentTeam(_ channel: TeamChannel?) {
    guard let channel else { team = nil; return }
    let card = channel.card
    guard channel.isCurrent(), card.kind == "team.v1", card.id.hasPrefix("team:"),
      card.generation?.isEmpty == false, !card.digest.isEmpty, card.forPhone() == card,
      channel.confirmation.map({ $0.requestID == card.id }) ?? true
    else {
      team = nil
      channel.receive(.disconnected)
      return
    }
    team = channel
  }

  var phoneCard: LoungeCard? {
    guard let team, team.isCurrent() else { return cards.last?.forPhone() }
    return team.card
  }

  var phoneConfirm: LoungeConfirm? {
    // A standalone confirmation already has a running deadline. Keep both
    // its challenge and its reply on that channel until it settles.
    if let hostPhoneConfirm { return hostPhoneConfirm }
    guard let team, team.isCurrent() else { return nil }
    return team.confirmation
  }

  init(home: URL) {
    directory = home
    try? FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    decided = LoungeDecisions(file: home.appending(path: "decided.json"))
    if let data = try? Data(contentsOf: file) {
      spool = data.split(separator: 10).map { Data($0) + Data([10]) }
    }
    if let data = try? Data(contentsOf: refusedFile) {
      refusals = HostRefusals(frames: data.split(separator: 10).map { Data($0) + Data([10]) }, queued: spool)
    }
    // A spool written before decisions were kept on disk still says which card each frame decides.
    for frame in spool {
      if let found = LoungeDecisions.decision(in: frame) { decided.record(frame: found.frame, card: found.card) }
    }
    watchUser()
    connect()
  }

  private var userTimer: Timer?
  private var acting = false

  /// A locked screen holds the cat and the reading; typing or clicking holds the cat until the user pauses.
  private func watchUser() {
    let center = DistributedNotificationCenter.default()
    for (name, on) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
      center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in
          self?.collector.locked = on
          self?.attend(.locked(on))
        }
      }
    }
    userTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        let idle = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel].map {
          CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.min() ?? .infinity
        let now = idle < 2
        guard now != self.acting else { return }
        self.acting = now
        self.attend(.acting(now))
      }
    }
  }
  /// The cat moves only when the policy says so. Focus holds it still; one summary follows.
  private func attend(_ input: AttentionInput) {
    let decision = Attention.reduce(previous: attention, input: input)
    attention = decision.attention
    if decision.transition { state = attention.shown ?? "sleep" }
    if !decision.announce.isEmpty {
      // An offer alone is read out in full; anything else is counted, offers included.
      let offers = decision.announce.compactMap { offerTexts[$0] }
      let text =
        offers.count == decision.announce.count && offers.count == 1
        ? offers[0] : "Items to review in Lounge: \(decision.announce.count)"
      lastAnnouncement = text
      NSAccessibility.post(
        element: NSApp as Any, notification: .announcementRequested,
        userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
  }

  /// The cat raises a Keep Awake offer the way it raises lounge news: held while the user is busy or the screen is
  /// locked, said once, and never for a task whose offer was answered or that ended.
  func offerKeepAwake(task: String, text: String) {
    let key = KeepAwakeOffer.item(task) + "/offer"
    offerTexts[key] = text
    attend(.state("bring", key: key))
  }

  func withdrawOffer(task: String) {
    attend(.withdraw(KeepAwakeOffer.item(task)))
  }

  /// The tasks whose Keep Awake offer the cat has said and nobody has answered yet.
  var standingOffers: [String] {
    attention.standing(KeepAwakeOffer.item("")).map { String($0.dropFirst(KeepAwakeOffer.item("").count)) }
  }
  private func connect() {
    let connection = NWConnection(
      to: .unix(path: directory.appending(path: "cottaged.sock").path), using: .tcp)
    socket = connection
    connection.stateUpdateHandler = { [weak self, weak connection] status in
      Task { @MainActor in
        guard let self, let connection, connection === self.socket else { return }
        switch status {
        case .ready:
          self.connected = true
          self.send(
            "hello",
            ["app_version": "1", "ax_trusted": AXIsProcessTrusted(), "after_seq": self.cursor],
            queue: false)
          self.spool.forEach { self.write($0) }
          self.read(connection)
          self.connectedAgain?()
        case .failed, .waiting, .cancelled: self.retry()
        default: break
        }
      }
    }
    connection.start(queue: .main)
  }
  private func retry() {
    let replies = cacheReplies
    cacheReplies.removeAll()
    for reply in replies.values { reply(nil) }
    connected = false
    socket?.cancel()
    socket = nil
    buffer.removeAll()
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.connect() }
  }
  private func read(_ conn: NWConnection) {
    conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
      [weak self, weak conn] data, _, end, err in
      Task { @MainActor in
        guard let self, let conn, self.socket === conn else { return }
        if let data {
          self.buffer.append(data)
          while let nl = self.buffer.firstIndex(of: 10) {
            let line = self.buffer.prefix(upTo: nl)
            if let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
              self.consume(json)
            }
            self.buffer.removeSubrange(...nl)
          }
        }
        if err != nil || end || self.buffer.count > 262144 { self.retry() } else { self.read(conn) }
      }
    }
  }
  private func write(_ data: Data) {
    socket?.send(content: data, completion: .contentProcessed { _ in })
  }
  /// Writes the queue and the refused requests. The file a request moves into is written first, so a stop between the
  /// two writes leaves it in both, never in neither, and loading keeps it once.
  private func save(refusing: Bool = false) {
    let files = [(spool, file), (refusals.frames, refusedFile)]
    do {
      for (data, url) in refusing ? files.reversed() : files {
        try Data(data.joined()).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      }
    } catch { self.error = "Could not save the outgoing queue." }
  }

  /// Sends the refused requests again, once the user has updated the host.
  func sendRefusedAgain() {
    let again = refusals.retry()
    spool.append(contentsOf: again)
    save()
    if connected { again.forEach(write) }
  }
  @discardableResult
  /// Sends one frame. A request that acts on the ledger carries `answering`, the generation of what it answers, or the
  /// current one.
  func send(_ type: String, _ body: [String: Any], queue: Bool = true, answering: String? = nil) -> String? {
    guard !type.hasPrefix("team."), !(body["schema"] as? String ?? "").hasPrefix("team.") else { return nil }
    func redact(_ input: Any) -> Any {
      if let text = input as? String { return LoungePrivacy.scrub(text) }
      if let values = input as? [String: Any] { return values.mapValues(redact) }
      if let rows = input as? [Any] { return rows.map(redact) }
      return input
    }
    let random = UUID().uuidString.lowercased()
    let stamp = String(format: "%012llx", UInt64(Date().timeIntervalSince1970 * 1000))
    let id = stamp.prefix(8) + "-" + stamp.suffix(4) + "-7" + random.dropFirst(15)
    let frame: [String: Any] = [
      "v": 1, "id": String(id), "ts": ISO8601DateFormatter().string(from: Date()), "type": type,
      "body": type == "event"
        ? redact(body)
        : body.merging(
          (answering ?? generation).map { HostRefusals.generationBound.contains(type) ? ["generation": $0] : [:] } ?? [:]
        ) { mine, _ in mine },
    ]
    guard var data = try? JSONSerialization.data(withJSONObject: frame), data.count < 120000 else {
      error = "Input is too long."
      return nil
    }
    data.append(10)
    if queue {
      guard spool.count < 1000 else {
        error = "The outgoing queue is full."
        return nil
      }
      spool.append(data)
      save()
    }
    if connected { write(data) }
    return String(id)
  }
  func phone(_ reply: LoungeReply) {
    if reply.id.hasPrefix("team:") {
      guard let team, shareWithPhone, team.isCurrent(), reply.answers(team.card),
        reply.edited == nil, reply.pick == nil,
        ["approve", "reject", "revoke"].contains(reply.choice)
      else { return }
      team.receive(.choice(reply))
      KnowingYou.shared.record(DirectDecision(id: reply.id + ":" + UUID().uuidString, at: Date(), target: "team",
                                              origin: .iphone,
                                              action: reply.choice == "approve" ? .approve
                                                : reply.choice == "reject" ? .reject : .undo,
                                              manual: true))
      return
    }
    // A standalone choice may already be in flight when the display switches.
    // Validate it against the latest standalone revision, never the team card.
    guard let card = cards.last?.forPhone() else { return }
    if reply.fromEarlierApp(card) {
      if error != HostRefusals.earlierPhoneNotice { error = HostRefusals.earlierPhoneNotice }
      return
    }
    guard reply.answers(card), pendingPhone != card.id
    else { return }
    guard card.phoneChoices.contains(reply.choice) else { return }
    if reply.choice == "amend" {
      guard let edited = reply.edited, amend(card, edited, device: "iphone") else { return }
      pendingPhone = card.id
      return
    }
    if reply.choice == "choose" {
      guard let pick = reply.pick, choose(card, pick, device: "iphone") else { return }
      pendingPhone = card.id
      return
    }
    pendingPhone = card.id
    decide(card, reply.choice, device: "iphone")
  }

  /// The user changed the wording of an approved request inside its undo window. The host cancels the scheduled run
  /// at once, so the old wording never goes out, and asks for approval of the new wording if its sources carry it.
  @discardableResult
  func amend(_ card: LoungeCard, _ edited: [String: String], device: String = "mac") -> Bool {
    guard let request = card.request, let wording = card.wording else { return false }
    let args = wording.merging(edited.filter { wording[$0.key] != nil }) { _, new in new }
    guard args != wording, let frame = send(
      "amend", ["request_id": request, "args": args, "device": device], answering: card.generation)
    else { return false }
    decided.record(frame: frame, card: card.id)
    return true
  }

  /// The user picked who a drafted reply goes to. Only the place in the card's list travels; the host reads the
  /// address from the event and asks for approval of that reply separately.
  @discardableResult
  func choose(_ card: LoungeCard, _ pick: Int, device: String = "mac") -> Bool {
    guard let people = card.candidates, people.indices.contains(pick) else { return false }
    guard let frame = send(
      "choose_recipient", ["verdict_id": card.id, "index": pick, "device": device], answering: card.generation)
    else { return false }
    decided.record(frame: frame, card: card.id)
    return true
  }
  func decide(
    _ card: LoungeCard, _ choice: String, device: String = "mac", edited: [String: String]? = nil,
    reason: String = ""
  ) {
    var frame: String?
    defer { if let frame { decided.record(frame: frame, card: card.id) } }
    switch card.kind {
    case "proposal":
      frame = send(
        "proposal_decision", ["proposal_id": card.id, "type": choice, "reason": reason], answering: card.generation)
    case "receipt": frame = send("cancel", ["receipt_id": card.id], answering: card.generation)
    case "approval_request":
      var body: [String: Any] = [
        "request_id": card.id, "digest": card.digest, "device": device, "type": choice,
        "message": reason,
      ]
      if let edited { body["edited_args"] = edited }
      frame = send("approval_decision", body, answering: card.generation)
    default: break
    }
  }
  private var cacheReplies: [String: @Sendable (CacheTeamLink.Reply?) -> Void] = [:]

  func cacheWork(_ action: String, key: CacheTeamLink.Key,
                 reply: @escaping @Sendable (CacheTeamLink.Reply?) -> Void) {
    guard connected, shareWithPhone, let generation,
          let bytes = try? JSONEncoder().encode(key),
          let object = try? JSONSerialization.jsonObject(with: bytes),
          let ref = send("cache_work", ["action": action, "key": object, "generation": generation], queue: false)
    else { reply(nil); return }
    cacheReplies[ref] = reply
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
      self?.cacheReplies.removeValue(forKey: ref)?(nil)
    }
  }

  private func consume(_ f: [String: Any]) {
    guard let kind = f["type"] as? String, let b = f["body"] as? [String: Any] else { return }
    cursor = max(cursor, f["seq"] as? Int ?? 0)
    if kind == "ack", let ref = b["ref"] as? String {
      let stale = refusals.ack(ref, ok: b["ok"] as? Bool, reason: b["reason"] as? String, queue: &spool)
      save(refusing: true)
      if b["ok"] as? Bool == false { frameRefused?(ref) }
      if stale { refusedAsStale(ref) }
      return
    }
    if kind == "hello_ack" {
      let next = b["generation"] as? String
      let earlier = generation
      generation = next
      if let next, let earlier, next != earlier {
        wordings.removeAll()
        generationChanged()
      }
      return
    }
    if kind == "error", b["error"] as? String == "old_generation" {
      if let ref = b["ref"] as? String {
        refusedAsStale(ref)
        frameRefused?(ref)
      }
      return
    }
    if kind == "error" {
      if let ref = b["ref"] as? String { frameRefused?(ref) }
      error = "This request is no longer available. Check its status and expiration."
      // A refused decision replaces its card with a notice on the Mac and the phone. The phone then drops the reply
      // it kept repeating, and nobody waits on a decision the ledger will never take.
      if let ref = b["ref"] as? String, let id = decided.take(ref) {
        cards.removeAll { $0.id == id }
        cards.append(.refused(id: id))
        if pendingPhone == id { pendingPhone = nil }
      }
      return
    }
    if kind == "cat_state" {
      let next = b["state"] as? String ?? "sleep"
      let item = b["key"] as? String ?? b["verdict_id"] as? String ?? "lounge"
      tasks.catState(
        next, event: b["event"] as? String, title: b["title"] as? String,
        estimateMinutes: (b["estimate_minutes"] as? NSNumber)?.doubleValue)
      attend(.state(next, key: "\(item)/\(next)", urgent: b["urgent"] as? Bool ?? false))
      return
    }
    if kind == "cache_work_reply" {
      guard let ref = b["ref"] as? String, let waiting = cacheReplies.removeValue(forKey: ref) else { return }
      guard connected, shareWithPhone, let generation, b["generation"] as? String == generation,
            let data = try? JSONSerialization.data(withJSONObject: b) else { waiting(nil); return }
      waiting(try? JSONDecoder().decode(CacheTeamLink.Reply.self, from: data))
      return
    }
    if kind == "storage_state" {
      storageState?(b)
      return
    }
    if kind == "attention" {
      attend(.focus(b["focused"] as? Bool ?? false))
      return
    }
    if kind == "forgotten" {
      forgot(b)
      return
    }
    if kind == "rooms_reset" {
      // The user forgot something: rooms start over from what the host sends next.
      resetRooms(b["id"] as? String ?? UUID().uuidString)
      return
    }
    if kind.hasPrefix("room_") {
      room(kind, b)
      return
    }
    if kind == "phone_confirm" {
      askPhone(b)
      return
    }
    if kind == "access" {
      // One notice per source and account (the host sends the account only as a hash). "ok": that account's source
      // was read again under a grant, and its notice goes; another account's stays.
      guard let key = (b["key"] ?? b["source"]) as? String else { return }
      access[key] = b["state"] as? String == "ok" ? nil : b["message"] as? String
      return
    }
    let id = (b["request_id"] ?? b["proposal_id"] ?? b["id"] ?? b["verdict_id"]) as? String
    guard let id else { return }
    if kind == "decided" {
      cards.removeAll { $0.id == id }
      decided.forget(card: id)
      // Another card's decision must not release the reply the phone is still waiting on.
      if pendingPhone == id { pendingPhone = nil }
      return
    }
    if kind == "receipt", let rid = b["id"] as? String {
      cards.removeAll { $0.id == rid || $0.id == id }
      let reason = (b["result"] as? [String: Any])?["reason"] as? String
      if var card = LoungeCard.receipt(
        id: rid, state: b["state"] as? String, reason: reason, undoUntil: b["undo_until"] as? String)
      {
        if b["state"] as? String == "pending_undo", let request = b["request_id"] as? String,
          let wording = wordings[(generation ?? "") + "|" + request]
        {
          card.request = request
          card.wording = wording
        }
        card.generation = generation
        cards.append(card)
      }
      return
    }
    guard ["approval_request", "proposal", "card"].contains(kind) else { return }
    var fields = b["preview"] as? [String: String] ?? [:]
    if kind == "approval_request", let preview = b["preview"] as? [String: String] {
      wordings[(generation ?? "") + "|" + id] = preview
    }
    for key in ["one_line", "question", "rationale", "canvas_path", "expires_at"] {
      fields[key] = b[key] as? String
    }
    fields["Evidence"] = (b["evidence"] as? [[String: Any]])?.compactMap { $0["label"] as? String }
      .joined(separator: ", ")
    fields["Draft"] = (b["drafts"] as? [String])?.first
    if let items = b["items"] as? [[String: Any]] {
      // A card gathering several kept questions: each keeps its own question, evidence and draft on the Mac.
      fields.merge(LoungeCard.itemFields(items)) { $1 }
    }
    cards.removeAll { $0.id == id }
    // The host replays its queue on every connection. A card the ledger refused a decision on comes back as the
    // same notice, never with its choices again.
    if decided.isRefused(id) {
      cards.append(.refused(id: id))
      return
    }
    var card = LoungeCard(
      id: id, kind: kind, title: b["title"] as? String ?? b["tool"] as? String ?? kind,
      digest: b["digest"] as? String ?? "", fields: fields, candidates: b["candidates"] as? [String])
    card.generation = generation
    cards.append(card)
  }

  /// The host refused a decision made against an earlier ledger. Nothing ran. The card it named is not marked refused,
  /// since the new ledger may ask again; asking the host who it is now brings its generation, and with it the cards it
  /// still asks about.
  private func refusedAsStale(_ ref: String) {
    error = HostRefusals.staleNotice
    if let id = decided.card(for: ref), pendingPhone == id { pendingPhone = nil }
    decided.drop(ref)
    send("hello", ["app_version": "1", "ax_trusted": AXIsProcessTrusted(), "after_seq": cursor], queue: false)
  }

  /// The host now serves another ledger, moved or restored. Every card from the earlier one leaves the screen and the
  /// phone, an unanswered phone confirmation is dropped, and the host replays what the new ledger still asks, as new
  /// cards. A decision on an earlier card that is already on its way carries the earlier generation and is refused.
  private func generationChanged() {
    let gone = cards.filter { $0.generation != generation }.map(\.id)
    cards.removeAll { $0.generation != generation }
    if let pending = pendingPhone, gone.contains(pending) { pendingPhone = nil }
    hostPhoneConfirm = nil
    phoneConfirmDeadline = nil
    if !gone.isEmpty, error != HostRefusals.staleNotice { error = HostRefusals.replacedNotice }
    // Rooms of the earlier ledger go too. A new run of the outbox makes the phone start over as well, and the host
    // sends this ledger's rooms again from the start.
    resetRooms(generation ?? UUID().uuidString)
    access = [:]
    cursor = 0
    send("hello", ["app_version": "1", "ax_trusted": AXIsProcessTrusted(), "after_seq": 0], queue: false)
  }

  // MARK: Rooms

  /// Drops every room this Mac and the phone hold, with the handoffs asked for and the one last copied. What the user
  /// copied stays on the clipboard. The host then sends the rooms as the ledger has them now.
  private func resetRooms(_ reset: String) {
    outbox = RoomOutbox(reset: reset)
    rooms = outbox.rooms
    phoneHandoffs = []
    askedHandoffs = []
    copiedHandoff = nil
  }

  private func room(_ kind: String, _ b: [String: Any]) {
    guard let roomID = b["room_id"] as? String else { return }
    let name = b["room"] as? String ?? rooms.first { $0.id == roomID }?.name ?? ""
    switch kind {
    case "room_line":
      guard let seq = b["seq"] as? Int else { return }
      let line = RoomLine(
        seq: seq, author: b["author"] as? String ?? "", text: b["text"] as? String ?? "",
        label: b["label"] as? String ?? "")
      outbox.add(roomID: roomID, name: name, line: line)
    case "room_info":
      let parts: [String: Any] = ["goals": b["goals"] ?? [], "tasks": b["tasks"] ?? []]
      guard let data = try? JSONSerialization.data(withJSONObject: parts),
        let info = try? JSONDecoder().decode(RoomInfo.self, from: data)
      else { return }
      outbox.update(roomID: roomID, name: name, info: info)
    case "room_handoff":
      guard let task = b["assignment_id"] as? String, let text = b["text"] as? String else { return }
      if phoneHandoffs.remove(task) != nil {
        outbox.handoff(roomID: roomID, task: task, text: text)
      }
      guard askedHandoffs.remove(task) != nil else { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      copiedHandoff = text
    default:
      return
    }
    rooms = outbox.rooms
  }

  /// The user writes in a room, about the promise they chose and to the apps they named. A resend under the same ID
  /// posts once.
  func write(_ text: String, in roomID: String, to address: RoomAddress, id: String = UUID().uuidString) {
    send(
      "room_post",
      [
        "room_id": roomID, "client_message_id": id, "text": text, "goal": address.goal, "revision": address.revision,
        "mentions": address.mentions, "team": address.team,
      ])
  }

  /// Copies a task's handoff text once the host sends it.
  func copyHandoff(_ task: String) {
    askedHandoffs.insert(task)
    send("room_handoff", ["assignment_id": task])
  }

  func paste(_ answer: String, for task: String) {
    send("room_paste", ["assignment_id": task, "text": answer])
  }

  func stop(_ task: String) {
    send("room_stop", ["assignment_id": task])
  }

  /// The next room frame for a phone that reads rooms, while the user shares the lounge with it.
  func roomFrame() -> RoomFrame? {
    shareWithPhone ? outbox.next() : nil
  }

  /// What the phone sent about rooms. A post it wrote goes to the host once.
  func phone(_ frame: RoomFrame) {
    guard shareWithPhone, let taken = outbox.receive(frame) else { return }
    if taken.kind == .task, let task = taken.taskID {
      // The same three steps as the Mac window, asked from the phone. The host checks each against the task again.
      switch taken.action {
      case .handoff:
        phoneHandoffs.insert(task)
        send("room_handoff", ["assignment_id": task])
      case .paste: if let text = taken.text { paste(text, for: task) }
      case .stop: stop(task)
      case nil: break
      }
      return
    }
    guard let text = taken.text, let roomID = taken.roomID, let address = taken.address, let id = taken.messageID
    else { return }
    write(text, in: roomID, to: address, id: id)
  }

  /// The user forgot events: their cards, a phone confirmation waiting on them and their task names go. Other
  /// events' cards stay, and nothing goes to the phone about them again.
  private func forgot(_ b: [String: Any]) {
    let all = b["all"] as? Bool == true
    let ids = Set(b["ids"] as? [String] ?? [])
    let gone = { (id: String) in all || ids.contains(id) }
    cards.removeAll { gone($0.id) }
    if let pending = pendingPhone, gone(pending) { pendingPhone = nil }
    if let confirm = hostPhoneConfirm, gone(confirm.requestID) {
      hostPhoneConfirm = nil
      phoneConfirmDeadline = nil
    }
    if all {
      tasks = LoungeTasks()
    } else {
      for event in b["events"] as? [String] ?? [] { tasks.catState("sleep", event: event) }
    }
  }

  // MARK: Phone confirmation

  private func askPhone(_ b: [String: Any]) {
    guard let request = b["request_id"] as? String, let receipt = b["receipt_id"] as? String,
      let nonce = b["nonce"] as? String, let deadline = (b["deadline"] as? String).flatMap(Self.date), deadline > Date()
    else { return }  // The host replays old frames at each connection; an expired ask is already settled there.
    let confirm = LoungeConfirm(requestID: request, receiptID: receipt, nonce: nonce)
    guard shareWithPhone else {
      // The phone cannot answer while the lounge is not shared with it: the host holds the run now.
      answerPhone(confirm, ok: false, reason: "not_shared")
      return
    }
    hostPhoneConfirm = confirm
    phoneConfirmDeadline = deadline
    confirmGeneration = generation
  }

  /// What the phone answered with its status.
  func phoneConfirmed(_ nonce: String?) {
    // Outbound priority does not change the owner of an in-flight nonce.
    if let nonce, let team, shareWithPhone, team.isCurrent(), team.confirmation?.nonce == nonce {
      guard hostPhoneConfirm?.nonce != nonce else { return }
      team.receive(.confirmation(nonce))
      return
    }
    guard let confirm = hostPhoneConfirm else { return }
    if let deadline = phoneConfirmDeadline, deadline <= Date() {
      hostPhoneConfirm = nil  // The host has held it already.
      return
    }
    guard nonce == confirm.nonce else { return }
    answerPhone(confirm, ok: true, reason: "")
  }

  /// The phone link dropped while a confirmation waited: the host holds the run instead of waiting out the window.
  func phoneLost() {
    if let channel = team {
      team = nil
      channel.receive(.disconnected)
    }
    guard let confirm = hostPhoneConfirm else { return }
    answerPhone(confirm, ok: false, reason: "disconnected")
  }

  private func answerPhone(_ confirm: LoungeConfirm, ok: Bool, reason: String) {
    hostPhoneConfirm = nil
    phoneConfirmDeadline = nil
    send(
      "phone_confirm", ["receipt_id": confirm.receiptID, "nonce": confirm.nonce, "ok": ok, "reason": reason],
      answering: confirmGeneration)
  }

  private static func date(_ text: String) -> Date? {
    let format = ISO8601DateFormatter()
    format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return format.date(from: text)
  }
}
