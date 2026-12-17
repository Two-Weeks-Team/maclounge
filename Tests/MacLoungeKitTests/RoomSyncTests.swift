import XCTest

@testable import MacLoungeKit

final class RoomSyncTests: XCTestCase {
  private let info = RoomInfo(
    goals: [RoomInfo.Goal(key: "k1", title: "제안서 PDF", revision: 1, followed: true)], tasks: [])
  private let to = RoomAddress(goal: "k1", revision: 1)

  private func line(_ seq: Int, _ text: String = "", author: String = "ChatGPT") -> RoomLine {
    RoomLine(seq: seq, author: author, text: text.isEmpty ? "줄 \(seq)" : text)
  }

  /// Polls until the phone holds everything, the way the devices exchange one frame per poll.
  /// Returns the posts the Mac forwarded on the way.
  @discardableResult
  private func sync(_ mac: inout RoomOutbox, _ phone: inout RoomInbox, limit: Int = 100) -> [String] {
    var polls = 0
    var posts: [String] = []
    while polls < limit, let frame = mac.next() {
      phone.apply(frame)
      if let reply = phone.reply(), let post = mac.receive(reply) { posts.append(post.messageID ?? "") }
      polls += 1
    }
    return posts
  }

  func testAPhoneGetsTheRecentLinesAndThenEveryNewOne() {
    var mac = RoomOutbox(sessionID: "s1")
    for seq in 1...50 { mac.add(roomID: "r", name: "제안서", line: line(seq)) }
    var phone = RoomInbox()
    sync(&mac, &phone)
    let room = try! XCTUnwrap(phone.rooms.first)
    XCTAssertEqual(room.name, "제안서")
    XCTAssertEqual(room.lines.map(\.seq), Array(21...50), "a new phone starts from the recent lines")
    mac.add(roomID: "r", name: "제안서", line: line(51, "새 답", author: "Claude"))
    sync(&mac, &phone)
    XCTAssertEqual(phone.rooms.first?.lines.last?.text, "새 답")
    XCTAssertNil(mac.next(), "nothing left once the phone confirmed")
  }

  func testLinesOutOfOrderAndRepeatsLandInOrderOnce() {
    var phone = RoomInbox()
    phone.apply(RoomFrame(sessionID: "s", kind: .snapshot, roomID: "r", name: "방", base: 3, lines: []))
    for seq in [4, 6, 5, 6, 4] {
      phone.apply(RoomFrame(sessionID: "s", kind: .delta, roomID: "r", lines: [line(seq)]))
    }
    XCTAssertEqual(phone.rooms.first?.lines.map(\.seq), [4, 5, 6])
    XCTAssertEqual(phone.reply()?.acks?["r"], 6)
  }

  func testAGapIsNotConfirmedSoTheMacSendsItAgain() {
    var mac = RoomOutbox(sessionID: "s")
    for seq in 1...3 { mac.add(roomID: "r", name: "방", line: line(seq)) }
    var phone = RoomInbox()
    phone.apply(mac.next()!)
    _ = mac.receive(phone.reply()!)
    mac.add(roomID: "r", name: "방", line: line(4))
    mac.add(roomID: "r", name: "방", line: line(5))
    // Line 4 is lost on the way; only 5 arrives.
    phone.apply(RoomFrame(sessionID: "s", kind: .delta, roomID: "r", lines: [line(5)]))
    XCTAssertEqual(phone.reply()?.acks?["r"], 3)
    _ = mac.receive(phone.reply()!)
    XCTAssertEqual(mac.next()?.lines?.first?.seq, 4)
    sync(&mac, &phone)
    XCTAssertEqual(phone.rooms.first?.lines.map(\.seq), [1, 2, 3, 4, 5])
  }

  func testALongAnswerIsShownOnlyWholeAndChecked() throws {
    let long = String(repeating: "가나다라마바사아자차카타파하 ", count: 300)  // About 12,600 bytes.
    var mac = RoomOutbox(sessionID: "s")
    mac.add(roomID: "r", name: "방", line: line(1))
    mac.add(roomID: "r", name: "방", line: RoomLine(seq: 2, author: "Claude", text: long, label: "중계"))
    var phone = RoomInbox()
    var sizes: [Int] = []
    while let frame = mac.next() {
      sizes.append(try JSONEncoder().encode(frame).count)
      // Every frame shows nothing half-arrived.
      phone.apply(frame)
      XCTAssertTrue(phone.rooms.first!.lines.allSatisfy { $0.seq != 2 || $0.text == long })
      _ = mac.receive(phone.reply()!)
    }
    XCTAssertEqual(phone.rooms.first?.lines.last?.text, long)
    XCTAssertEqual(phone.rooms.first?.lines.last?.label, "중계")
    XCTAssertLessThan(sizes.max()!, 4_096, "each frame leaves room in the 16 KiB poll")

    // A piece that does not add up is dropped, and the line is not shown.
    var other = RoomInbox()
    other.apply(RoomFrame(sessionID: "s", kind: .snapshot, roomID: "r", name: "방", base: 0, lines: []))
    let pieces = RoomLine(seq: 1, author: "Claude", text: long).pieces()
    for (i, piece) in pieces.enumerated() {
      let sent = i == 1
        ? RoomLine(seq: 1, author: "Claude", text: "바뀐 조각", part: 1, parts: piece.parts, sha256: piece.sha256) : piece
      other.apply(RoomFrame(sessionID: "s", kind: .delta, roomID: "r", lines: [sent]))
    }
    XCTAssertEqual(other.rooms.first?.lines, [])
    XCTAssertEqual(other.reply()?.acks?["r"], 0)
  }

  func testAWritePostsOnceAndClearsWhenConfirmed() {
    var mac = RoomOutbox(sessionID: "s")
    mac.add(roomID: "r", name: "방", line: line(1))
    mac.update(roomID: "r", name: "방", info: info)
    var phone = RoomInbox()
    sync(&mac, &phone)
    XCTAssertEqual(phone.rooms.first?.info?.preselected, "k1")
    XCTAssertTrue(phone.write("  영문으로 3줄만  ", in: "r", to: to, id: "p1"))
    XCTAssertFalse(phone.write("없는 방", in: "x", to: to, id: "p2"))
    XCTAssertFalse(phone.write("고르지 않음", in: "r", to: nil, id: "p3"))
    XCTAssertFalse(phone.write("없는 약속", in: "r", to: RoomAddress(goal: "k9", revision: 1), id: "p4"))
    XCTAssertFalse(phone.write("지난 판본", in: "r", to: RoomAddress(goal: "k1", revision: 0), id: "p5"))
    XCTAssertEqual(phone.pending, 1)
    let post = phone.reply()!
    XCTAssertEqual(post.kind, .post)
    XCTAssertEqual(mac.receive(post)?.text, "영문으로 3줄만")
    XCTAssertEqual(post.address, to)
    XCTAssertNil(mac.receive(post), "the same post is forwarded once")
    phone.apply(mac.next()!)
    XCTAssertEqual(phone.pending, 0)
  }

  func testAnotherMacRunStartsTheCopyOverAndKeepsUnsentWrites() {
    var first = RoomOutbox(sessionID: "s1")
    first.add(roomID: "r", name: "방", line: line(1))
    first.update(roomID: "r", name: "방", info: info)
    var phone = RoomInbox()
    sync(&first, &phone)
    phone.write("보내기 전", in: "r", to: to, id: "p1")
    var second = RoomOutbox(sessionID: "s2")
    second.add(roomID: "r", name: "방", line: line(1))
    second.update(roomID: "r", name: "방", info: info)
    // A frame from the first run is not taken by the second.
    XCTAssertNil(second.receive(phone.reply()!))
    XCTAssertEqual(sync(&second, &phone), ["p1"], "the unsent write goes once under the new run")
    XCTAssertEqual(phone.sessionID, "s2")
    XCTAssertEqual(phone.rooms.first?.lines.map(\.seq), [1])
    XCTAssertEqual(phone.pending, 0)
  }

  func testOnlyDevicesThatBothSayRooms2UseIt() {
    XCTAssertFalse(RoomSync.supported(nil))
    XCTAssertFalse(RoomSync.supported(["rooms/1"]))
    XCTAssertTrue(RoomSync.supported(["rooms/2"]))
  }

  func testTaskStatesReachThePhoneEvenWithoutNewLines() {
    var mac = RoomOutbox(sessionID: "s")
    mac.add(roomID: "r", name: "방", line: line(1))
    var phone = RoomInbox()
    sync(&mac, &phone)
    let waiting = RoomInfo(
      goals: info.goals,
      tasks: [RoomInfo.Task(id: "a1", app: "ChatGPT", goal: "제안서 PDF", revision: 1, state: "직접 전달 대기", next: "전달문 복사")])
    mac.update(roomID: "r", name: "방", info: waiting)
    sync(&mac, &phone)
    XCTAssertEqual(phone.rooms.first?.info?.tasks.first?.state, "직접 전달 대기")
    XCTAssertNil(mac.next(), "the same info is not sent again once confirmed")
    let answered = RoomInfo(
      goals: info.goals,
      tasks: [RoomInfo.Task(id: "a1", app: "ChatGPT", goal: "제안서 PDF", revision: 1, state: "답변 도착", next: "")])
    mac.update(roomID: "r", name: "방", info: answered)
    sync(&mac, &phone)
    XCTAssertEqual(phone.rooms.first?.info?.tasks.first?.state, "답변 도착")
  }

  func testSeveralFollowedPromisesPreselectNothing() {
    let two = RoomInfo(
      goals: [
        RoomInfo.Goal(key: "k1", title: "A", revision: 1, followed: true),
        RoomInfo.Goal(key: "k2", title: "B", revision: 2, followed: true),
      ], tasks: [])
    XCTAssertNil(two.preselected)
  }

  func testARoomFrameNeverPushesAPollPastTheWire() throws {
    let metrics = Metrics(cpuPercent: 10, memoryUsed: 1, memoryTotal: 2, diskFree: nil)
    let small = RoomFrame(sessionID: "s", kind: .delta, roomID: "r", lines: [line(1)])
    XCTAssertEqual(MacPoll(metrics: metrics, receipt: nil, room: small).fittingRoom().room, small)
    let huge = RoomFrame(
      sessionID: "s", kind: .delta, roomID: "r", lines: [line(1, String(repeating: "가", count: 5_000))])
    let fitted = MacPoll(metrics: metrics, receipt: nil, roomCapabilities: [RoomSync.capability], room: huge).fittingRoom()
    XCTAssertNil(fitted.room)
    XCTAssertEqual(fitted.roomCapabilities, [RoomSync.capability])
    XCTAssertEqual(fitted.metrics, metrics)
    // A poll from an app that predates rooms still reads, and a frame from a newer app never drops the readings.
    let old = try JSONDecoder().decode(MacPoll.self, from: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil)))
    XCTAssertNil(old.room)
    var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(MacPoll(metrics: metrics, receipt: nil)))
      as! [String: Any]
    json["room"] = ["v": 3, "kind": "future"]
    let newer = try JSONDecoder().decode(MacPoll.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertEqual(newer.metrics, metrics)
    XCTAssertNil(newer.room)
  }

  func testAPhoneThatRelaunchedGetsTheRoomAgain() {
    var mac = RoomOutbox(sessionID: "s")
    for seq in 1...3 { mac.add(roomID: "r", name: "방", line: line(seq)) }
    var phone = RoomInbox()
    sync(&mac, &phone)
    XCTAssertNil(mac.next())
    var relaunched = RoomInbox()
    // Each poll carries the phone's reply; a phone with nothing says so.
    XCTAssertNil(mac.receive(relaunched.reply()!))
    sync(&mac, &relaunched)
    XCTAssertEqual(relaunched.rooms.first?.lines.map(\.seq), [1, 2, 3])
  }

  func testManyPromisesStillReachThePhoneAndOtherRoomsKeepMoving() {
    let metrics = Metrics(cpuPercent: 10, memoryUsed: 1, memoryTotal: 2, diskFree: nil)
    var mac = RoomOutbox(sessionID: "s")
    let goals = (1...100).map {
      RoomInfo.Goal(
        key: "calendar:google:work:promise/slot\($0)#calendar.ended", title: "고객 제안 회의 시안 검토 및 기한 확인 \($0)",
        revision: 1, followed: $0 == 7)
    }
    mac.update(roomID: "A", name: "업무", info: RoomInfo(goals: goals, tasks: []))
    mac.add(roomID: "A", name: "업무", line: line(1, "첫 메시지"))
    mac.add(roomID: "B", name: "다른 방", line: line(1, "둘째 메시지"))
    var phone = RoomInbox()
    var dropped = 0
    for _ in 0..<10 {
      if let next = mac.next() {
        let poll = MacPoll(metrics: metrics, receipt: nil, roomCapabilities: [RoomSync.capability], room: next)
        if let frame = poll.fittingRoom().room { phone.apply(frame) } else { dropped += 1 }
      }
      if let reply = phone.reply() { _ = mac.receive(reply) }
    }
    XCTAssertEqual(dropped, 0)
    XCTAssertEqual(Set(phone.rooms.map(\.id)), ["A", "B"])
    let info = phone.rooms.first { $0.id == "A" }?.info
    XCTAssertTrue(info?.goals.contains { $0.followed } == true, "the followed promise is kept")
    XCTAssertEqual((info?.goals.count ?? 0) + (info?.more ?? 0), 100, "the phone knows how many were left out")
  }

  func testAChangedRevisionAsksForANewChoice() {
    let v1 = RoomInfo(goals: [RoomInfo.Goal(key: "k1", title: "제안", revision: 1, followed: true)], tasks: [])
    let v2 = RoomInfo(goals: [RoomInfo.Goal(key: "k1", title: "제안", revision: 2, followed: true)], tasks: [])
    XCTAssertEqual(v1.address("k1"), RoomAddress(goal: "k1", revision: 1))
    XCTAssertEqual(v2.address("k1")?.revision, 2)
    XCTAssertNil(v2.address("k9"))
  }

  func testThePhoneCopiesAHandoffCarriesBackAnAnswerAndStopsATaskOnce() throws {
    var mac = RoomOutbox(sessionID: "s")
    let waiting = RoomInfo.Task(id: "a1", app: "Claude", goal: "제안서", revision: 2, state: "직접 전달 대기", next: "전달문 복사")
    mac.update(roomID: "r", name: "방", info: RoomInfo(goals: [], tasks: [waiting]))
    var phone = RoomInbox()
    phone.apply(try XCTUnwrap(mac.next()))
    // Only the step the task's state allows is queued.
    XCTAssertFalse(phone.act(.paste, on: "a1", in: "r", text: "답"))
    XCTAssertFalse(phone.act(.handoff, on: "nope", in: "r"))
    XCTAssertTrue(phone.act(.handoff, on: "a1", in: "r", id: "h1"))
    XCTAssertFalse(phone.act(.handoff, on: "a1", in: "r"), "one request at a time")
    let ask = try XCTUnwrap(phone.reply())
    XCTAssertEqual(ask.kind, .task)
    let taken = try XCTUnwrap(mac.receive(ask))
    XCTAssertEqual(taken.action, .handoff)
    XCTAssertNil(mac.receive(ask), "a resend acts once")
    // The host answers; the text goes before lines, until the phone holds it.
    mac.add(roomID: "r", name: "방", line: RoomLine(seq: 1, author: "라운지", text: "줄"))
    mac.handoff(roomID: "r", task: "a1", text: "[Claude에게] 초안")
    let sent = try XCTUnwrap(mac.next())
    XCTAssertEqual(sent.kind, .handoff)
    XCTAssertEqual(sent.confirmed, ["h1"])
    phone.apply(sent)
    XCTAssertEqual(phone.handoffs["a1"], .some("[Claude에게] 초안"))
    XCTAssertEqual(phone.pending, 0)
    _ = mac.receive(try XCTUnwrap(phone.reply()))
    XCTAssertNotEqual(mac.next()?.kind, .handoff, "the phone holds it")
    // A handoff too long for a frame arrives as none.
    mac.handoff(roomID: "r", task: "a1", text: String(repeating: "가", count: 3_000))
    XCTAssertNil(try XCTUnwrap(mac.next()).text)

    let carrying = RoomInfo.Task(id: "a1", app: "Claude", goal: "제안서", revision: 2, state: "사용자 전달 중", next: "답 붙여넣기 또는 중단")
    mac.update(roomID: "r", name: "방", info: RoomInfo(goals: [], tasks: [carrying]))
    // The phone takes the long handoff's notice and the new state, confirming each, as polls do.
    for _ in 0..<4 {
      guard let f = mac.next() else { break }
      phone.apply(f)
      _ = mac.receive(try XCTUnwrap(phone.reply()))
    }
    XCTAssertEqual(phone.handoffs["a1"], .some(nil))
    XCTAssertEqual(phone.rooms.first?.info?.tasks.first?.next, "답 붙여넣기 또는 중단")
    XCTAssertFalse(phone.act(.paste, on: "a1", in: "r", text: "  "))
    XCTAssertTrue(phone.act(.paste, on: "a1", in: "r", text: "초안입니다", id: "p1"))
    XCTAssertTrue(phone.act(.stop, on: "a1", in: "r", id: "s1"))
    let paste = try XCTUnwrap(mac.receive(try XCTUnwrap(phone.reply())))
    XCTAssertEqual(paste.action, .paste)
    XCTAssertEqual(paste.text, "초안입니다")
  }

  func testAReplacedLedgerLeavesNoEarlierRoomOrStepBehind() throws {
    let carrying = RoomInfo.Task(
      id: "a1", app: "Claude", goal: "제안서", revision: 1, state: "사용자 전달 중", next: "답 붙여넣기 또는 중단")
    var first = RoomOutbox(sessionID: "s1")
    first.add(roomID: "r", name: "방", line: line(1))
    first.update(roomID: "r", name: "방", info: RoomInfo(goals: info.goals, tasks: [carrying]))
    first.add(roomID: "old", name: "지난 방", line: line(1))
    var phone = RoomInbox()
    sync(&first, &phone)
    // Written on the earlier ledger's room, and not yet taken when the host's ledger is replaced.
    XCTAssertTrue(phone.write("17일로 해 주세요", in: "r", to: to, id: "p1"))
    XCTAssertTrue(phone.act(.paste, on: "a1", in: "r", text: "초안입니다", id: "t1"))
    // The Mac starts a new run of the outbox, and the host sends this ledger's room: the promise moved on, and the
    // task is back to its handoff. The earlier ledger's other room is not in it.
    var second = RoomOutbox(sessionID: "s2")
    let restored = RoomInfo(
      goals: [RoomInfo.Goal(key: "k1", title: "제안서 PDF", revision: 2, followed: true)],
      tasks: [RoomInfo.Task(id: "a1", app: "Claude", goal: "제안서", revision: 2, state: "직접 전달 대기", next: "전달문 복사")])
    second.add(roomID: "r", name: "방", line: line(1))
    second.update(roomID: "r", name: "방", info: restored)
    // Even sent before the phone holds the new room, the Mac takes neither.
    let early = try XCTUnwrap(phone.reply())
    XCTAssertNil(second.receive(RoomFrame(
      sessionID: "s2", kind: early.kind, roomID: early.roomID, messageID: early.messageID, text: early.text,
      address: early.address, taskID: early.taskID, action: early.action)))
    XCTAssertEqual(sync(&second, &phone), [], "nothing decided on the earlier room goes to the new ledger")
    XCTAssertEqual(phone.pending, 0)
    XCTAssertFalse(phone.sending(.paste, on: "a1"))
    XCTAssertEqual(phone.rooms.map(\.id), ["r"], "the earlier ledger's other room is gone from the phone")
    XCTAssertEqual(second.rooms.map(\.id), ["r"])
  }

  func testAnEmptyNewLedgerEmptiesThePhoneAndWhatItWrote() {
    var first = RoomOutbox(sessionID: "s1")
    first.add(roomID: "r", name: "방", line: line(1, "17일 초안"))
    first.update(roomID: "r", name: "방", info: info)
    var phone = RoomInbox()
    sync(&first, &phone)
    XCTAssertTrue(phone.write("17일로 해 주세요", in: "r", to: to, id: "p1"))
    // The host's ledger is replaced by one with no rooms yet. The Mac has nothing to send but the new run itself.
    var second = RoomOutbox(sessionID: "s2", reset: "g2")
    XCTAssertEqual(sync(&second, &phone), [])
    XCTAssertEqual(phone.sessionID, "s2")
    XCTAssertEqual(phone.rooms.map(\.id), [], "the earlier ledger's room is gone from the phone")
    XCTAssertEqual(phone.pending, 0, "what was written about it is not sent into the new ledger")
    XCTAssertNil(second.next(), "once the phone answers under the new run, nothing more goes")
    // A room the new ledger makes later, under the same ID, takes nothing written before.
    second.add(roomID: "r", name: "방", line: line(1, "새 줄"))
    second.update(roomID: "r", name: "방", info: info)
    XCTAssertEqual(sync(&second, &phone), [])
    XCTAssertEqual(phone.rooms.first?.lines.map(\.text), ["새 줄"])
  }

  func testTheSameLedgerChangeTwiceKeepsWhatThePhoneWrote() {
    // The Mac relaunched after a forget it had already passed on: the phone keeps its unsent write.
    var first = RoomOutbox(sessionID: "s1", reset: "f1")
    first.add(roomID: "r", name: "방", line: line(1))
    first.update(roomID: "r", name: "방", info: info)
    var phone = RoomInbox()
    sync(&first, &phone)
    XCTAssertTrue(phone.write("보내기 전", in: "r", to: to, id: "p1"))
    var second = RoomOutbox(sessionID: "s2", reset: "f1")
    second.add(roomID: "r", name: "방", line: line(1))
    second.update(roomID: "r", name: "방", info: info)
    XCTAssertEqual(sync(&second, &phone), ["p1"])
  }

  func testAWriteForARoomThatDidNotComeBackDoesNotHoldUpTheOthers() {
    var first = RoomOutbox(sessionID: "s1")
    for id in ["A", "B"] {
      first.add(roomID: id, name: id, line: line(1))
      first.update(roomID: id, name: id, info: info)
    }
    var phone = RoomInbox()
    sync(&first, &phone)
    XCTAssertTrue(phone.write("A에", in: "A", to: to, id: "pA"))
    XCTAssertTrue(phone.write("B에", in: "B", to: to, id: "pB"))
    var second = RoomOutbox(sessionID: "s2")
    second.add(roomID: "B", name: "B", line: line(1))
    second.update(roomID: "B", name: "B", info: info)
    XCTAssertEqual(sync(&second, &phone), ["pB"], "the write for room A waits; the one for B goes")
  }

  func testTheMacTakesOnlyAStepTheTaskStillTakes() {
    var mac = RoomOutbox(sessionID: "s")
    let waiting = RoomInfo.Task(id: "a1", app: "Claude", goal: "제안서", revision: 1, state: "직접 전달 대기", next: "전달문 복사")
    mac.update(roomID: "r", name: "방", info: RoomInfo(goals: info.goals, tasks: [waiting]))
    let paste = RoomFrame(sessionID: "s", kind: .task, roomID: "r", messageID: "t1", text: "답", taskID: "a1", action: .paste)
    XCTAssertNil(mac.receive(paste))
    let stale = RoomFrame(
      sessionID: "s", kind: .post, roomID: "r", messageID: "p1", text: "글", address: RoomAddress(goal: "k1", revision: 0))
    XCTAssertNil(mac.receive(stale))
    let handoff = RoomFrame(sessionID: "s", kind: .task, roomID: "r", messageID: "h1", taskID: "a1", action: .handoff)
    XCTAssertEqual(mac.receive(handoff)?.action, .handoff)
  }

  func testTheMacKeepsEveryPromiseWhileThePhoneGetsWhatFits() {
    var mac = RoomOutbox(sessionID: "s")
    let goals = (1...100).map {
      RoomInfo.Goal(key: "k\($0)", title: "고객 제안 회의 시안 검토 및 기한 확인 \($0)", revision: 1, followed: $0 == 7)
    }
    mac.update(roomID: "A", name: "업무", info: RoomInfo(goals: goals, tasks: []))
    XCTAssertEqual(mac.rooms.first?.info?.goals.count, 100, "the Mac window lists every promise")
    var phone = RoomInbox()
    sync(&mac, &phone)
    let held = phone.rooms.first?.info
    XCTAssertLessThan(held?.goals.count ?? 100, 100)
    XCTAssertEqual((held?.goals.count ?? 0) + (held?.more ?? 0), 100)
  }

  func testArrivalNamesTheFirstAnswerOfAnEmptyRoomAndTheAnswerBeforeALoungeNote() {
    let answer = RoomLine(seq: 1, author: "Claude", text: "초안입니다", label: "사용자 전달")
    // A room with no lines yet: its first answer is news.
    XCTAssertEqual(RoomArrival.latest(in: [answer], after: 0), answer)
    // A batch: the user's line, the answer, then the lounge's note about it.
    let batch = [
      RoomLine(seq: 4, author: "나", text: "다시"),
      RoomLine(seq: 5, author: "Claude", text: "초안입니다"),
      RoomLine(seq: 6, author: "라운지", text: "답이 도착했어요"),
    ]
    XCTAssertEqual(RoomArrival.latest(in: batch, after: 3)?.seq, 5)
    // Lines already seen, and lines only from the user or the lounge, name nothing.
    XCTAssertNil(RoomArrival.latest(in: batch, after: 5))
    XCTAssertNil(RoomArrival.latest(in: [batch[0], batch[2]], after: 0))
  }
}
