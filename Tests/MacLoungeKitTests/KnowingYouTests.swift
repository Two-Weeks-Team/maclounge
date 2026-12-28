import Foundation
import XCTest

@testable import MacLoungeKit

/// The C3b review 6 synthetic tables (lounge/fixtures/knowing-you.json): every name, address and time is made up.
final class KnowingYouTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("KnowingYouTests-\(UUID().uuidString)")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private static let fixture: [String: Any] = {
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "lounge/fixtures/knowing-you.json")
    let data = try! Data(contentsOf: path)
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
  }()

  private func table(_ path: String...) -> [String: Any] {
    path.reduce(Self.fixture) { $0[$1] as! [String: Any] }
  }

  /// The rows of a table as dictionaries keyed by its columns.
  private func rows(_ section: String, _ rows: String, columns: String = "columns") -> [[String: Any]] {
    let t = table(section)
    let names = t[columns] as! [String]
    return (t[rows] as! [[Any]]).map { Dictionary(uniqueKeysWithValues: zip(names, $0)) }
  }

  private let start = ISO8601DateFormatter().date(from: "2030-01-01T00:00:00Z")!
  private var window: ActivityWindow { ActivityWindow(start: start, end: start.addingTimeInterval(1_209_600)) }
  private func at(_ value: Any?) -> Date? { (value as? NSNumber).map { start.addingTimeInterval($0.doubleValue) } }
  private func strings(_ value: Any?) -> [String] { value as? [String] ?? [] }

  /// Counts every read that reached it, per source and project folder.
  private final class Runner: ReadRunner, @unchecked Sendable {
    var calls: [ReadCommand] = []
    func run(_ command: ReadCommand) -> Data? {
      calls.append(command)
      return Data()
    }
  }

  private func folderFor(_ project: String) -> String { "/private/var/empty/knowing/" + project }
  private func bound(_ project: String) -> OrcaWorkspaces.Binding {
    OrcaWorkspaces.Binding(repoId: "repo-" + project, projectId: "proj-" + project)
  }

  // MARK: P01–P19, F1–F7

  /// Nothing is read before the user chose, a project the user did not choose is never read, a choice changed on the
  /// Mac is not undone by a copy of an old iPhone answer, and an answer given to another registration is never taken.
  func testNothingIsReadBeforeTheUserChoosesAndOnlyWhatWasChosenAfter() throws {
    let store = ProjectReadingStore(folder: folder)
    var keeper = ProjectReadingKeeper(store: store)
    var answers: [String: ProjectAnswer] = [:]
    var pendingRead: Int?
    var registration: String?
    var previous: Set<String> = []
    for step in rows("consent", "steps") {
      let id = step["id"] as! String
      let reg = step["registration"] as! String
      let action = step["action"] as! String
      let catalog = strings(step["catalog"]).map { ReadableProject(id: $0, name: $0) }
      var outcome: ProjectReadingKeeper.Outcome?
      var asked = false
      if registration != reg && action != "unregister" {
        keeper.use(registration: reg)
        registration = reg
      }
      switch action {
      case "open", "reopen", "new_project":
        asked = keeper.update(projects: catalog)
      case "restart":
        keeper.finish()
        keeper = ProjectReadingKeeper(store: store)
        keeper.use(registration: reg)
        asked = keeper.update(projects: catalog)
      case "iphone", "iphone_settings":
        asked = keeper.update(projects: catalog)
        let replyID = step["replyId"] as! String
        let answer = try answers[replyID] ?? ProjectAnswer(question: XCTUnwrap(keeper.question?.id, id),
                                                           reading: strings(step["selection"]))
        answers[replyID] = answer
        outcome = keeper.receive(answer)
      case "mac_settings":
        asked = keeper.update(projects: catalog)
        XCTAssertTrue(keeper.choose(reading: strings(step["selection"])), id)
      case let late where late.hasPrefix("late_result_"):
        asked = keeper.update(projects: catalog)
        let started = try XCTUnwrap(pendingRead, id)
        XCTAssertFalse(keeper.accepts(started), "\(id): a read started before the change is thrown away")
      case "unregister":
        keeper.forget()
        registration = nil
      default:
        XCTFail("unknown action \(action)")
      }
      if id == "P06" { pendingRead = keeper.generation }

      // Each project gets one chance to be read from each source.
      let runner = Runner()
      // Every catalog project has a known Orca binding here, so only the choice decides what is read.
      let gate = ReadGate(allowed: Dictionary(uniqueKeysWithValues: keeper.reading.map { ($0, folderFor($0)) }),
                          bindings: Dictionary(uniqueKeysWithValues: keeper.reading.map { ($0, bound($0)) }),
                          runner: runner)
      for project in catalog.map(\.id) {
        _ = gate.run(.orcaWorkspaces(repo: "repo-" + project), for: project)
        _ = gate.run(.gitLog(path: folderFor(project), since: 0, until: 1), for: project)
      }
      let orca = runner.calls.filter { $0.source == .orca }.map { String($0.scope.dropFirst("repo-".count)) }
      let git = runner.calls.filter { $0.source == .git }.map { URL(fileURLWithPath: $0.scope).lastPathComponent }
      XCTAssertEqual(orca, strings(step["expectOrca"]), "\(id) Orca reads")
      XCTAssertEqual(git, strings(step["expectGit"]), "\(id) git reads")
      XCTAssertEqual(asked ? 1 : 0, (step["newQuestions"] as! NSNumber).intValue, "\(id) new questions")

      switch step["expectChoiceResult"] as! String {
      case "saved": XCTAssertEqual(outcome, .saved, id)
      case "stale": XCTAssertEqual(outcome, .stale, id)
      case "wrong registration": XCTAssertEqual(outcome, .wrongRegistration, id)
      case "pending":
        XCTAssertTrue(keeper.reading.isEmpty, id)
        XCTAssertEqual(keeper.question?.asking, catalog.map(\.id), id)
      case "retained": XCTAssertEqual(keeper.reading, previous, id)
      case "C pending": XCTAssertEqual(keeper.question?.asking, ["C"], id)
      case "A inactive", "none", "discard": XCTAssertTrue(keeper.reading.isEmpty, id)
      case "cleared": XCTAssertNil(keeper.question, id)
      case let other: XCTFail("unknown result \(other)")
      }
      previous = keeper.reading
    }
  }

  /// Only the read forms run, only for a chosen project, only in its own folder: code, diffs, messages,
  /// conversations, secrets, extra arguments and other folders are refused before anything runs.
  func testForbiddenReadsAreRefusedBeforeTheyRun() {
    let runner = Runner()
    let gate = ReadGate(allowed: ["A": folderFor("A")], runner: runner)
    let log = ReadCommand.gitLog(path: folderFor("A"), since: 0, until: 1).arguments
    func git(_ a: [String]) -> Result<Data?, ReadGate.Refusal> { gate.run(executable: "/usr/bin/git", arguments: a, for: "A") }
    let refused: [String: Result<Data?, ReadGate.Refusal>] = [
      "F1": gate.run(.gitLog(path: folderFor("B"), since: 0, until: 1), for: "B"),
      "F2 diff": git(["-C", folderFor("A"), "log", "-p"]),
      "F2 show": git(["-C", folderFor("A"), "show", "HEAD"]),
      "F3": git(log.dropLast() + ["--format=%H%x1f%B"]),
      "F4": gate.run(executable: "orca", arguments: ["search", "deadline", "--json"], for: "A"),
      "F5 file": gate.run(executable: "/bin/cat", arguments: [folderFor("A") + "/.env"], for: "A"),
      "F5 blob": git(["-C", folderFor("A"), "show", "HEAD:.env"]),
      "F6 git": git(log + ["--exec=/bin/sh"]),
      "F6 hooks": git(["-c", "core.hooksPath=/tmp/hooks"] + log),
      "F6 orca": gate.run(executable: "orca", arguments: ["worktree", "list", "--repo", "id:repo-A", "--json",
                                                          "--limit", "1"], for: "A"),
      "F6 orca path": gate.run(executable: "orca", arguments: ["worktree", "list", "--repo", folderFor("A"), "--json"],
                               for: "A"),
      "F6 orca name": gate.run(executable: "orca", arguments: ["worktree", "list", "--repo", "name:A", "--json"],
                               for: "A"),
      "F6 orca all": gate.run(executable: "orca", arguments: ["worktree", "list", "--json"], for: "A"),
      "F6 orca unbound": gate.run(.orcaWorkspaces(repo: "repo-A"), for: "A"),
      "F7 up": gate.run(.gitLog(path: folderFor("A") + "/../B", since: 0, until: 1), for: "A"),
      "F7 other": gate.run(.gitLog(path: "/private/var/empty/other", since: 0, until: 1), for: "A"),
    ]
    let guardRows = rows("guard", "rows")
    XCTAssertEqual(guardRows.count, 7)
    XCTAssertTrue(guardRows.allSatisfy { ($0["expectDispatch"] as! Bool) == false })
    for (name, result) in refused {
      if case .success = result { XCTFail("\(name) ran") }
    }
    XCTAssertEqual(refused["F1"], .failure(.projectNotChosen))
    XCTAssertEqual(refused["F7 up"], .failure(.outsideProject))
    XCTAssertEqual(refused["F7 other"], .failure(.outsideProject))
    XCTAssertEqual(refused["F6 orca unbound"], .failure(.notBound))
    XCTAssertTrue(runner.calls.isEmpty, "Nothing reached the runner: \(runner.calls)")
    // The one allowed form still runs.
    if case .failure(let why) = git(log) { XCTFail("the read form was refused: \(why)") }
    XCTAssertEqual(runner.calls.count, 1)
  }

  /// The real git read on a made-up repository: heads only, no message body or file content, and the repository's
  /// index, HEAD and refs are byte for byte and time for time as they were.
  #if os(macOS)
  func testTheGitReadChangesNothingInTheRepository() throws {
    let repo = folder.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    func git(_ args: [String]) throws {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      p.arguments = ["-C", repo.path] + args
      p.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
                       "GIT_AUTHOR_NAME": "Self", "GIT_AUTHOR_EMAIL": "self@example.invalid",
                       "GIT_COMMITTER_NAME": "Self", "GIT_COMMITTER_EMAIL": "self@example.invalid"]
      p.standardOutput = FileHandle.nullDevice
      p.standardError = FileHandle.nullDevice
      try p.run()
      p.waitUntilExit()
      XCTAssertEqual(p.terminationStatus, 0, args.joined(separator: " "))
    }
    try git(["init", "-q", "-b", "main"])
    try Data("FILE-CONTENT".utf8).write(to: repo.appendingPathComponent("notes.txt"))
    try git(["add", "notes.txt"])
    try git(["commit", "-q", "-m", "first", "-m", "SECRET-BODY"])
    try Data("more".utf8).write(to: repo.appendingPathComponent("notes.txt"))
    try git(["commit", "-q", "-a", "-m", "second", "-m", "Co-Authored-By: Claude <noreply@anthropic.com>"])

    func snapshot() throws -> [String: String] {
      let dot = repo.appendingPathComponent(".git")
      var out: [String: String] = [:]
      let walk = FileManager.default.enumerator(at: dot, includingPropertiesForKeys: [.contentModificationDateKey])!
      for case let url as URL in walk {
        guard let mark = url.path.range(of: "/.git/") else { continue }
        let name = "/" + url.path[mark.upperBound...]
        guard name == "/index" || name == "/HEAD" || name == "/packed-refs" || name.hasPrefix("/refs/")
          || name.hasSuffix(".lock") else { continue }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { continue }
        let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        out[name] = RoomSync.sha256(String(decoding: try Data(contentsOf: url), as: UTF8.self))
          + "@\(modified.timeIntervalSince1970)"
      }
      return out
    }
    let before = try snapshot()
    XCTAssertNotNil(before["/index"])
    let gate = ReadGate(allowed: ["A": repo.path], runner: SystemReadRunner())
    let now = Int64(Date().timeIntervalSince1970)
    let result = gate.run(.gitLog(path: repo.path, since: now - 86_400, until: now + 60), for: "A")
    guard case .success(let data?) = result else { return XCTFail("the read failed: \(result)") }
    XCTAssertEqual(try snapshot(), before)
    let printed = String(decoding: data, as: UTF8.self)
    XCTAssertFalse(printed.contains("SECRET-BODY"))
    XCTAssertFalse(printed.contains("FILE-CONTENT"))
    XCTAssertFalse(printed.contains("first"), "no subject either")
    let heads = CommitHead.parse(data)
    XCTAssertEqual(heads.count, 2)
    XCTAssertEqual(heads.map(\.agentMarker), ["claude", nil])
    XCTAssertEqual(Set(heads.map(\.author)), ["self@example.invalid"])
    // The user's address alone does not make the commit theirs: no record says no agent worked then.
    let actors = heads.map { Evidence.commit($0, confirmedAuthors: ["self@example.invalid"], agentAtTime: .unknown).actor }
    XCTAssertEqual(actors, [.agent, .unknown])
  }
  #endif

  /// Stopping on this Mac outranks an iPhone answer still on its way: the stop asks a new question, so the answer to the
  /// old one is stale and reads nothing.
  func testAStopOnThisMacOutranksAnAnswerStillOnItsWay() throws {
    var keeper = ProjectReadingKeeper(store: ProjectReadingStore(folder: folder))
    keeper.use(registration: "R")
    keeper.update(projects: [ReadableProject(id: "A", name: "Atlas"), ReadableProject(id: "B", name: "Birch")])
    let asked = try XCTUnwrap(keeper.question)
    XCTAssertEqual(keeper.receive(ProjectAnswer(question: asked.id, reading: ["A"])), .saved)
    let onItsWay = ProjectAnswer(question: asked.id, reading: ["A", "B"])
    XCTAssertTrue(keeper.choose(reading: []))
    XCTAssertNotEqual(keeper.question?.id, asked.id)
    XCTAssertEqual(keeper.receive(onItsWay), .stale)
    XCTAssertEqual(keeper.reading, [])
    // An answer to the new question is taken as before.
    let next = try XCTUnwrap(keeper.question)
    XCTAssertEqual(keeper.receive(ProjectAnswer(question: next.id, reading: ["B"])), .saved)
    XCTAssertEqual(keeper.reading, ["B"])
  }

  /// Reads go one project at a time, and each asks first whether that project may still be read, so a stop or a
  /// changed choice reaches every read not started yet; a cancelled collection starts no more reads.
  func testAStopReachesTheReadsNotYetStarted() async throws {
    let runner = Runner()
    let allowed = ["A": folderFor("A"), "B": folderFor("B"), "C": folderFor("C")]
    let stopped = Flag()
    let found = await ActivityCollector.collect(allowed: allowed, until: start, runner: runner) { id in
      if id == "B" { stopped.set() }
      return !stopped.value
    }
    XCTAssertEqual(runner.calls.count, 1)
    XCTAssertEqual(found.map(\.0), ["A"])
    let none = Runner()
    let task = Task { await ActivityCollector.collect(allowed: allowed, until: start, runner: none) { _ in true } }
    task.cancel()
    _ = await task.value
    XCTAssertEqual(none.calls.count, 0)
  }

  private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.lock(); on = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return on }
  }

  /// The question lists only git projects Orca knows, by name, each once, with an ID that says nothing of its folder.
  func testTheQuestionListsOnlyGitProjectsByName() {
    let json = #"{"result":{"repos":[{"displayName":"Atlas","kind":"git","path":"/Users/x/a"},"# +
      #"{"displayName":"Atlas again","kind":"git","path":"/Users/x/a/"},{"displayName":"Notes","kind":"folder","path":"/Users/x/n"},"# +
      #"{"displayName":"Rel","kind":"git","path":"relative"},{"displayName":" ","kind":"git","path":"/Users/x/b"}]}}"#
    let entries = ProjectCatalog.parse(Data(json.utf8))
    XCTAssertEqual(entries.map(\.project.name), ["Atlas"])
    XCTAssertEqual(entries.first?.folder, "/Users/x/a")
    XCTAssertEqual(entries.first?.project.id, ReadableProject.id(path: "/Users/x/a"))
    XCTAssertFalse(entries.first?.project.id.contains("Users") ?? true)
    XCTAssertTrue(ProjectCatalog.parse(Data("not json".utf8)).isEmpty)
  }

  // MARK: W01–W12, D01–D05

  private func evidence() -> [String: Evidence] {
    var all: [String: Evidence] = [:]
    for row in rows("activity", "git", columns: "gitColumns") {
      let id = row["id"] as! String
      all[id] = Evidence(id: id, source: .git, at: at(row["at"]),
                         actor: Evidence.actor(author: row["author"] as! String,
                                               agentMarker: row["coauthorMarker"] as? String,
                                               confirmedAuthors: ["self"],
                                               agentAtTime: AgentAtTime(rawValue: row["agentAtCommitInW"] as! String)!))
    }
    for row in rows("activity", "orca", columns: "orcaColumns") {
      let id = row["id"] as! String
      all[id] = Evidence(id: id, source: .orca, at: at(row["at"]))
    }
    return all
  }

  /// Activity is said without asking who did it; people, agents and not known are counted from commits only, and a
  /// commit is a person's only with the user's address, no agent marker and an idle workspace at the time.
  func testActivityIsSaidWithoutClaimingWhoDidIt() {
    let all = evidence()
    for row in rows("activity", "windows", columns: "windowColumns") {
      let id = row["id"] as! String
      let summary = ActivitySummary(strings(row["refs"]).map { all[$0]! }, window: window)
      XCTAssertEqual(summary.recent, row["expectRecent"] as? Bool, "\(id) recent")
      let counts = (row["expectGitCountsHumanAgentUnknown"] as! [NSNumber]).map(\.intValue)
      XCTAssertEqual([summary.people, summary.agents, summary.unknown], counts, "\(id) counts")
      XCTAssertEqual(summary.evidence.map(\.id), strings(row["expectRefsInSourceOrder"]), "\(id) order")
      XCTAssertEqual(summary.line(project: "A") != nil, summary.recent == true, id)
    }
    XCTAssertEqual(ActivitySummary([all["g5"]!], window: window).line(project: "A"),
                   "There was activity in A in the last 14 days (people 0, agents 0, unknown 1).")
  }

  /// The user's own decisions in MacLounge come first and are the only thing counted as deciding; git and Orca only
  /// stand beside them.
  func testOnlyTheUsersOwnDecisionsSayTheyDecided() {
    let all = evidence()
    let receipts = rows("direct", "receipts").map {
      DirectDecision(id: $0["id"] as! String, at: at($0["at"])!, target: $0["target"] as! String,
                     origin: DirectDecision.Origin(rawValue: $0["origin"] as! String)!,
                     action: DirectDecision.Action(rawValue: $0["action"] as! String)!, manual: $0["manual"] as! Bool)
    }
    for row in rows("direct", "cases", columns: "caseColumns") {
      let id = row["id"] as! String
      let refs = strings(row["inputRefs"])
      let summary = DirectSummary(decisions: refs.compactMap { r in receipts.first { $0.id == r } },
                                  activity: refs.compactMap { all[$0] }, target: row["target"] as! String,
                                  window: window)
      XCTAssertEqual(summary.decisions, strings(row["expectDirectRefs"]), "\(id) decisions")
      XCTAssertEqual([summary.approved, summary.rejected, summary.undone, summary.corrected],
                     (row["expectApproveRejectUndoCorrect"] as! [NSNumber]).map(\.intValue), "\(id) counts")
      XCTAssertEqual(summary.evidence, strings(row["expectEvidenceOrder"]), "\(id) order")
      XCTAssertEqual(summary.line(target: "schedule.md") == nil, summary.decisions.isEmpty, id)
    }
  }

  // MARK: M01–M19, K1–K3, queue

  private func key(_ name: String) -> MemoryKey {
    let pair = table("memory", "keys")[name] as! [String]
    return MemoryKey(kind: pair[0], target: pair[1])
  }

  /// A correction keeps the user's sentence and the original evidence; a deleted line stays deleted through new
  /// evidence, restarts and late answers until the user asks for it again, and then comes back once; a line for a
  /// project that may not be read is kept but never used.
  func testLinesKeepWhatTheUserSaid() throws {
    let t = table("memory")
    let names = t["columns"] as! [String]
    let corrected = t["correctedText"] as! String
    let unchanged = Set(strings(t["expectCorrectedTextUnchangedAt"]))
    let unused = Set(strings(t["expectNoDecisionUseAt"]))
    let all = evidence()
    for trace in t["traces"] as! [[[Any]]] {
      try? FileManager.default.removeItem(at: folder)
      let store = UserMemoryStore(folder: folder)
      var keeper = UserMemoryKeeper(store: store)
      keeper.use(registration: "P")
      var reading: Set<String> = ["A"]
      var seen: [String: (UUID, Int)] = [:]
      for values in trace {
        let step = Dictionary(uniqueKeysWithValues: zip(names, values))
        let id = step["id"] as! String
        let k = key(step["key"] as! String)
        let refs = strings(step["inputRefs"]).map { all[$0]! }
        let action = step["action"] as! String
        var proposals = 0
        func answer(_ a: MemoryAnswer.Action, text: String? = nil) throws {
          let line = try XCTUnwrap(keeper.lines.first { $0.key == k }, id)
          XCTAssertEqual(keeper.receive(MemoryAnswer(line: line.id, revision: line.revision, action: a, text: text),
                                        at: start), .saved, id)
        }
        func observe() {
          guard reading.contains(k.target) else { return }
          proposals = keeper.observe(k, text: "There was activity in A.", evidence: refs, project: k.target, at: start)
        }
        switch action {
        case "observe": observe()
        case "restart_observe":
          keeper = UserMemoryKeeper(store: store)
          keeper.use(registration: "P")
          observe()
        case "off_on_observe":
          reading = []
          reading = ["A"]
          observe()
        case "confirm": try answer(.confirm)
        case "correct": try answer(.correct, text: corrected)
        case "delete", "delete_while_off": try answer(.delete)
        case "allow_again": try answer(.suggestAgain)
        case "revoke": reading = []
        case let late where late.hasPrefix("late_confirm_"):
          let (line, revision) = try XCTUnwrap(seen[String(late.dropFirst("late_confirm_".count))], id)
          XCTAssertEqual(keeper.receive(MemoryAnswer(line: line, revision: revision, action: .confirm), at: start),
                         .ignored, id)
        default: XCTFail("unknown action \(action)")
        }
        let line = try XCTUnwrap(keeper.lines.first { $0.key == k }, id)
        seen[id] = (line.id, line.revision)
        XCTAssertEqual(line.state.rawValue, step["expectState"] as! String, "\(id) state")
        XCTAssertEqual(proposals, (step["expectNewProposals"] as! NSNumber).intValue, "\(id) proposals")
        XCTAssertEqual(line.suggestAgain, step["expectSuggestAgain"] as! Bool, "\(id) suggest again")
        XCTAssertEqual(line.evidence.map(\.id), strings(step["expectAnchorRefs"]), "\(id) evidence")
        if unchanged.contains(id) { XCTAssertEqual(line.shown, corrected, id) }
        if unused.contains(id) { XCTAssertTrue(keeper.usable(reading: reading).isEmpty, id) }
        // A deleted line is shown to nobody for a decision, and its mark stays.
        if line.state == .deleted { XCTAssertEqual(keeper.view?.deleted.map(\.id), [line.id], id) }
      }
    }
  }

  /// An answer to an earlier card of a line, arriving after the line was offered again, changes nothing.
  func testAnAnswerToAnEarlierCardDoesNotDecideTheNewOne() throws {
    var keeper = UserMemoryKeeper(store: UserMemoryStore(folder: folder))
    keeper.use(registration: "P")
    keeper.observe(.activity(project: "A"), text: "x", evidence: [evidence()["g2"]!], project: "A", at: start)
    let first = try XCTUnwrap(keeper.card)
    keeper.receive(MemoryAnswer(line: first.id, revision: first.revision, action: .delete), at: start)
    let deleted = try XCTUnwrap(keeper.lines.first)
    keeper.receive(MemoryAnswer(line: deleted.id, revision: deleted.revision, action: .suggestAgain), at: start)
    XCTAssertEqual(keeper.observe(.activity(project: "A"), text: "x", evidence: [evidence()["g5"]!], project: "A",
                                  at: start), 1)
    // A confirmation the user sent for the first card, before deleting it, arrives only now.
    XCTAssertEqual(keeper.receive(MemoryAnswer(line: first.id, revision: first.revision, action: .confirm), at: start),
                   .ignored)
    XCTAssertEqual(keeper.lines.first?.state, .proposed)
  }

  /// Only the same kind and target is held back by a deletion.
  func testADeletionHoldsBackOnlyTheSameKindAndTarget() throws {
    for row in rows("memory", "keyChecks", columns: "keyColumns") {
      try? FileManager.default.removeItem(at: folder)
      var keeper = UserMemoryKeeper(store: UserMemoryStore(folder: folder))
      keeper.use(registration: "P")
      let existing = key(row["existingDeletedKey"] as! String)
      keeper.observe(existing, text: "x", evidence: [evidence()["g2"]!], project: "A", at: start)
      let line = try XCTUnwrap(keeper.lines.first)
      keeper.receive(MemoryAnswer(line: line.id, revision: line.revision, action: .delete), at: start)
      let made = keeper.observe(key(row["incomingKey"] as! String), text: "y", evidence: [evidence()["g3"]!],
                                project: "A", at: start)
      XCTAssertEqual(made == 0, row["expectBlockedByDeletionOnly"] as! Bool, row["id"] as! String)
    }
  }

  /// One card at a time, the next after the first answer, nothing accepted on its own.
  func testOneLineIsAskedAtATime() throws {
    let queue = table("memory", "queue")
    var keeper = UserMemoryKeeper(store: UserMemoryStore(folder: folder))
    keeper.use(registration: "P")
    for name in strings(queue["ready"]) {
      keeper.observe(key(name), text: name, evidence: [evidence()["g2"]!], project: key(name).target, at: start)
    }
    XCTAssertEqual(keeper.view?.card?.text, "a")
    XCTAssertEqual([keeper.view?.card].compactMap { $0 }.count, (queue["simultaneousCards"] as! NSNumber).intValue)
    let first = try XCTUnwrap(keeper.card)
    keeper.receive(MemoryAnswer(line: first.id, revision: first.revision, action: .confirm), at: start)
    XCTAssertEqual(keeper.view?.card?.text, "b")
    XCTAssertEqual(keeper.lines.filter { $0.state == .confirmed }.count, 1, "the second is not accepted on its own")
    XCTAssertEqual((queue["autoAccept"] as! NSNumber).intValue, 0)
  }

  func testDeletionErasesContentFromStorageAndNextPoll() throws {
    let store = UserMemoryStore(folder: folder)
    var keeper = UserMemoryKeeper(store: store)
    keeper.use(registration: "P")
    let key = MemoryKey.activity(project: "A")
    let ref = Evidence(id: "TEST-REF-74", source: .git, at: start, actor: .agent)
    keeper.observe(key, text: "TEST-ORIG-41", evidence: [ref], project: "A", at: start)
    let id = try XCTUnwrap(keeper.card).id
    let edit = MemoryAnswer(line: id, revision: 1, action: .correct, text: "TEST-EDIT-52")
    XCTAssertEqual(keeper.receive(edit, at: start), .saved)
    let file = folder.appendingPathComponent(UserMemoryStore.fileName)
    let before = try Data(contentsOf: file)
    let delete = MemoryAnswer(line: id, revision: 2, action: .delete)
    XCTAssertEqual(keeper.receive(delete, at: start), .saved)
    let after = try Data(contentsOf: file)
    keeper = UserMemoryKeeper(store: store)
    keeper.use(registration: "P")
    let metrics = Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil)
    let poll = MacPoll(metrics: metrics, receipt: nil, memory: keeper.view).fittingRoom()
    let payload = try JSONEncoder().encode(poll)
    for marker in ["TEST-ORIG-41", "TEST-EDIT-52", "TEST-REF-74"] {
      XCTAssertNotNil(before.range(of: Data(marker.utf8)))
      XCTAssertNil(after.range(of: Data(marker.utf8)), "stored: \(marker)")
      XCTAssertNil(payload.range(of: Data(marker.utf8)), "poll: \(marker)")
    }
    XCTAssertEqual(poll.memory?.deleted.map(\.id), [id])
    XCTAssertEqual(keeper.receive(delete, at: start), .stale)
    XCTAssertEqual(keeper.receive(MemoryAnswer(line: id, revision: 2, action: .suggestAgain), at: start), .ignored)
    XCTAssertTrue(keeper.usable(reading: ["A"]).isEmpty)
    XCTAssertEqual(keeper.observe(key, text: "new", evidence: [ref], project: "A", at: start), 0)
    XCTAssertEqual(keeper.receive(MemoryAnswer(line: id, revision: 3, action: .suggestAgain), at: start), .saved)
    XCTAssertEqual(keeper.observe(key, text: "new", evidence: [ref], project: "A", at: start), 1)
    XCTAssertEqual(keeper.card?.text, "new")
    XCTAssertEqual(keeper.observe(key, text: "again", evidence: [ref], project: "A", at: start), 0)
  }

  func testLegacyDeletionDropsOnlyDeletedContent() throws {
    let store = UserMemoryStore(folder: folder)
    let ref = Evidence(id: "old-ref", source: .git, at: start)
    let old = MemoryLine(id: UUID(), key: .activity(project: "A"), project: "A", text: "old-original",
                         evidence: [ref], state: .deleted, corrected: "old-edit", decidedAt: start,
                         suggestAgain: true, revision: 4)
    let kept = MemoryLine(id: UUID(), key: .activity(project: "B"), project: "B", text: "other",
                          evidence: [ref], state: .corrected, corrected: "keep me", decidedAt: start,
                          suggestAgain: false, revision: 2)
    let prior = MemoryAnswer(line: old.id, revision: 3, action: .suggestAgain)
    try store.save(.init(registration: "P", lines: [old, kept], taken: [prior.id], decisions: []))
    let file = folder.appendingPathComponent(UserMemoryStore.fileName)
    let before = try Data(contentsOf: file)
    var keeper = UserMemoryKeeper(store: store)
    keeper.use(registration: "Q")
    XCTAssertEqual(try Data(contentsOf: file), before)
    keeper.use(registration: "P")
    var mark = old
    mark.text = ""
    mark.corrected = nil
    mark.evidence = []
    XCTAssertEqual(keeper.lines, [mark, kept])
    XCTAssertEqual(MemoryEntry(old), MemoryEntry(mark))
    XCTAssertEqual(keeper.view?.deleted, [MemoryEntry(mark)])
    XCTAssertEqual(keeper.view?.kept, [MemoryEntry(kept)])
    XCTAssertEqual(keeper.receive(prior, at: start), .stale)
    let after = try Data(contentsOf: file)
    for marker in ["old-original", "old-edit"] {
      XCTAssertNotNil(before.range(of: Data(marker.utf8)))
      XCTAssertNil(after.range(of: Data(marker.utf8)))
    }
  }

  func testFailedDeletionDoesNotConsumeTheAnswer() throws {
    let store = UserMemoryStore(folder: folder)
    var keeper = UserMemoryKeeper(store: store)
    keeper.use(registration: "P")
    let ref = Evidence(id: "ref", source: .git, at: start)
    keeper.observe(.activity(project: "A"), text: "keep", evidence: [ref], project: "A", at: start)
    let original = try XCTUnwrap(keeper.card)
    let answer = MemoryAnswer(line: original.id, revision: 1, action: .delete)
    let file = folder.appendingPathComponent(UserMemoryStore.fileName)
    let backup = folder.appendingPathComponent("saved")
    try FileManager.default.moveItem(at: file, to: backup)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    XCTAssertEqual(keeper.receive(answer, at: start), .notSaved)
    XCTAssertEqual(keeper.receipt, SharingReceipt(id: answer.id, saved: false))
    XCTAssertEqual(keeper.card, original)
    var unavailable = UserMemoryKeeper(store: store)
    unavailable.use(registration: "P")
    XCTAssertTrue(unavailable.failed)
    XCTAssertNil(unavailable.view)
    XCTAssertEqual(unavailable.receive(answer, at: start), .notSaved)
    XCTAssertEqual(unavailable.receipt, SharingReceipt(id: answer.id, saved: false))
    try FileManager.default.removeItem(at: file)
    try FileManager.default.moveItem(at: backup, to: file)
    XCTAssertEqual(keeper.receive(answer, at: start), .saved)
    XCTAssertNil(keeper.card)
  }

  /// Lines and their deletions come back after a restart, belong to their registration only, and are owner-only.
  func testLinesStayOnThisMacForTheirRegistration() throws {
    var keeper = UserMemoryKeeper(store: UserMemoryStore(folder: folder))
    keeper.use(registration: "P")
    keeper.observe(.activity(project: "A"), text: "x", evidence: [evidence()["g2"]!], project: "A", at: start)
    let line = try XCTUnwrap(keeper.card)
    keeper.receive(MemoryAnswer(line: line.id, revision: line.revision, action: .delete), at: start)
    var again = UserMemoryKeeper(store: UserMemoryStore(folder: folder))
    again.use(registration: "P")
    XCTAssertEqual(again.lines.first?.state, .deleted)
    again.use(registration: "Q")
    XCTAssertTrue(again.lines.isEmpty)
    let mode = try FileManager.default.attributesOfItem(
      atPath: folder.appendingPathComponent(UserMemoryStore.fileName).path)[.posixPermissions] as? NSNumber
    XCTAssertEqual(mode?.intValue, 0o600)
  }

  // MARK: C01–C09 and the hand-off

  private func keeper(line: String?, state: String) throws -> UserMemoryKeeper {
    try? FileManager.default.removeItem(at: folder)
    var keeper = UserMemoryKeeper(store: UserMemoryStore(folder: folder))
    keeper.use(registration: "P")
    guard let line else { return keeper }
    let window = rows("activity", "windows", columns: "windowColumns").first { $0["id"] as? String == line }!
    let all = evidence()
    let summary = ActivitySummary(strings(window["refs"]).map { all[$0]! }, window: self.window)
    keeper.observe(.activity(project: "A"), text: summary.line(project: "A")!, evidence: summary.evidence,
                   project: "A", at: start)
    let made = try XCTUnwrap(keeper.card)
    switch state {
    case "confirmed": keeper.receive(MemoryAnswer(line: made.id, revision: made.revision, action: .confirm), at: start)
    case "deleted": keeper.receive(MemoryAnswer(line: made.id, revision: made.revision, action: .delete), at: start)
    default: break
    }
    return keeper
  }

  /// A confirmed activity line keeps the project's build products out of the candidates and says why; without one
  /// the screen says there is no evidence; the line never approves or runs anything.
  func testAConfirmedActivityLineKeepsBuildProductsOutOfTheCandidates() throws {
    for row in rows("cleanup", "rows") {
      let id = row["id"] as! String
      var keeper = try keeper(line: row["line"] as? String, state: row["state"] as! String)
      if !(row["registrationMatches"] as! Bool) { keeper.use(registration: "Q") }
      let reading: Set<String> = row["readConsent"] as! Bool ? ["A"] : []
      let hold = ActivityHold.evaluate(project: "A", name: "A", usable: keeper.usable(reading: reading), window: window)
      let candidate = row["otherwiseEligible"] as! Bool && !hold.held
      XCTAssertEqual(candidate, row["expectCandidate"] as! Bool, "\(id) candidate")
      XCTAssertEqual(hold.held, row["expectActivityHold"] as! Bool, "\(id) hold")
      XCTAssertEqual(!hold.evidence.isEmpty, row["expectUsableEvidence"] as! Bool, "\(id) evidence")
      XCTAssertTrue(hold.held ? hold.reason.hasPrefix("Kept: you confirmed recent activity in A")
                              : hold.reason == "No confirmed recent activity in A.", id)
    }
    // A line confirmed on evidence that has left the window holds nothing any more.
    let old = try keeper(line: "W05", state: "confirmed")
    let later = ActivityWindow(start: window.end, end: window.end.addingTimeInterval(1_209_600))
    XCTAssertFalse(ActivityHold.evaluate(project: "A", name: "A", usable: old.usable(reading: ["A"]), window: later).held)
    // C01 then C04: the same confirmed line stops holding the moment reading A is turned off.
    let kept = try keeper(line: "W05", state: "confirmed")
    XCTAssertTrue(ActivityHold.evaluate(project: "A", name: "A", usable: kept.usable(reading: ["A"]), window: window).held)
    XCTAssertFalse(ActivityHold.evaluate(project: "A", name: "A", usable: kept.usable(reading: []), window: window).held)
    XCTAssertTrue(ActivityHold.holds(projectFolder: "/p/A/App", folders: ["A": "/p/A"], held: ["A"]))
    XCTAssertFalse(ActivityHold.holds(projectFolder: "/p/AB", folders: ["A": "/p/A"], held: ["A"]))
  }

  /// An agent gets only the confirmed lines for its job's targets, as text with counts, never the evidence.
  func testAnAgentGetsOnlyConfirmedLinesForItsJob() throws {
    let kept = try keeper(line: "W05", state: "confirmed")
    let lines = MemoryHandoff.lines(kept.usable(reading: ["A"]), targets: ["A"])
    XCTAssertEqual(lines.map(\.text), ["There was activity in A in the last 14 days (people 0, agents 3, unknown 0)."])
    XCTAssertTrue(MemoryHandoff.lines(kept.usable(reading: []), targets: ["A"]).isEmpty)
    XCTAssertTrue(MemoryHandoff.lines(kept.usable(reading: ["A"]), targets: ["B"]).isEmpty)
    let json = try XCTUnwrap(String(data: MemoryHandoff.json(lines), encoding: .utf8))
    XCTAssertTrue(json.contains("\"evidence_count\":3"), json)
    XCTAssertFalse(json.contains("g2"), "no evidence IDs leave: \(json)")
  }
}
