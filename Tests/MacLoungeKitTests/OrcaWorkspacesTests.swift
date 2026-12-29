import Foundation
import XCTest

@testable import MacLoungeKit

/// The Orca workspace list read against made-up answers only (lounge/fixtures/orca-workspaces-missing.json): the
/// shape follows the fields an installed Orca printed, every ID and value here is invented.
final class OrcaWorkspacesTests: XCTestCase {
  private final class Answering: ReadRunner, @unchecked Sendable {
    var calls: [ReadCommand] = []
    var answer: Data?
    init(_ answer: Data?) { self.answer = answer }
    func run(_ command: ReadCommand) -> Data? {
      calls.append(command)
      return command.source == .orca ? answer : Data()
    }
  }

  private let binding = OrcaWorkspaces.Binding(repoId: "repo-a", projectId: "proj-a")
  private let folder = "/private/var/empty/orca-workspaces/A"
  /// Words that must never be kept from an answer: everything outside the IDs the scope check needs.
  private let outside = ["SYNTH-COMMENT", "SYNTH-PATH", "SYNTH-NAME", "SYNTH-BRANCH", "SYNTH-TITLE", "SYNTH-URL",
                         "SYNTH-HEAD"]

  private func row(_ n: Int) -> [String: Any] {
    ["id": "wt-\(n)", "projectId": "proj-a", "repoId": "repo-a", "projectHostSetupId": "setup-1", "hostId": "host-1",
     "instanceId": "inst-\(n)",
     "identity": ["key": "key-\(n)", "executionHostId": "host-1", "instanceId": "inst-\(n)"],
     "createdAt": 1_700_000_000_000, "lastActivityAt": 1_700_000_100_000, "workspaceStatus": "active",
     "linkedPR": NSNull(),
     "linkedItems": [["number": 7, "provider": "github", "type": "issue", "title": "SYNTH-TITLE", "url": "SYNTH-URL"]],
     "comment": "SYNTH-COMMENT", "git": ["head": "SYNTH-HEAD"], "path": "/SYNTH-PATH/\(n)",
     "displayName": "SYNTH-NAME", "branch": "SYNTH-BRANCH"]
  }

  private func answer(rows: [[String: Any]]? = nil, truncated: Any = false, total: Any? = nil,
                      hosts: [String]? = ["host-1"], ok: Bool = true) -> [String: Any] {
    let rows = rows ?? [row(1), row(2)]
    var result: [String: Any] = ["worktrees": rows, "truncated": truncated, "totalCount": total ?? rows.count]
    if let hosts { result["hostScope"] = ["hostIds": hosts] }
    return ["ok": ok, "result": result]
  }

  private func data(_ value: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: value) }

  /// Sets a dotted path in the first row; "missing" removes it, "null" makes it null, "mismatch" changes it.
  private func override(_ value: inout [String: Any], _ path: String, _ how: String) {
    var result = value["result"] as! [String: Any]
    if path == "truncated" {
      result["truncated"] = how == "true"
      value["result"] = result
      return
    }
    var rows = result["worktrees"] as! [[String: Any]]
    var first = rows[0]
    let keys = path.split(separator: ".").map(String.init)
    func change(_ object: inout [String: Any], _ key: String) {
      switch how {
      case "missing": object.removeValue(forKey: key)
      case "null": object[key] = NSNull()
      default: object[key] = "other-\(key)"
      }
    }
    if keys.count == 2 {
      var inner = first[keys[0]] as! [String: Any]
      change(&inner, keys[1])
      first[keys[0]] = inner
    } else {
      change(&first, keys[0])
    }
    rows[0] = first
    result["worktrees"] = rows
    value["result"] = result
  }

  private static let table: [[Any]] = {
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "lounge/fixtures/orca-workspaces-missing.json")
    let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
    XCTAssertEqual(json["syntheticOnly"] as? Bool, true)
    XCTAssertEqual(json["columns"] as? [String],
                   ["case", "conditionOverride", "scopeHandling", "activityInPastWindow", "agentIdleAtCommit"])
    return json["cases"] as! [[Any]]
  }()

  /// Every case of the table: an unbound project is not asked at all; a missing or foreign link throws the whole
  /// answer away; time and state never decide anything; a truncated list is partial. Activity in the window and an
  /// idle agent stay unknown in every case, and nothing outside the IDs is kept.
  func testEveryAnswerCaseIsHandledWithoutGuessingTime() throws {
    XCTAssertEqual(Self.table.count, 9)
    for c in Self.table {
      let name = c[0] as! String
      let overrides = c[1] as! [String: String]
      var value = answer()
      for (path, how) in overrides where path != "binding" { override(&value, path, how) }
      let runner = Answering(data(value))
      let bindings = overrides["binding"] == "missing" ? [:] : ["A": binding]
      let gate = ReadGate(allowed: ["A": folder], bindings: bindings, runner: runner)
      let reading = OrcaWorkspaces.read(project: "A", gate: gate)
      XCTAssertEqual(reading.handling.rawValue, c[2] as? String, name)
      XCTAssertEqual(runner.calls.count, reading.handling == .block ? 0 : 1, name)
      if reading.handling != .block {
        XCTAssertEqual(runner.calls.first?.arguments, ["worktree", "list", "--repo", "id:repo-a", "--json"], name)
      }
      XCTAssertEqual(c[3] as? String, "unknown", name)
      XCTAssertEqual(c[4] as? String, "unknown", name)
      XCTAssertNil(reading.activityInPastWindow, name)
      XCTAssertEqual(reading.agentAtCommit, .unknown, name)
      XCTAssertTrue(reading.evidence.allSatisfy { $0.at == nil && $0.source == .orca }, name)
      switch reading.handling {
      case .block, .discard: XCTAssertTrue(reading.evidence.isEmpty, name)
      case .retainScope, .partial: XCTAssertEqual(reading.workspaces.map(\.id), ["wt-1", "wt-2"], name)
      }
      let kept = String(describing: reading)
      for word in outside { XCTAssertFalse(kept.contains(word), "\(name) kept \(word)") }
    }
  }

  /// More answers that must not be trusted: a failed or unreadable answer, a row of another host or an instance not
  /// bound, a row that is not an object, and a list that may be missing rows.
  func testUntrustedAnswersAreThrownAwayOrPartial() {
    func handling(_ data: Data?, _ binding: OrcaWorkspaces.Binding? = nil) -> OrcaWorkspaces.Handling {
      OrcaWorkspaces.interpret(data, binding: binding ?? self.binding).handling
    }
    XCTAssertEqual(handling(nil), .discard)
    XCTAssertEqual(handling(Data("not json".utf8)), .discard)
    XCTAssertEqual(handling(data(answer(ok: false))), .discard)
    var otherHost = row(2)
    otherHost["hostId"] = "host-9"
    XCTAssertEqual(handling(data(answer(rows: [row(1), otherHost]))), .discard)
    var split = row(1)
    split["identity"] = ["key": "key-1", "instanceId": "inst-other"]
    XCTAssertEqual(handling(data(answer(rows: [split]))), .discard)
    let only = OrcaWorkspaces.Binding(repoId: "repo-a", projectId: "proj-a", instanceIds: ["inst-1"])
    XCTAssertEqual(handling(data(answer(rows: [row(1), row(2)])), only), .discard)
    XCTAssertEqual(handling(data(answer(rows: [row(1)])), only), .retainScope)
    var mixed = answer()
    var result = mixed["result"] as! [String: Any]
    result["worktrees"] = [row(1), "wt-2"]
    mixed["result"] = result
    XCTAssertEqual(handling(data(mixed)), .discard)
    XCTAssertEqual(handling(data(answer(total: 5))), .partial)
    XCTAssertEqual(handling(data(answer(hosts: nil))), .partial)
    var noFlag = answer()
    var r2 = noFlag["result"] as! [String: Any]
    r2.removeValue(forKey: "truncated")
    noFlag["result"] = r2
    XCTAssertEqual(handling(data(noFlag)), .partial)
    // An empty but complete list is in scope; it still says nothing about past activity.
    let empty = OrcaWorkspaces.interpret(data(answer(rows: [])), binding: binding)
    XCTAssertEqual(empty.handling, .retainScope)
    XCTAssertNil(empty.activityInPastWindow)
  }

  /// The selector is always the bound repository's ID; a path, a name, another form or an ID with other characters
  /// is refused before it runs.
  func testTheOnlyOrcaFormIsTheBoundRepositoryID() {
    XCTAssertEqual(ReadCommand.parse(executable: "orca", arguments: ["worktree", "list", "--repo", "id:repo-a", "--json"]),
                   .orcaWorkspaces(repo: "repo-a"))
    for selector in ["repo-a", "id:", "id:repo a", "id:../a", "path:/a", "id:a;b", "id:" + String(repeating: "a", count: 129)] {
      XCTAssertNil(ReadCommand.parse(executable: "orca", arguments: ["worktree", "list", "--repo", selector, "--json"]),
                   selector)
    }
    let runner = Answering(Data())
    let gate = ReadGate(allowed: ["A": folder], bindings: ["A": binding], runner: runner)
    XCTAssertEqual(gate.run(.orcaWorkspaces(repo: "repo-b"), for: "A"), .failure(.outsideProject))
    XCTAssertEqual(gate.run(.orcaWorkspaces(repo: "repo-a"), for: "B"), .failure(.projectNotChosen))
    let unchosen = ReadGate(allowed: [:], bindings: ["A": binding], runner: runner)
    XCTAssertEqual(OrcaWorkspaces.read(project: "A", gate: unchosen).handling, .block)
    XCTAssertTrue(runner.calls.isEmpty)
  }

  /// In a collection the Orca list is asked only for a bound project, and a stop while it answered throws the
  /// answer away and reads nothing more; an unbound project is read from git alone.
  func testACollectionAsksOrcaOnlyForABoundProjectAndDropsItAfterAStop() async throws {
    let runner = Answering(data(answer()))
    let allowed = ["A": folder, "B": "/private/var/empty/orca-workspaces/B"]
    let found = await ActivityCollector.collect(allowed: allowed, bindings: ["A": binding], until: Date(), runner: runner) { _ in true }
    XCTAssertEqual(runner.calls.map(\.source), [.orca, .git, .git])
    let a = try XCTUnwrap(found.first { $0.0 == "A" }?.1)
    let b = try XCTUnwrap(found.first { $0.0 == "B" }?.1)
    // Workspaces of unknown time make recent activity unknown, not yes or no, and are never shown as inside the
    // window; without them (B, no commits either) it is no.
    XCTAssertNil(a.recent)
    XCTAssertEqual(a.evidence, [])
    XCTAssertNil(a.line(project: "Atlas"))
    XCTAssertEqual(b.recent, false)

    let stopped = Answering(data(answer()))
    let asked = Counter()
    let none = await ActivityCollector.collect(allowed: ["A": folder], bindings: ["A": binding], until: Date(), runner: stopped) { _ in
      asked.add() == 1
    }
    XCTAssertEqual(stopped.calls.map(\.source), [.orca])
    XCTAssertTrue(none.isEmpty)
  }

  private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
  }

  private final class Registration: ProjectRegistrationReader, @unchecked Sendable {
    var requests: [[String]] = []
    var activity: [ReadCommand] = []
    var repo: [String: Any] = ["id": "repo-a", "path": "/synthetic/A", "kind": "git",
                             "gitRemoteIdentity": ["canonicalKey": "github.com/Example/Atlas"]]
    var setup: [String: Any] = ["id": "setup-1", "repoId": "repo-a", "path": "/synthetic/A", "kind": "git",
                              "projectId": "github:example/atlas", "hostId": "local", "setupState": "ready"]
    var count = 1
    var ok = true
    var workspaces: Data?
    var commits = Data()
    func registration(_ request: OrcaWorkspaces.RegistrationQuery) -> Data? {
      requests.append(request.arguments)
      let result: [String: Any] = request.arguments.first == "repo"
        ? ["repo": repo] : ["setups": Array(repeating: setup, count: count)]
      return try? JSONSerialization.data(withJSONObject: ["ok": ok, "result": result])
    }
    func run(_ command: ReadCommand) -> Data? {
      activity.append(command)
      return command.source == .orca ? workspaces : commits
    }
  }

  private func catalog(_ ids: [String], remote: String? = "github.com/Example/Atlas",
                       name: String = "Atlas") -> [ProjectCatalog.Entry] {
    let rows = ids.map { id -> [String: Any] in
      var row: [String: Any] = ["id": id, "kind": "git", "path": "/synthetic/A", "displayName": name]
      if let remote { row["gitRemoteIdentity"] = ["canonicalKey": remote] }
      return row
    }
    return ProjectCatalog.parse(data(["ok": true, "result": ["repos": rows]]))
  }

  private func registeredRow() -> [String: Any] {
    var value = row(1)
    value["projectId"] = "github:example/atlas"
    value["hostId"] = "local"
    value["identity"] = ["executionHostId": "local", "instanceId": "inst-1"]
    value["workspaceStatus"] = "idle"
    return value
  }

  func testWorkspaceIDsKeepOnlyIndependentCommitEvidence() async throws {
    let selected = catalog(["repo-a"])
    let project = try XCTUnwrap(selected.first?.project.id)
    let binding = OrcaWorkspaces.Binding(repoId: "repo-a", projectId: "github:example/atlas",
                                         instanceIds: ["inst-1"], setupId: "setup-1")
    let now = Date(timeIntervalSince1970: 1700000100)
    let expected = Evidence(id: "abc1234", source: .git, at: now.addingTimeInterval(-100), actor: .unknown)
    for id in ["wt-1", "repo-a::/SYNTH-PATH/1"] {
      var value = registeredRow()
      value["id"] = id
      let runner = Registration()
      runner.workspaces = data(answer(rows: [value], hosts: ["local"]))
      runner.commits = Data(["abc1234", "1700000000", "x", "x", "", ""].joined(separator: "\u{1f}").utf8)
      let scope = OrcaWorkspaces.interpret(runner.workspaces, binding: binding)
      XCTAssertEqual(scope.handling, .retainScope)
      XCTAssertEqual(scope.workspaces.map(\.instanceId), ["inst-1"])
      XCTAssertNil(scope.activityInPastWindow)
      XCTAssertEqual(scope.agentAtCommit, .unknown)
      let key = id == "wt-1" ? "orca:wt-1" : "orca:instance:inst-1"
      XCTAssertEqual(scope.evidence, [Evidence(id: key, source: .orca, at: nil)])
      XCTAssertFalse(String(describing: scope).contains("SYNTH-PATH"))
      XCTAssertFalse(scope.evidence.contains { $0.id.contains("/") })

      let scratch = temporaryStore()
      defer { try? FileManager.default.removeItem(at: scratch) }
      let store = UserMemoryStore(folder: scratch)
      for attempt in 0...1 {
        runner.activity = []
        let found = await ActivityCollector.collectRegistered(selected, until: now, runner: runner,
          confirm: { $0 == project && $1 == binding.registrationKey }, stillReads: { $0 == project })
        XCTAssertEqual(runner.activity.map(\.source), [.orca, .git])
        XCTAssertEqual(runner.activity.map(\.scope), ["repo-a", "/synthetic/A"])
        XCTAssertEqual(found.map { $0.0 }, [project])
        let summary = try XCTUnwrap(found.first?.1)
        XCTAssertEqual(summary.evidence, [expected])
        XCTAssertEqual(summary.people, 0)
        XCTAssertEqual(summary.unknown, 1)
        var memory = UserMemoryKeeper(store: store)
        memory.use(registration: "phone")
        let line = try XCTUnwrap(summary.line(project: "Atlas"))
        XCTAssertEqual(memory.observe(.activity(project: project), text: line, evidence: summary.evidence,
                                      project: project, at: now), attempt == 0 ? 1 : 0)
        let saved = try XCTUnwrap(store.saved(for: "phone"))
        XCTAssertEqual(saved.lines.count, 1)
        XCTAssertEqual(saved.lines.first?.evidence, [expected])
        let poll = MacPoll(metrics: Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                           receipt: nil, memory: memory.view)
        XCTAssertEqual(poll.memory?.card?.sources, [.git])
        XCTAssertEqual(poll.memory?.card?.evidenceCount, 1)
        let stored = try Data(contentsOf: scratch.appendingPathComponent(UserMemoryStore.fileName))
        for bytes in [stored, try JSONEncoder().encode(poll)] {
          XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("SYNTH-PATH"))
        }
      }
    }
  }

  /// The installed CLI answered one registration with 14 rows, every ID repo::absolute-path. Simple and composite
  /// answers of 1 and 14 rows lead to the one git read of the chosen folder, and no path reaches the evidence.
  func testFourteenCompositeRowsReadGitOnceLikeSimpleOnes() async throws {
    let selected = catalog(["repo-a"])
    let project = try XCTUnwrap(selected.first?.project.id)
    for count in [1, 14] {
      for composite in [false, true] {
        let rows = (1...count).map { n -> [String: Any] in
          var value = registeredRow()
          value["instanceId"] = "inst-\(n)"
          value["identity"] = ["executionHostId": "local", "instanceId": "inst-\(n)"]
          value["path"] = "/SYNTH-PATH/\(n)"
          value["id"] = composite ? "repo-a::/SYNTH-PATH/\(n)" : "wt-\(n)"
          return value
        }
        let runner = Registration()
        runner.workspaces = data(answer(rows: rows, hosts: ["local"]))
        runner.commits = Data(["abc1234", "1700000000", "x", "x", "", ""].joined(separator: "\u{1f}").utf8)
        let found = await ActivityCollector.collectRegistered(selected, until: Date(timeIntervalSince1970: 1700000100),
                                                               runner: runner, confirm: { _, _ in true }) { _ in true }
        XCTAssertEqual(runner.activity.map(\.source), [.orca, .git], "\(count) composite \(composite)")
        XCTAssertEqual(runner.activity.filter { $0.source == .git }.map(\.scope), ["/synthetic/A"])
        XCTAssertEqual(found.map { $0.0 }, [project])
        guard let summary = found.first?.1 else { XCTFail("no summary: \(count) composite \(composite)"); continue }
        XCTAssertEqual(summary.evidence.map(\.id), ["abc1234"])
        XCTAssertEqual(summary.people, 0)
        XCTAssertEqual(summary.unknown, 1)
        XCTAssertFalse(String(describing: found).contains("SYNTH-PATH"))
      }
    }
  }

  func testCompositeIDMustMatchItsOwnBoundRow() async {
    var valid = registeredRow()
    valid["id"] = "repo-a::/SYNTH-PATH/1"
    let other = OrcaWorkspaces.Binding(repoId: "repo-a", projectId: "github:example/atlas",
                                       instanceIds: ["inst-2"], setupId: "setup-1")
    XCTAssertEqual(OrcaWorkspaces.interpret(data(answer(rows: [valid], hosts: ["local"])),
                                            binding: other).handling, .discard)
    XCTAssertFalse(OrcaWorkspaces.isID("repo-a::/SYNTH-PATH/1"))
    let bad: [[String: Any]] = [
      ["id": "repo-b::/SYNTH-PATH/1"], ["path": "/SYNTH-PATH/2"], ["path": NSNull()],
      ["path": "relative", "id": "repo-a::relative"],
      ["instanceId": "/SYNTH-PATH/1", "identity": ["instanceId": "/SYNTH-PATH/1", "executionHostId": "local"]],
      ["path": "/é", "id": "repo-a::/e\u{301}"],
      ["projectId": "other"], ["repoId": "other"], ["projectHostSetupId": "other"],
      ["instanceId": "inst-2"], ["identity": ["instanceId": "inst-1", "executionHostId": "other"]]
    ]
    for change in bad {
      let runner = Registration()
      let invalid = valid.merging(change) { _, new in new }
      runner.workspaces = data(answer(rows: [registeredRow(), invalid], hosts: ["local"]))
      let result = await ActivityCollector.collectRegistered(catalog(["repo-a"]), until: Date(), runner: runner,
                                                              confirm: { _, _ in true }) { _ in true }
      XCTAssertTrue(result.isEmpty)
      XCTAssertEqual(runner.activity.map(\.source), [.orca])
    }
  }

  func testCompositeIDDoesNotSurviveRevocation() async throws {
    let runner = Registration()
    var value = registeredRow()
    value["id"] = "repo-a::/SYNTH-PATH/1"
    runner.workspaces = data(answer(rows: [value], hosts: ["local"]))
    let selected = catalog(["repo-a"])
    let unknown = await ActivityCollector.collectRegistered(selected, until: Date(), runner: runner,
                                                             confirm: { _, _ in true }) { _ in true }
    let summary = try XCTUnwrap(unknown.first?.1)
    XCTAssertNil(summary.recent)
    XCTAssertTrue(summary.evidence.isEmpty)
    runner.activity = []
    let ticks = Counter()
    let stopped = await ActivityCollector.collectRegistered(catalog(["repo-a"]), until: Date(), runner: runner,
                                                            confirm: { _, _ in true }) { _ in ticks.add() <= 3 }
    XCTAssertTrue(stopped.isEmpty)
    XCTAssertEqual(runner.activity.map(\.source), [.orca])
  }

  func testRegisteredCollectionRequiresAnExactSetupAndNeverInfersIdle() async throws {
    let runner = Registration()
    runner.workspaces = data(answer(rows: [registeredRow()], hosts: ["local"]))
    let entries = catalog(["repo-a"])
    let found = await ActivityCollector.collectRegistered(entries, until: Date(), runner: runner, confirm: { _, _ in true }) { _ in true }
    XCTAssertEqual(runner.requests, [
      ["repo", "show", "--repo", "id:repo-a", "--environment", "local", "--json"],
      ["project", "setups", "--project", "github:example/atlas", "--host", "local", "--environment", "local", "--json"]
    ])
    XCTAssertEqual(runner.activity.map(\.source), [.orca, .git])
    XCTAssertEqual(runner.activity.first, .orcaWorkspaces(repo: "repo-a"))
    let summary = try XCTUnwrap(found.first?.1)
    XCTAssertNil(summary.recent)
    XCTAssertEqual(summary.people, 0)
    XCTAssertTrue(summary.evidence.isEmpty)
    XCTAssertNil(summary.line(project: "Atlas"))
    let empty = Registration()
    empty.workspaces = data(answer(rows: [], hosts: ["local"]))
    let second = await ActivityCollector.collectRegistered(entries, until: Date(), runner: empty, confirm: { _, _ in true }) { _ in true }
    XCTAssertEqual(second.count, 1)
    XCTAssertNil(second.first?.1.recent)
  }

  func testNoActivityBeforeBothRegistrationsMatch() async {
    let cases: [(Registration) -> Void] = [
      { $0.ok = false }, { $0.repo["id"] = "other" }, { $0.repo["path"] = "/synthetic/A-copy" },
      { $0.repo["kind"] = "folder" }, { $0.repo["gitRemoteIdentity"] = nil },
      { $0.repo["gitRemoteIdentity"] = ["canonicalKey": "github.com.evil/Example/Atlas"] },
      { $0.count = 0 }, { $0.count = 2 }, { $0.setup["repoId"] = "other" },
      { $0.setup["projectId"] = "repo-a" }, { $0.setup["projectId"] = nil },
      { $0.setup["path"] = "/synthetic/A-copy" }, { $0.setup["hostId"] = "elsewhere" },
      { $0.setup["setupState"] = "setting-up" }, { $0.setup["id"] = "" }, { $0.setup["kind"] = "folder" }
    ]
    for (index, mutate) in cases.enumerated() {
      let runner = Registration()
      mutate(runner)
      let result = await ActivityCollector.collectRegistered(catalog(["repo-a"]), until: Date(), runner: runner, confirm: { _, _ in true }) { _ in true }
      XCTAssertTrue(result.isEmpty && runner.activity.isEmpty, "case \(index)")
    }
    for ids in [[""], ["../r"], ["repo-a", "repo-b"]] {
      let runner = Registration()
      _ = await ActivityCollector.collectRegistered(catalog(ids), until: Date(), runner: runner, confirm: { _, _ in true }) { _ in true }
      XCTAssertTrue(runner.requests.isEmpty && runner.activity.isEmpty)
    }
  }

  func testRevocationBetweenMetadataReadsStopsNextCommand() async {
    for limit in 0...4 {
      let runner = Registration()
      runner.workspaces = data(answer(rows: [registeredRow()], hosts: ["local"]))
      let ticks = Counter()
      let result = await ActivityCollector.collectRegistered(catalog(["repo-a"]), until: Date(), runner: runner, confirm: { _, _ in true }) { _ in
        ticks.add() <= limit
      }
      XCTAssertTrue(result.isEmpty)
      XCTAssertEqual(runner.requests.count, min(limit, 2))
      XCTAssertEqual(runner.activity.map(\.source), limit == 4 ? [.orca, .git] : limit == 3 ? [.orca] : [])
    }
  }

  func testWrongWorkspaceSetupOrHostDiscardsAndStopsGit() async {
    for field in ["projectHostSetupId", "hostId", "identity", "repoId", "projectId"] {
      let runner = Registration()
      var value = registeredRow()
      value[field] = field == "identity" ? ["instanceId": "inst-1", "executionHostId": "other"] as Any : "other"
      runner.workspaces = data(answer(rows: [value], hosts: ["local", "other"]))
      let result = await ActivityCollector.collectRegistered(catalog(["repo-a"]), until: Date(), runner: runner, confirm: { _, _ in true }) { _ in true }
      XCTAssertTrue(result.isEmpty)
      XCTAssertEqual(runner.activity.map(\.source), [.orca])
    }
  }

  private func temporaryStore() -> URL {
    URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
      .appendingPathComponent(UUID().uuidString)
  }

  func testUpgradeRequiresFreshPermissionButDoesNotRepeatARefusal() async throws {
    for granted in [true, false] {
      let scratch = temporaryStore()
      defer { try? FileManager.default.removeItem(at: scratch) }
      let store = ProjectReadingStore(folder: scratch)
      let entries = catalog(["repo-a"])
      let ids = entries.map(\.project.id)
      var keeper = ProjectReadingKeeper(store: store)
      keeper.use(registration: "phone")
      keeper.update(projects: entries.map(\.project))
      XCTAssertTrue(keeper.choose(reading: granted ? ids : []))
      let old = try XCTUnwrap(keeper.question)
      keeper.finish()
      keeper = ProjectReadingKeeper(store: store)
      keeper.use(registration: "phone")
      keeper.update(catalog: entries)
      XCTAssertEqual(keeper.asking, granted ? ids : [])
      XCTAssertEqual(keeper.receive(ProjectAnswer(question: old.id, reading: ids)), .stale)
      let reading = keeper.reading
      XCTAssertTrue(reading.isEmpty)
      let runner = Registration()
      _ = await ActivityCollector.collectRegistered(entries, until: Date(), runner: runner, confirm: { _, _ in true }) { reading.contains($0) }
      XCTAssertTrue(runner.requests.isEmpty && runner.activity.isEmpty)
    }
  }

  func testIndependentCommitTimeDoesNotTurnWorkspaceStatusIntoHumanEvidence() async throws {
    let runner = Registration()
    runner.workspaces = data(answer(rows: [registeredRow()], hosts: ["local"]))
    runner.commits = Data(["abc1234", "1700000000", "x", "x", "", ""].joined(separator: "\u{1f}").utf8)
    let result = await ActivityCollector.collectRegistered(catalog(["repo-a"]), until: Date(timeIntervalSince1970: 1700000100),
                                                           runner: runner, confirm: { _, _ in true }) { _ in true }
    let summary = try XCTUnwrap(result.first?.1)
    XCTAssertEqual(summary.recent, true)
    XCTAssertEqual(summary.evidence.map(\.source), [.git])
    XCTAssertEqual(summary.people, 0)
    XCTAssertEqual(summary.unknown, 1)
  }

  func testOnlyChosenRegistrationIsQueriedEvenWhenNamesMatch() async throws {
    let rows: [[String: Any]] = [
      ["id": "repo-b", "kind": "git", "path": "/synthetic/B", "displayName": "Atlas",
       "gitRemoteIdentity": ["canonicalKey": "github.com/Example/Atlas-Fork"]],
      ["id": "repo-a", "kind": "git", "path": "/synthetic/A", "displayName": "Atlas",
       "gitRemoteIdentity": ["canonicalKey": "github.com/Example/Atlas"]]
    ]
    let entries = ProjectCatalog.parse(data(["ok": true, "result": ["repos": rows]]))
    XCTAssertEqual(entries.count, 2)
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    var keeper = ProjectReadingKeeper(store: ProjectReadingStore(folder: scratch))
    keeper.use(registration: "phone")
    keeper.update(catalog: entries)
    let chosen = try XCTUnwrap(entries.first { $0.repoId == "repo-a" }?.project.id)
    let question = try XCTUnwrap(keeper.question)
    XCTAssertEqual(keeper.receive(ProjectAnswer(question: question.id, reading: [chosen])), .saved)
    let reading = keeper.reading
    let runner = Registration()
    runner.workspaces = data(answer(rows: [registeredRow()], hosts: ["local"]))
    let found = await ActivityCollector.collectRegistered(entries, until: Date(), runner: runner, confirm: { _, _ in true }) { reading.contains($0) }
    XCTAssertEqual(found.map { $0.0 }, [chosen])
    XCTAssertEqual(runner.requests.count, 2)
    XCTAssertEqual(runner.activity.map(\.scope), ["repo-a", "/synthetic/A"])
  }

  func testSamePathDifferentRegistrationCannotInheritAChoice() throws {
    let scratch = temporaryStore()
    let store = ProjectReadingStore(folder: scratch)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let a = catalog(["repo-a"]), b = catalog(["repo-b"])
    var keeper = ProjectReadingKeeper(store: store)
    keeper.use(registration: "phone")
    keeper.update(catalog: a)
    let question = try XCTUnwrap(keeper.question)
    let answer = ProjectAnswer(question: question.id, reading: a.map(\.project.id))
    XCTAssertEqual(keeper.receive(answer), .saved)
    keeper.finish()
    keeper = ProjectReadingKeeper(store: store)
    keeper.use(registration: "phone")
    keeper.update(catalog: a)
    XCTAssertEqual(keeper.reading, Set(answer.reading))
    keeper.update(catalog: b)
    XCTAssertEqual(keeper.receive(answer), .stale)
    XCTAssertTrue(keeper.reading.isEmpty)
    XCTAssertEqual(keeper.asking, answer.reading)
    XCTAssertEqual(keeper.receive(ProjectAnswer(question: try XCTUnwrap(keeper.question).id, reading: answer.reading)), .saved)
    XCTAssertEqual(keeper.reading, Set(answer.reading))
    keeper.use(registration: nil)
    XCTAssertTrue(keeper.reading.isEmpty)
  }
  private final class Keeper: @unchecked Sendable {
    var value: ProjectReadingKeeper
    init(_ value: ProjectReadingKeeper) { self.value = value }
  }

  private func read(_ entries: [ProjectCatalog.Entry], _ keeper: Keeper, _ runner: Registration) async {
    _ = await ActivityCollector.collectRegistered(entries, until: Date(), runner: runner,
                                                  confirm: { keeper.value.confirm(project: $0, registration: $1) }) {
      keeper.value.reading.contains($0)
    }
  }

  func testChangedRemoteOrSetupNeedsTheChoiceAgainBeforeAnyRead() async throws {
    for change in ["remote", "setup"] {
      let scratch = temporaryStore()
      defer { try? FileManager.default.removeItem(at: scratch) }
      let store = ProjectReadingStore(folder: scratch)
      var entries = catalog(["repo-a"])
      let ids = entries.map(\.project.id)
      let keeper = Keeper(ProjectReadingKeeper(store: store))
      keeper.value.use(registration: "phone")
      keeper.value.update(catalog: entries)
      let question = try XCTUnwrap(keeper.value.question)
      let grant = ProjectAnswer(question: question.id, reading: ids)
      XCTAssertEqual(keeper.value.receive(grant), .saved)
      let first = Registration()
      first.workspaces = data(answer(rows: [registeredRow()], hosts: ["local"]))
      await read(entries, keeper, first)
      XCTAssertEqual(first.activity.map(\.source), [.orca, .git])
      // The Mac restarts: the same project is read again as before.
      keeper.value.finish()
      keeper.value = ProjectReadingKeeper(store: store)
      keeper.value.use(registration: "phone")
      keeper.value.update(catalog: entries)
      let again = Registration()
      again.workspaces = first.workspaces
      await read(entries, keeper, again)
      XCTAssertEqual(again.activity.map(\.source), [.orca, .git], change)
      // The same repository and folder now lead to another project or setup.
      let moved = Registration()
      if change == "remote" {
        moved.repo["gitRemoteIdentity"] = ["canonicalKey": "github.com/Example/Other"]
        moved.setup["projectId"] = "github:example/other"
      } else {
        moved.setup["id"] = "setup-2"
      }
      moved.workspaces = first.workspaces
      await read(entries, keeper, moved)
      XCTAssertTrue(moved.activity.isEmpty, change)
      if change == "remote" {
        // The remote no longer matches the list: refused at the first lookup. The next list asks again.
        XCTAssertEqual(moved.requests.count, 1, change)
        entries = catalog(["repo-a"], remote: "github.com/Example/Other")
        keeper.value.update(catalog: entries)
      } else {
        XCTAssertEqual(moved.requests.count, 2, change)
      }
      XCTAssertTrue(keeper.value.reading.isEmpty, change)
      XCTAssertEqual(keeper.value.asking, ids, change)
      XCTAssertEqual(keeper.value.receive(grant), .stale, change)
      // Asked again and chosen again, the new one is read and kept.
      let fresh = try XCTUnwrap(keeper.value.question)
      XCTAssertNotEqual(fresh.id, question.id)
      XCTAssertEqual(keeper.value.receive(ProjectAnswer(question: fresh.id, reading: ids)), .saved)
      let regranted = Registration()
      regranted.repo = moved.repo
      regranted.setup = moved.setup
      var row = registeredRow()
      if change == "remote" { row["projectId"] = "github:example/other" } else { row["projectHostSetupId"] = "setup-2" }
      regranted.workspaces = data(answer(rows: [row], hosts: ["local"]))
      await read(entries, keeper, regranted)
      XCTAssertEqual(regranted.activity.map(\.source), [.orca, .git], change)
      // The first one is now another project: reading it again needs the choice again.
      let back = Registration()
      back.workspaces = first.workspaces
      await read(entries, keeper, back)
      XCTAssertTrue(back.activity.isEmpty, change)
    }
  }

  func testAStoppedChoiceForgetsWhatItWasReadAs() async throws {
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let entries = catalog(["repo-a"])
    let ids = entries.map(\.project.id)
    let keeper = Keeper(ProjectReadingKeeper(store: ProjectReadingStore(folder: scratch)))
    keeper.value.use(registration: "phone")
    keeper.value.update(catalog: entries)
    XCTAssertTrue(keeper.value.choose(reading: ids))
    let first = Registration()
    first.workspaces = data(answer(rows: [registeredRow()], hosts: ["local"]))
    await read(entries, keeper, first)
    XCTAssertEqual(first.activity.map(\.source), [.orca, .git])
    // Stopped, then chosen again after the project changed in Orca: the new choice is for what Orca says now.
    XCTAssertTrue(keeper.value.choose(reading: []))
    XCTAssertFalse(keeper.value.confirm(project: ids[0], registration: "anything"))
    XCTAssertTrue(keeper.value.choose(reading: ids))
    let moved = Registration()
    moved.setup["id"] = "setup-2"
    var row = registeredRow()
    row["projectHostSetupId"] = "setup-2"
    moved.workspaces = data(answer(rows: [row], hosts: ["local"]))
    await read(entries, keeper, moved)
    XCTAssertEqual(moved.activity.map(\.source), [.orca, .git])
  }
  func testARemoteChangedAfterTheQuestionMakesTheShownAnswerStale() throws {
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let a = catalog(["repo-a"]), b = catalog(["repo-a"], remote: "github.com/Example/Other")
    let ids = a.map(\.project.id)
    XCTAssertEqual(ids, b.map(\.project.id))
    var keeper = ProjectReadingKeeper(store: ProjectReadingStore(folder: scratch))
    keeper.use(registration: "phone")
    keeper.update(catalog: a)
    let shown = try XCTUnwrap(keeper.question)
    // The list changes before the answer to A arrives: same folder and repository, another project.
    keeper.update(catalog: b)
    XCTAssertEqual(keeper.receive(ProjectAnswer(question: shown.id, reading: ids)), .stale)
    XCTAssertTrue(keeper.reading.isEmpty)
    XCTAssertEqual(keeper.asking, ids)
    XCTAssertNotEqual(try XCTUnwrap(keeper.question).id, shown.id)
  }

  func testARemoteChangedBeforeTheFirstReadReadsNothing() async throws {
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let a = catalog(["repo-a"])
    let ids = a.map(\.project.id)
    let keeper = Keeper(ProjectReadingKeeper(store: ProjectReadingStore(folder: scratch)))
    keeper.value.use(registration: "phone")
    keeper.value.update(catalog: a)
    let shown = try XCTUnwrap(keeper.value.question)
    XCTAssertEqual(keeper.value.receive(ProjectAnswer(question: shown.id, reading: ids)), .saved)
    // Before anything was read, the same folder and repository now lead to another project.
    let moved = Registration()
    moved.repo["gitRemoteIdentity"] = ["canonicalKey": "github.com/Example/Other"]
    moved.setup["projectId"] = "github:example/other"
    var row = registeredRow()
    row["projectId"] = "github:example/other"
    moved.workspaces = data(answer(rows: [row], hosts: ["local"]))
    await read(a, keeper, moved)
    XCTAssertTrue(moved.activity.isEmpty)
    XCTAssertEqual(moved.requests.count, 1)
  }

  func testARestartOrANewNameDoesNotAskAgain() async throws {
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let store = ProjectReadingStore(folder: scratch)
    let a = catalog(["repo-a"])
    let ids = a.map(\.project.id)
    var keeper = ProjectReadingKeeper(store: store)
    keeper.use(registration: "phone")
    keeper.update(catalog: a)
    let shown = try XCTUnwrap(keeper.question)
    XCTAssertEqual(keeper.receive(ProjectAnswer(question: shown.id, reading: ids)), .saved)
    keeper.finish()
    let box = Keeper(ProjectReadingKeeper(store: store))
    box.value.use(registration: "phone")
    box.value.update(catalog: catalog(["repo-a"], name: "Atlas (renamed)"))
    XCTAssertTrue(box.value.asking.isEmpty)
    XCTAssertEqual(box.value.reading, Set(ids))
    XCTAssertEqual(try XCTUnwrap(box.value.question).id, shown.id)
    let runner = Registration()
    runner.workspaces = data(answer(rows: [registeredRow()], hosts: ["local"]))
    await read(a, box, runner)
    XCTAssertEqual(runner.activity.map(\.source), [.orca, .git])
  }
  func testAChoiceSavedWithoutTheRemoteIsAskedAgainButARefusalStays() throws {
    for granted in [true, false] {
      let scratch = temporaryStore()
      defer { try? FileManager.default.removeItem(at: scratch) }
      let store = ProjectReadingStore(folder: scratch)
      let a = catalog(["repo-a"])
      let ids = a.map(\.project.id)
      // What the previous version saved: the repository ID only.
      try store.save(.init(registration: "phone", question: UUID(), reading: granted ? ids : [], answered: ids,
                           raised: ids, taken: [], repositories: [ids[0]: "repo-a"]))
      var keeper = ProjectReadingKeeper(store: store)
      keeper.use(registration: "phone")
      keeper.update(catalog: a)
      XCTAssertTrue(keeper.reading.isEmpty)
      XCTAssertEqual(keeper.asking, granted ? ids : [])
    }
  }

  func testAListRowWithoutARemoteIsNeverRead() async throws {
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let a = catalog(["repo-a"], remote: nil)
    let ids = a.map(\.project.id)
    let keeper = Keeper(ProjectReadingKeeper(store: ProjectReadingStore(folder: scratch)))
    keeper.value.use(registration: "phone")
    keeper.value.update(catalog: a)
    XCTAssertTrue(keeper.value.choose(reading: ids))
    let runner = Registration()
    runner.workspaces = data(answer(rows: [registeredRow()], hosts: ["local"]))
    await read(a, keeper, runner)
    XCTAssertTrue(runner.requests.isEmpty && runner.activity.isEmpty)
    // The remote appears later: that is a new project to ask about, not the old choice.
    keeper.value.update(catalog: catalog(["repo-a"]))
    XCTAssertTrue(keeper.value.reading.isEmpty)
    XCTAssertEqual(keeper.value.asking, ids)
  }

  func testTheQuestionCarriesNoRemoteOrFolder() throws {
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    var keeper = ProjectReadingKeeper(store: ProjectReadingStore(folder: scratch))
    keeper.use(registration: "phone")
    keeper.update(catalog: catalog(["repo-a"]))
    let sent = String(decoding: try JSONEncoder().encode(try XCTUnwrap(keeper.question)), as: UTF8.self).lowercased()
    for secret in ["github.com", "example/atlas", "/synthetic", "repo-a"] { XCTAssertFalse(sent.contains(secret), secret) }
  }

  private func listed(_ rows: [(String, String, String?)], name: String = "Atlas") -> [ProjectCatalog.Entry] {
    ProjectCatalog.parse(data(["ok": true, "result": ["repos": rows.map { id, path, remote -> [String: Any] in
      var row: [String: Any] = ["id": id, "kind": "git", "path": path, "displayName": name]
      if let remote { row["gitRemoteIdentity"] = ["canonicalKey": remote] }
      return row
    }]]))
  }

  private func granted(_ entries: [ProjectCatalog.Entry], _ ids: [String], store: ProjectReadingStore) throws -> Keeper {
    let keeper = Keeper(ProjectReadingKeeper(store: store))
    keeper.value.use(registration: "phone")
    keeper.value.update(catalog: entries)
    let shown = try XCTUnwrap(keeper.value.question)
    XCTAssertEqual(keeper.value.receive(ProjectAnswer(question: shown.id, reading: ids)), .saved)
    return keeper
  }

  private func registered() -> Registration {
    let runner = Registration()
    runner.workspaces = data(answer(rows: [registeredRow()], hosts: ["local"]))
    return runner
  }

  /// A change is offered only in a folder chosen as this repository and remote, once its first read named it in Orca,
  /// and again after a restart. Another remote, no remote or a stopped choice offers nothing.
  func testOnlyAFolderReadAsChosenMayBeOfferedAChange() async throws {
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let store = ProjectReadingStore(folder: scratch)
    let a = catalog(["repo-a"])
    let id = try XCTUnwrap(a.first).project.id
    let keeper = try granted(a, [id], store: store)
    XCTAssertEqual(keeper.value.chosenFolders(in: a), [:], "chosen but not read yet")
    await read(a, keeper, registered())
    XCTAssertEqual(keeper.value.chosenFolders(in: a), [id: "/synthetic/A"])
    XCTAssertEqual(keeper.value.chosenFolders(in: catalog(["repo-a"], remote: nil)), [:], "no remote")
    XCTAssertEqual(keeper.value.chosenFolders(in: catalog(["repo-a"], remote: "github.com/Example/Other")), [:],
                   "replaced before the list was asked again")
    keeper.value.finish()
    var again = ProjectReadingKeeper(store: store)
    again.use(registration: "phone")
    again.update(catalog: a)
    XCTAssertEqual(again.chosenFolders(in: a), [id: "/synthetic/A"], "restart")
    keeper.value = again
    let next = try XCTUnwrap(keeper.value.question)
    XCTAssertEqual(keeper.value.receive(ProjectAnswer(question: next.id, reading: [])), .saved)
    XCTAssertEqual(keeper.value.chosenFolders(in: a), [:], "stopped")
  }

  /// Two projects with one name: only the folder of the one chosen, and only after it was read.
  func testOfTwoProjectsWithOneNameOnlyTheChosenFolderMayBeOfferedAChange() async throws {
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let list = listed([("repo-a", "/synthetic/A", "github.com/Example/Atlas"),
                       ("repo-b", "/synthetic/B", "github.com/Example/Atlas-copy")])
    let id = list[0].project.id
    XCTAssertEqual(list.map(\.repoId), ["repo-a", "repo-b"])
    XCTAssertEqual(Set(list.map(\.project.name)).count, 1)
    let keeper = try granted(list, [id], store: ProjectReadingStore(folder: scratch))
    XCTAssertEqual(keeper.value.chosenFolders(in: list), [:])
    await read(list, keeper, registered())
    XCTAssertEqual(keeper.value.chosenFolders(in: list), [id: "/synthetic/A"])
  }

  /// An answer to a question shown before the list changed chooses nothing, so nothing is offered.
  func testALateAnswerAfterTheListChangedOffersNoFolder() throws {
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    var keeper = ProjectReadingKeeper(store: ProjectReadingStore(folder: scratch))
    keeper.use(registration: "phone")
    keeper.update(catalog: catalog(["repo-a"]))
    let shown = try XCTUnwrap(keeper.question)
    let b = catalog(["repo-a"], remote: "github.com/Example/Other")
    keeper.update(catalog: b)
    XCTAssertEqual(keeper.receive(ProjectAnswer(question: shown.id, reading: b.map(\.project.id))), .stale)
    XCTAssertEqual(keeper.chosenFolders(in: b), [:])
  }

  /// Just before a change Orca is asked again: only the registration the first read named allows it. Nothing read
  /// yet, a replacement the list has not caught up with, another setup or no answer allows nothing, and the
  /// question reads no workspace or commit.
  func testAChangeAsksOrcaAgainAndNeedsTheRegistrationOfTheFirstRead() async throws {
    let scratch = temporaryStore()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let a = catalog(["repo-a"])
    let entry = try XCTUnwrap(a.first)
    let keeper = try granted(a, [entry.project.id], store: ProjectReadingStore(folder: scratch))
    await read(a, keeper, registered())
    let pinned = try XCTUnwrap(keeper.value.registration(of: entry.project.id))
    let same = Registration()
    let allowed = await OrcaWorkspaces.confirmsAction(entry, pinned: pinned, runner: same)
    XCTAssertTrue(allowed)
    XCTAssertEqual(same.requests.count, 2)
    XCTAssertTrue(same.activity.isEmpty)
    let unread = await OrcaWorkspaces.confirmsAction(entry, pinned: nil, runner: Registration())
    XCTAssertFalse(unread, "not read yet")
    let moved = Registration()
    moved.repo["gitRemoteIdentity"] = ["canonicalKey": "github.com/Example/Other"]
    let replaced = await OrcaWorkspaces.confirmsAction(entry, pinned: pinned, runner: moved)
    XCTAssertFalse(replaced, "replaced before the list was asked again")
    let other = Registration()
    other.setup["id"] = "setup-2"
    let otherSetup = await OrcaWorkspaces.confirmsAction(entry, pinned: pinned, runner: other)
    XCTAssertFalse(otherSetup, "another setup")
    let failing = Registration()
    failing.ok = false
    let noAnswer = await OrcaWorkspaces.confirmsAction(entry, pinned: pinned, runner: failing)
    XCTAssertFalse(noAnswer, "no answer")
    let bare = Registration()
    let noRemote = await OrcaWorkspaces.confirmsAction(try XCTUnwrap(catalog(["repo-a"], remote: nil).first),
                                                       pinned: pinned, runner: bare)
    XCTAssertFalse(noRemote, "no remote")
    XCTAssertTrue(bare.requests.isEmpty)
    for runner in [moved, other, failing] { XCTAssertTrue(runner.activity.isEmpty) }
  }
}
