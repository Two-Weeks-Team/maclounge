import Foundation
import XCTest
@testable import MacLoungeKit

final class ProjectStopTests: XCTestCase {
  private var folder: URL!
  private var keeper: ProjectReadingKeeper!
  private var memory: UserMemoryKeeper!
  private let now = Date(timeIntervalSince1970: 1_700_000_000)
  private lazy var catalog = ["A", "B"].map {
    ProjectCatalog.Entry(project: .init(id: $0, name: $0), folder: self.folder.appendingPathComponent($0).path,
                         repoId: "repo-" + $0, remote: "github.com/example/" + $0.lowercased())
  }
  private let binding = OrcaWorkspaces.Binding(repoId: "repo-A", projectId: "github:example/a", setupId: "setup").registrationKey
  private var store: ProjectReadingStore { .init(folder: folder) }

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    keeper = ProjectReadingKeeper(store: store)
    keeper.use(registration: "phone")
    keeper.update(catalog: catalog)
    let first = try XCTUnwrap(keeper.question)
    XCTAssertEqual(keeper.receive(.init(question: first.id, reading: ["A"])), .saved)
    XCTAssertTrue(keeper.confirm(project: "A", registration: binding))
    memory = UserMemoryKeeper(store: .init(folder: folder))
    memory.use(registration: "phone")
    XCTAssertEqual(observe("initial"), 1)
    let card = try XCTUnwrap(memory.view(projects: keeper)?.card)
    XCTAssertEqual(memory.receive(.init(line: card.id, revision: card.revision, action: .confirm),
                                  at: now, projects: keeper), .saved)
    XCTAssertTrue(held)
  }

  private func observe(_ ref: String) -> Int {
    let proof = Evidence(id: ref, source: .git, at: now.addingTimeInterval(-10), actor: .unknown)
    return memory.observe(.activity(project: "A"), text: "Synthetic activity", evidence: [proof],
                          project: "A", at: now, projects: keeper)
  }

  private var held: Bool {
    ActivityHold.evaluate(project: "A", name: "A", usable: memory.usable(projects: keeper),
                          window: .last14Days(until: now)).held
  }

  private func withoutWrites(_ body: () throws -> Void) throws {
    let fm = FileManager.default
    let mode = try XCTUnwrap(fm.attributesOfItem(atPath: folder.path)[.posixPermissions])
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    defer { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path) }
    let previous = try XCTUnwrap(store.saved(for: "phone"))
    XCTAssertThrowsError(try store.save(previous))
    try body()
    XCTAssertEqual(try store.saved(for: "phone"), previous)
  }

  private final class Probe: ReadRunner, @unchecked Sendable {
    var calls = 0
    func run(_ command: ReadCommand) -> Data? { calls += 1; return nil }
  }

  private func calls() -> Int {
    let runner = Probe()
    let selected = catalog.filter { keeper.reading.contains($0.project.id) }
    let gate = ReadGate(allowed: Dictionary(uniqueKeysWithValues: selected.map { ($0.project.id, $0.folder) }),
                        runner: runner)
    for entry in catalog {
      _ = gate.run(.gitLog(path: entry.folder, since: 0, until: 1), for: entry.project.id)
    }
    return runner.calls
  }

  private enum Change { case mac, phone, replace }

  private func check(_ change: Change) throws {
    let original = try XCTUnwrap(keeper.question)
    let answer = ProjectAnswer(question: original.id, reading: change == .replace ? ["B"] : [])
    let late = ProjectAnswer(question: original.id, reading: ["A", "B"])
    let generation = keeper.generation
    let lines = memory.lines
    XCTAssertEqual(calls(), 1)
    try withoutWrites {
      if change == .mac {
        XCTAssertFalse(keeper.choose(reading: []))
      } else {
        XCTAssertEqual(keeper.receive(answer), .notSaved)
        XCTAssertEqual(keeper.receipt, SharingReceipt(id: answer.id, saved: false))
      }
      let poll = try roundTrip()
      XCTAssertEqual(poll.projectQuestion?.unsaved, true)
      XCTAssertEqual(poll.projectQuestion?.reading, [])
      XCTAssertEqual(poll.projectReceipt, change == .mac ? nil : SharingReceipt(id: answer.id, saved: false))
      XCTAssertTrue(keeper.reading.isEmpty)
      XCTAssertFalse(keeper.accepts(generation))
      XCTAssertFalse(held)
      XCTAssertEqual(calls(), 0)
      XCTAssertNotEqual(keeper.question?.id, original.id)
      XCTAssertEqual(keeper.question?.reading, [])
      XCTAssertFalse(keeper.confirm(project: "A", registration: binding))
      XCTAssertFalse(keeper.confirm(project: "B", registration: "binding-B"))
      XCTAssertEqual(memory.view(projects: keeper)?.kept.count, 1)
    }
    let after = keeper.generation
    if change != .mac { XCTAssertEqual(keeper.receive(answer), .notSaved) }
    let result = keeper.receive(late)
    XCTAssertEqual(result, .stale)
    XCTAssertEqual(keeper.generation, after)
    XCTAssertTrue(keeper.reading.isEmpty)
    XCTAssertEqual(calls(), 0)
    if change == .mac {
      XCTAssertTrue(keeper.choose(reading: []))
    } else {
      let retry = ProjectAnswer(question: try XCTUnwrap(keeper.question?.id), reading: answer.reading)
      XCTAssertEqual(keeper.receive(retry), .saved)
      XCTAssertEqual(keeper.receipt, SharingReceipt(id: retry.id, saved: true))
    }
    XCTAssertEqual(try roundTrip().projectQuestion?.unsaved, false)
    XCTAssertEqual(keeper.receive(late), .stale)
    XCTAssertEqual(try store.saved(for: "phone")?.reading, answer.reading)
    XCTAssertEqual(memory.lines, lines)
    XCTAssertEqual(try UserMemoryStore(folder: folder).saved(for: "phone")?.lines, lines)
    XCTAssertEqual(keeper.reading, Set(answer.reading))
    XCTAssertEqual(calls(), answer.reading.count)
    XCTAssertFalse(held)
  }

  func testAnUnsavedChangeCannotLeaveAnOfferOnARetainedProject() throws {
    let path = folder.appendingPathComponent("Selected").path
    let id = ReadableProject.id(path: path)
    let rows = [ProjectCatalog.Entry(project: .init(id: id, name: "Selected"), folder: path,
                                     repoId: "repo-A", remote: "github.com/example/a")]
    keeper.update(catalog: rows)
    XCTAssertTrue(keeper.choose(reading: [id]))
    XCTAssertTrue(keeper.confirm(project: id, registration: binding))
    XCTAssertEqual(keeper.cacheFolders(in: rows).paths[id], path)
    try withoutWrites {
      XCTAssertFalse(keeper.choose(reading: [id]))
      XCTAssertTrue(keeper.choiceUnsaved)
      XCTAssertEqual(keeper.reading, [id], "A failed re-save does not withdraw existing read access.")
      XCTAssertTrue(keeper.cacheFolders(in: rows).paths.isEmpty, "Do not offer changes on an unconfirmed selection.")
    }
    XCTAssertTrue(keeper.choose(reading: [id]))
    XCTAssertEqual(keeper.cacheFolders(in: rows).paths[id], path)
  }

  func testMacStop() throws { try check(.mac) }
  func testPhoneStop() throws { try check(.phone) }
  func testPhoneStopAndAdd() throws { try check(.replace) }

  private func roundTrip() throws -> MacPoll {
    let metrics = Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 0, diskFree: nil)
    let poll = MacPoll(metrics: metrics, receipt: nil, projectQuestion: keeper.question, projectReceipt: keeper.receipt)
    return try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(poll))
  }

  private func reopen() {
    keeper = ProjectReadingKeeper(store: store)
    keeper.use(registration: "phone")
    keeper.update(catalog: catalog)
  }

  func testFailedPhoneStopThenQuitKeepsBothProjectsOffUntilRetry() throws {
    let old = try XCTUnwrap(keeper.question)
    let stop = ProjectAnswer(question: old.id, reading: ["B"])
    try withoutWrites {
      XCTAssertEqual(keeper.receive(stop), .notSaved)
      XCTAssertEqual(try roundTrip().projectReceipt, SharingReceipt(id: stop.id, saved: false))
      keeper.finish()
    }
    reopen()
    let paused = try XCTUnwrap(try roundTrip().projectQuestion)
    XCTAssertEqual(paused.paused, true)
    XCTAssertEqual(paused.reading, [])
    XCTAssertNil(keeper.receipt)
    XCTAssertEqual(keeper.receive(stop), .stale)
    XCTAssertEqual(calls(), 0)
    keeper.finish()
    reopen()
    XCTAssertEqual(calls(), 0)
    let retry = ProjectAnswer(question: try XCTUnwrap(keeper.question).id, reading: [])
    XCTAssertEqual(keeper.receive(retry), .saved)
    keeper.finish()
    reopen()
    XCTAssertEqual(keeper.receipt, SharingReceipt(id: retry.id, saved: true))
    XCTAssertFalse(keeper.choiceUnsaved)
    XCTAssertEqual(keeper.asking, [])
    XCTAssertEqual(calls(), 0)
  }

  func testNormalQuitPreservesGrantButRequiresTheSameSetup() throws {
    let q = try XCTUnwrap(keeper.question)
    let generation = keeper.generation
    keeper.finish()
    XCTAssertFalse(keeper.accepts(generation))
    XCTAssertEqual(calls(), 0)
    reopen()
    XCTAssertEqual(keeper.question, q)
    XCTAssertFalse(held)
    XCTAssertTrue(keeper.confirm(project: "A", registration: binding))
    XCTAssertTrue(held)
    XCTAssertEqual(calls(), 1)
    keeper.use(registration: "other")
    XCTAssertEqual(calls(), 0)
  }

  func testFailureToOpenOrSealAGrantCannotSilentlyResumeIt() throws {
    keeper.finish()
    try withoutWrites {
      reopen()
      XCTAssertEqual(keeper.question?.paused, true)
      XCTAssertEqual(calls(), 0)
    }
    keeper.finish() // Storage recovered before exit. Record a hold, not a successful decision.
    reopen()
    XCTAssertEqual(calls(), 0)
    XCTAssertTrue(keeper.choose(reading: ["A"]))
    try withoutWrites { keeper.finish() }
    reopen()
    XCTAssertEqual(calls(), 0)
    XCTAssertEqual(keeper.question?.paused, true)
  }

  func testOlderProcessCannotSealOverANewerRefusal() throws {
    var newer = ProjectReadingKeeper(store: store)
    newer.use(registration: "phone")
    newer.update(catalog: catalog)
    XCTAssertTrue(newer.choose(reading: []))
    keeper.finish()
    reopen()
    XCTAssertFalse(keeper.choiceUnsaved)
    XCTAssertEqual(calls(), 0)
  }

  func testUnfinishedStopRequiresExplicitChoiceOnRestart() throws {
    let prior = try XCTUnwrap(store.saved(for: "phone"))
    try withoutWrites { XCTAssertFalse(keeper.choose(reading: [])) }
    keeper.use(registration: "phone")
    keeper.update(catalog: catalog)
    XCTAssertTrue(keeper.choiceUnsaved)
    XCTAssertEqual(calls(), 0)
    XCTAssertEqual(try store.saved(for: "phone"), prior)
    var restarted = ProjectReadingKeeper(store: store)
    restarted.use(registration: "phone")
    restarted.update(catalog: catalog)
    XCTAssertTrue(restarted.reading.isEmpty)
    XCTAssertTrue(restarted.choiceUnsaved)
    XCTAssertFalse(restarted.confirm(project: "A", registration: binding))
    XCTAssertEqual(restarted.receive(.init(question: prior.question, reading: ["A"])), .stale)
    keeper = restarted
    XCTAssertEqual(calls(), 0)
    XCTAssertTrue(memory.usable(projects: restarted).isEmpty)
    XCTAssertTrue(keeper.choose(reading: []))
    restarted = ProjectReadingKeeper(store: store)
    restarted.use(registration: "phone")
    restarted.update(catalog: catalog)
    XCTAssertTrue(restarted.reading.isEmpty)
    let fresh = ProjectAnswer(question: try XCTUnwrap(keeper.question?.id), reading: ["A"])
    XCTAssertEqual(keeper.receive(fresh), .saved)
    XCTAssertFalse(held)
    XCTAssertTrue(keeper.confirm(project: "A", registration: binding))
    XCTAssertTrue(held)
  }

  func testUnsavedStopSurvivesTemporaryDisconnectOnlyForThisRegistration() throws {
    let q = try XCTUnwrap(keeper.question)
    let stop = ProjectAnswer(question: q.id, reading: [])
    try withoutWrites { XCTAssertEqual(keeper.receive(stop), .notSaved) }
    keeper.use(registration: nil)
    XCTAssertNil(keeper.question)
    XCTAssertNil(keeper.receipt)
    keeper.use(registration: "phone")
    keeper.update(catalog: catalog)
    XCTAssertTrue(keeper.choiceUnsaved)
    XCTAssertEqual(keeper.receipt, SharingReceipt(id: stop.id, saved: false))
    XCTAssertEqual(keeper.receive(.init(question: q.id, reading: ["A"])), .stale)
    XCTAssertTrue(keeper.reading.isEmpty)
    keeper.use(registration: "other")
    XCTAssertNil(keeper.receipt)
    XCTAssertFalse(keeper.choiceUnsaved)
    XCTAssertTrue(keeper.reading.isEmpty)
  }

  func testFailedAdditionDoesNotRevokeRetainedProjectOrGrantNewOne() throws {
    let answer = ProjectAnswer(question: try XCTUnwrap(keeper.question?.id), reading: ["A", "B"])
    try withoutWrites {
      XCTAssertEqual(keeper.receive(answer), .notSaved)
      XCTAssertEqual(keeper.reading, ["A"])
      XCTAssertTrue(held)
      XCTAssertEqual(calls(), 1)
    }
    XCTAssertEqual(keeper.receive(answer), .notSaved)
    XCTAssertEqual(keeper.reading, ["A"])
    let saved = try store.saved(for: "phone")
    let extra = ProjectCatalog.Entry(project: .init(id: "C", name: "C"), folder: folder.path,
                                     repoId: "repo-C", remote: "github.com/example/c")
    keeper.update(catalog: catalog + [extra])
    XCTAssertEqual(try store.saved(for: "phone"), saved)
    XCTAssertEqual(keeper.reading, ["A"])
    let retry = ProjectAnswer(question: try XCTUnwrap(keeper.question?.id), reading: ["A", "B"])
    XCTAssertEqual(keeper.receive(retry), .saved)
    XCTAssertEqual(calls(), 2)
    XCTAssertFalse(keeper.choiceUnsaved)
  }

  func testSuccessfulStopAlsoRejectsAnUnseenOldAnswer() throws {
    let q = try XCTUnwrap(keeper.question)
    XCTAssertEqual(keeper.receive(.init(question: q.id, reading: [])), .saved)
    XCTAssertEqual(keeper.receive(.init(question: q.id, reading: ["A"])), .stale)
    XCTAssertFalse(held)
    XCTAssertEqual(calls(), 0)
    let legacy = ProjectQuestion(id: q.id, projects: q.projects, reading: q.reading, asking: q.asking)
    XCTAssertNil(try JSONDecoder().decode(ProjectQuestion.self, from: JSONEncoder().encode(legacy)).unsaved)
  }

  private final class CollectorProbe: ProjectRegistrationReader, @unchecked Sendable {
    let folder: String
    let cancel: Bool
    var calls: [String] = []

    init(_ folder: String, cancel: Bool = false) {
      self.folder = folder
      self.cancel = cancel
    }

    func registration(_ request: OrcaWorkspaces.RegistrationQuery) -> Data? {
      let repo = request.arguments.first == "repo"
      calls.append(repo ? "repo" : "setup")
      let result: [String: Any] = repo
        ? ["repo": ["id": "repo-A", "path": folder, "kind": "git",
                    "gitRemoteIdentity": ["canonicalKey": "github.com/example/a"]]]
        : ["setups": [["id": "setup", "repoId": "repo-A", "projectId": "github:example/a",
                       "hostId": "local", "kind": "git", "setupState": "ready", "path": folder]]]
      return try? JSONSerialization.data(withJSONObject: ["ok": true, "result": result])
    }

    func run(_ command: ReadCommand) -> Data? {
      calls.append(command.source.rawValue)
      if command.source == .orca { return Data(#"{"ok":true,"result":{"worktrees":[]}}"#.utf8) }
      if cancel { withUnsafeCurrentTask { $0?.cancel() } }
      return Data(["deadbeef", "1699999999", "test", "test", "", ""].joined(separator: "\u{1f}").utf8)
    }
  }

  func testCancelledAndLateCollectionAndNextRead() async throws {
    let entries = catalog
    let time = now
    let key = binding
    let current = keeper!
    let generation = current.generation
    let cancelling = CollectorProbe(entries[0].folder, cancel: true)
    let cancelled = await Task {
      await ActivityCollector.collectRegistered(entries, until: time, runner: cancelling,
        confirm: { id, registration in id == "A" && registration == key },
        stillReads: { current.reading.contains($0) })
    }.value
    XCTAssertEqual(cancelling.calls, ["repo", "setup", "orca", "git"])
    XCTAssertTrue(cancelled.isEmpty)
    let probe = CollectorProbe(entries[0].folder)
    let rows = await ActivityCollector.collectRegistered(entries, until: time, runner: probe,
      confirm: { id, registration in id == "A" && registration == key },
      stillReads: { current.reading.contains($0) })
    let summary = try XCTUnwrap(rows.first?.1)
    let text = try XCTUnwrap(summary.line(project: "A"))
    var fresh = UserMemoryKeeper(store: .init(folder: folder.appendingPathComponent("unused")))
    fresh.use(registration: "phone")
    try withoutWrites { XCTAssertFalse(keeper.choose(reading: [])) }
    XCTAssertFalse(keeper.accepts(generation))
    XCTAssertEqual(fresh.observe(.activity(project: "A"), text: text, evidence: summary.evidence,
                                 project: "A", at: time, projects: keeper), 0)
    XCTAssertNil(fresh.view(projects: keeper)?.card)
    let stopped = keeper!
    let next = CollectorProbe(entries[0].folder)
    let later = await ActivityCollector.collectRegistered(entries, until: time, runner: next,
      confirm: { id, registration in id == "A" && registration == key },
      stillReads: { stopped.reading.contains($0) })
    XCTAssertTrue(later.isEmpty)
    XCTAssertTrue(next.calls.isEmpty)
  }
}
