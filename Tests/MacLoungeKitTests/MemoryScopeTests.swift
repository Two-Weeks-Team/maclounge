import Foundation
import XCTest
@testable import MacLoungeKit

final class MemoryScopeTests: XCTestCase {
  let now = Date(timeIntervalSince1970: 1_700_000_000)
  let path = "/synthetic/same"
  var id: String { ReadableProject.id(path: path) }
  var projects: ProjectReadingKeeper!
  var memory: UserMemoryKeeper!
  var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    start()
  }

  func start(_ registration: String = "phone") {
    projects?.finish()
    projects = ProjectReadingKeeper(store: .init(folder: folder))
    memory = UserMemoryKeeper(store: .init(folder: folder))
    projects.use(registration: registration)
    memory.use(registration: registration)
  }

  func catalog(_ repo: String, name: String = "Same", remote: String = "github.com/example/secret") {
    let project = ReadableProject(id: id, name: name)
    projects.update(catalog: [.init(project: project, folder: path, repoId: repo, remote: remote)])
  }

  func choose() throws {
    let question = try XCTUnwrap(projects.question)
    XCTAssertEqual(projects.receive(.init(question: question.id, reading: [id])), .saved)
  }

  func bind(_ repo: String, setup: String = "instance", project: String = "github:example/secret") -> Bool {
    let binding = OrcaWorkspaces.Binding(repoId: repo, projectId: project, setupId: setup)
    return projects.confirm(project: id, registration: binding.registrationKey)
  }

  func select(_ repo: String) throws {
    catalog(repo)
    XCTAssertTrue(projects.reading.isEmpty)
    try choose()
    XCTAssertTrue(bind(repo))
  }

  @discardableResult
  func read(_ ref: String) -> Int {
    let evidence = Evidence(id: ref, source: .git, at: now.addingTimeInterval(-30), actor: .unknown)
    let summary = ActivitySummary([evidence], window: .last14Days(until: now))
    let text = summary.line(project: projects.projects[0].name)!
    return memory.observe(.activity(project: id), text: text, evidence: summary.evidence, project: id, at: now, projects: projects)
  }

  var held: ActivityHold {
    let usable = memory.usable(projects: projects)
    return ActivityHold.evaluate(project: id, name: "Same", usable: usable, window: .last14Days(until: now))
  }

  var view: MemoryView? { memory.view(projects: projects) }

  func answer(_ line: MemoryEntry, _ action: MemoryAnswer.Action) -> UserMemoryKeeper.Outcome {
    memory.receive(.init(line: line.id, revision: line.revision, action: action, text: "Edited"), at: now, projects: projects)
  }

  func testReplacementAfterDecision() throws {
    for action in [MemoryAnswer.Action.confirm, .correct, .delete] {
      folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      start()
      try select("repo-a")
      XCTAssertEqual(read("A1"), 1)
      let first = try XCTUnwrap(view?.card)
      XCTAssertEqual(answer(first, action), .saved)
      XCTAssertEqual(held.held, action == .confirm)
      try select("repo-b")
      let added = read("B1")
      XCTAssertFalse(held.held)
      XCTAssertTrue(held.evidence.isEmpty)
      XCTAssertEqual(added, 1)
      XCTAssertNotNil(view?.card)
      XCTAssertNotEqual(view?.card?.id, first.id)
    }
  }

  func testRestartRenameAndReconfirmation() throws {
    try select("repo-a")
    XCTAssertEqual(read("A"), 1)
    let card = try XCTUnwrap(view?.card)
    XCTAssertEqual(answer(card, .confirm), .saved)
    start()
    catalog("repo-a", name: "New display name")
    XCTAssertTrue(projects.reading.contains(id))
    XCTAssertFalse(held.held)
    XCTAssertEqual(read("unverified"), 0)
    XCTAssertTrue(bind("repo-a"))
    XCTAssertEqual(held.evidence.map(\.id), ["A"])
    XCTAssertEqual(view?.kept.first?.id, card.id)
    XCTAssertEqual(read("more"), 0)
    XCTAssertTrue(projects.choose(reading: []))
    XCTAssertFalse(held.held)
    XCTAssertEqual(read("off"), 0)
    XCTAssertEqual(view?.kept.count, 1)
    try choose()
    XCTAssertFalse(held.held)
    XCTAssertTrue(bind("repo-a"))
    XCTAssertTrue(held.held)
    XCTAssertEqual(read("fresh"), 0)
  }

  func testOnlyTheMatchingPendingCardCanBeConfirmed() throws {
    try select("repo-a")
    XCTAssertEqual(read("A"), 1)
    let a = try XCTUnwrap(view?.card)
    try select("repo-b")
    XCTAssertNil(view?.card)
    XCTAssertEqual(read("B"), 1)
    let b = try XCTUnwrap(view?.card)
    XCTAssertNotEqual(b.id, a.id)
    XCTAssertEqual(answer(a, .confirm), .ignored)
    XCTAssertEqual(answer(a, .correct), .ignored)
    XCTAssertEqual(answer(b, .confirm), .saved)
    XCTAssertEqual(held.evidence.map(\.id), ["B"])
    try select("repo-a")
    XCTAssertFalse(held.held)
    XCTAssertEqual(view?.card, a)
    XCTAssertTrue(projects.choose(reading: []))
    XCTAssertNil(view?.card)
    XCTAssertEqual(answer(a, .confirm), .ignored)
    XCTAssertEqual(answer(try XCTUnwrap(view?.kept.first), .delete), .saved)
    XCTAssertEqual(view?.deleted.first?.id, b.id)
  }

  func testCorrectionDeletionAndExplicitOfferStayWithTheirSetup() throws {
    try select("repo-a")
    XCTAssertEqual(read("A"), 1)
    let a = try XCTUnwrap(view?.card)
    XCTAssertEqual(answer(a, .correct), .saved)
    try select("repo-b")
    XCTAssertEqual(read("B"), 1)
    let b = try XCTUnwrap(view?.card)
    XCTAssertEqual(answer(b, .delete), .saved)
    start()
    catalog("repo-b", name: "Renamed")
    XCTAssertTrue(bind("repo-b"))
    XCTAssertEqual(read("B2"), 0)
    try select("repo-a")
    XCTAssertEqual(read("A2"), 0)
    XCTAssertFalse(held.held)
    XCTAssertEqual(view?.kept.first?.text, "Edited")
    XCTAssertEqual(view?.kept.first?.id, a.id)
    XCTAssertEqual(answer(try XCTUnwrap(view?.deleted.first), .suggestAgain), .saved)
    XCTAssertEqual(read("A3"), 0)
    try select("repo-b")
    XCTAssertEqual(read("B3"), 1)
    XCTAssertEqual(view?.card?.id, b.id)
    XCTAssertEqual(read("B4"), 0)
    XCTAssertEqual(answer(b, .confirm), .ignored)
    XCTAssertEqual(answer(try XCTUnwrap(view?.card), .confirm), .saved)
    XCTAssertEqual(held.evidence.map(\.id), ["B3"])
  }

  func testSameRepositoryNewSetupOrRemoteRequiresANewLine() throws {
    try select("repo-a")
    XCTAssertEqual(read("A"), 1)
    XCTAssertEqual(answer(try XCTUnwrap(view?.card), .confirm), .saved)
    XCTAssertFalse(bind("repo-a", setup: "second"))
    XCTAssertFalse(held.held)
    try choose()
    XCTAssertTrue(bind("repo-a", setup: "second"))
    XCTAssertFalse(held.held)
    XCTAssertEqual(read("new setup"), 1)
    XCTAssertEqual(answer(try XCTUnwrap(view?.card), .delete), .saved)
    catalog("repo-a", remote: "github.com/example/other")
    XCTAssertTrue(projects.reading.isEmpty)
    try choose()
    XCTAssertTrue(bind("repo-a", setup: "second", project: "github:example/other"))
    XCTAssertFalse(held.held)
    XCTAssertEqual(read("new remote"), 1)
    XCTAssertEqual(memory.lines.count, 3)
  }

  func testUnboundHistoryCannotAssertActivityAndDirectDecisionsSurvive() throws {
    let ref = Evidence(id: "old", source: .git, at: now.addingTimeInterval(-1), actor: .unknown)
    memory.observe(.activity(project: id), text: "old", evidence: [ref], project: id, at: now)
    let a = try XCTUnwrap(memory.view?.card)
    XCTAssertEqual(memory.receive(.init(line: a.id, revision: 1, action: .confirm), at: now), .saved)
    let decision = Evidence(id: "manual", source: .maclounge, at: now.addingTimeInterval(-1), actor: .human)
    memory.observe(.decisions(target: id), text: "direct", evidence: [decision], project: nil, at: now)
    XCTAssertEqual(answer(try XCTUnwrap(view?.card), .confirm), .saved)
    start()
    try select("repo-b")
    XCTAssertFalse(held.held)
    XCTAssertEqual(memory.usable(projects: projects).map(\.shown), ["direct"])
    XCTAssertEqual(read("B"), 1)
    XCTAssertEqual(view?.kept.map(\.text), ["old", "direct"])
    XCTAssertEqual(answer(try XCTUnwrap(view?.card), .confirm), .saved)
    XCTAssertEqual(held.evidence.map(\.id), ["B"])
    XCTAssertTrue(projects.choose(reading: []))
    XCTAssertEqual(memory.usable(projects: projects).map(\.shown), ["direct"])
  }

  func testLegacyDeletionNeedsExplicitNewEvidenceAndOnlyOneOffer() throws {
    let ref = Evidence(id: "old", source: .git, at: now.addingTimeInterval(-1))
    memory.observe(.activity(project: id), text: "old", evidence: [ref], project: id, at: now)
    let old = try XCTUnwrap(memory.view?.card)
    XCTAssertEqual(memory.receive(.init(line: old.id, revision: 1, action: .delete), at: now), .saved)
    start()
    try select("repo-a")
    XCTAssertEqual(read("new"), 0)
    let deleted = try XCTUnwrap(view?.deleted.first)
    XCTAssertEqual(answer(deleted, .suggestAgain), .saved)
    XCTAssertEqual(read("fresh"), 1)
    XCTAssertEqual(read("again"), 0)
    XCTAssertEqual(view?.deleted.first?.suggestAgain, false)
    XCTAssertNotEqual(view?.card?.id, old.id)
    XCTAssertEqual(memory.lines.first(where: { $0.id == old.id })?.evidence, [])
    start()
    try select("repo-b")
    XCTAssertEqual(read("another"), 0)
  }

  func testLegacyCorrectionSurvivesWithoutSupplyingAnActivityHold() throws {
    let ref = Evidence(id: "old", source: .git, at: now.addingTimeInterval(-1))
    memory.observe(.activity(project: id), text: "old", evidence: [ref], project: id, at: now)
    let old = try XCTUnwrap(memory.view?.card)
    let edit = MemoryAnswer(line: old.id, revision: 1, action: .correct, text: "My sentence")
    XCTAssertEqual(memory.receive(edit, at: now), .saved)
    start()
    try select("repo-a")
    XCTAssertFalse(held.held)
    XCTAssertEqual(read("new"), 0)
    XCTAssertEqual(view?.kept.first?.text, "My sentence")
    XCTAssertEqual(view?.kept.first?.id, old.id)
  }

  func testFolderAloneCannotActivateAScopedLine() throws {
    try select("repo-a")
    XCTAssertEqual(read("A"), 1)
    let entry = try XCTUnwrap(view?.card)
    XCTAssertNil(memory.card)
    XCTAssertNil(memory.view?.card)
    let answer = MemoryAnswer(line: entry.id, revision: entry.revision, action: .confirm)
    XCTAssertEqual(memory.receive(answer, at: now), .ignored)
    XCTAssertEqual(memory.receive(answer, at: now, projects: projects), .saved)
    XCTAssertTrue(memory.usable(reading: [id]).isEmpty)
    XCTAssertTrue(held.held)
  }

  func testNoScopeOnPhoneAndNoUseByAnotherRegistration() throws {
    try select("repo-a")
    XCTAssertEqual(read("private-ref"), 1)
    let metrics = Metrics(cpuPercent: nil, memoryUsed: nil, memoryTotal: 1, diskFree: nil)
    let poll = MacPoll(metrics: metrics, receipt: nil, projectQuestion: projects.question, memory: view).fittingRoom()
    XCTAssertEqual(poll.memory?.card?.id, view?.card?.id)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let payload = try encoder.encode(poll)
    let stored = try Data(contentsOf: folder.appendingPathComponent(UserMemoryStore.fileName))
    for token in [path, "repo-a", "github.com", "example/secret", "instance", "github:"] {
      XCTAssertNil(payload.range(of: Data(token.utf8)))
      XCTAssertNil(stored.range(of: Data(token.utf8)))
    }
    let scope = try XCTUnwrap(projects.activityScope(for: id, registration: "phone"))
    for token in [scope, "activityScope", "private-ref"] { XCTAssertNil(payload.range(of: Data(token.utf8))) }
    XCTAssertNotNil(stored.range(of: Data(scope.utf8)))
    XCTAssertEqual(answer(try XCTUnwrap(view?.card), .confirm), .saved)
    memory.use(registration: "other")
    XCTAssertFalse(held.held)
    XCTAssertEqual(read("wrong phone"), 0)
    XCTAssertTrue(memory.lines.isEmpty)
    start()
    catalog("repo-a")
    XCTAssertTrue(bind("repo-a"))
    XCTAssertEqual(held.evidence.map(\.id), ["private-ref"])
  }
}
