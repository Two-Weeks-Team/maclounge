import MacLoungeKit
import XCTest
@testable import MacLoungeHost

@MainActor
final class MacAgentTests: XCTestCase {
    func testCatContextSeparatesPhoneHomeFromMacWorkAndTravel() {
        XCTAssertEqual(CatLocation(stage: .home, shown: false), .home)
        XCTAssertEqual(CatLocation(stage: .away, shown: false), .travelling)
        XCTAssertEqual(CatLocation(stage: .away, shown: true), .mac)
        XCTAssertEqual(CatLocation(stage: .coming, shown: false), .travelling)
        XCTAssertEqual(CatLocation(stage: nil, shown: false), .unknown)
    }

    func testPhoneRequiresOptInAndReviewAndNeverExecutesTwice() async throws {
        var runs = 0
        var proposals = 0
        let agent = MacAgent(plan: { _, location in
            XCTAssertEqual(location, .home)
            proposals += 1
            return AgentPlan(summary: "Read volume", action: .appleScript, app: "", script: "return 42")
        }, execute: { _ in runs += 1; return "42" })
        XCTAssertNil(agent.outbound)
        agent.location = .home
        agent.allowPhone = true
        let session = try XCTUnwrap(agent.outbound?.session)
        let request = AgentRequest(session: session, prompt: "What is the volume?")
        agent.receive(request)
        agent.receive(request)
        await agent.task?.value
        XCTAssertEqual(agent.outbound?.phase, .review)
        XCTAssertEqual(runs, 0)
        agent.run()
        agent.run()
        await agent.task?.value
        agent.receive(request)
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(proposals, 1)
        XCTAssertEqual(agent.outbound?.text, "42")
        agent.allowPhone = false
        XCTAssertNil(agent.outbound)
        agent.allowPhone = true
        agent.receive(request)
        XCTAssertEqual(agent.outbound?.phase, .ready)
    }

    func testCancelledReviewAndLocalRequestsStayPrivate() async throws {
        let agent = MacAgent(plan: { _, _ in
            AgentPlan(summary: "Move Safari", action: .left, app: "Safari", script: "")
        }, execute: { _ in XCTFail("Ran without approval"); return "" })
        agent.allowPhone = true
        agent.ask("Private")
        await agent.task?.value
        XCTAssertEqual(agent.outbound?.phase, .busy)
        XCTAssertFalse(agent.outbound?.text.contains("Safari") == true)
        agent.cancel()
        agent.run()
        XCTAssertNil(agent.proposal)
        let session = try XCTUnwrap(agent.outbound?.session)
        agent.receive(AgentRequest(session: session, prompt: "Move Safari"))
        await agent.task?.value
        agent.allowPhone = false
        agent.run()
        XCTAssertNil(agent.proposal)
    }

    func testPlanRejectsAmbiguousInstructionsAndRunsReadOnlyAppleScript() async throws {
        let injected = AgentPlan(summary: "Window", action: .left, app: "Finder", script: "return 42")
        XCTAssertFalse(injected.valid)
        let query = AgentPlan(summary: "Read a number", action: .appleScript, app: "", script: "return 6 * 7")
        let result = try await AgentTools.execute(query)
        XCTAssertEqual(result, "42")
    }

    func testAgentUsesThePairedChannelAndUnknownUpdatesDoNotBreakReadings() throws {
        let key = SessionCipher.makeKey()
        let request = AgentRequest(session: UUID(), prompt: "창 정리")
        let reply = AgentUpdate(session: request.session, id: request.id, phase: .done, text: "완료")
        let poll = MacPoll(metrics: Metrics(cpuPercent: 50, memoryUsed: nil, memoryTotal: 1, diskFree: nil),
                           receipt: nil, agent: reply)
        for context in [SessionCipher.Context.usb(SessionCipher.makeChallenge()),
                        .wifi(mac: SessionCipher.makeChallenge(), phone: SessionCipher.makeChallenge())] {
            let status = PhoneStatus(action: nil, agent: request, catStage: .leaving)
            let inbound = try SessionCipher.seal(status, key: key, context: context, direction: .toMac)
            XCTAssertEqual(try SessionCipher.open(PhoneStatus.self, sealed: inbound, key: key,
                                                   context: context, direction: .toMac).catStage, .leaving)
            XCTAssertEqual(try SessionCipher.open(PhoneStatus.self, sealed: inbound, key: key,
                                                   context: context, direction: .toMac).agent, request)
            let outbound = try SessionCipher.seal(poll, key: key, context: context, direction: .toPhone)
            XCTAssertEqual(try SessionCipher.open(MacPoll.self, sealed: outbound, key: key,
                                                  context: context, direction: .toPhone).agent, reply)
        }
        let newer = Data(#"{"metrics":{"memoryTotal":1},"agent":{"phase":"future"}}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(MacPoll.self, from: newer).agent)
    }
}
