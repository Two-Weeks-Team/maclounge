import Foundation
import MacLoungeKit
import XCTest
@testable import MacLoungeHost

@MainActor
final class ActionSessionTests: XCTestCase {
    func testActionAndReceiptSurviveRouteChangesWithoutExecutingTwice() async throws {
        let started = expectation(description: "folder action started")
        started.assertForOverFulfill = true
        let ended = expectation(description: "folder action ended")
        let application = AsyncStream<Void>.makeStream()
        let folder = FileManager.default.temporaryDirectory
        let actions = makeActions(folder: folder, open: { url in
            XCTAssertEqual(url.standardizedFileURL, folder.standardizedFileURL)
            started.fulfill()
            for await _ in application.stream { break }
        })
        let session = ActionSession { action in
            let outcome = await actions.execute(action)
            ended.fulfill()
            return outcome
        }
        let channel = TestChannel()
        let request = ActionRequest(action: .openFolder)
        XCTAssertTrue(try channel.receive(request, in: session))
        await fulfillment(of: [started], timeout: 2)

        XCTAssertNil(session.pendingReceipt)
        XCTAssertTrue(try channel.receive(nil, in: session, route: .wifi))
        XCTAssertTrue(try channel.receive(request, in: session, route: .wifi))
        application.continuation.yield(())
        application.continuation.finish()
        await fulfillment(of: [ended], timeout: 2)

        let receipt = ActionReceipt(id: request.id, outcome: .completed)
        XCTAssertEqual(session.pendingReceipt, receipt)
        XCTAssertTrue(try channel.receive(request, in: session, acknowledging: receipt))
        XCTAssertNil(session.pendingReceipt)
    }

    func testFolderFailureAndScreenRecordingDenialProduceReceipts() async throws {
        let opened = expectation(description: "workspace open attempted")
        let folder = FileManager.default.temporaryDirectory
        let actions = makeActions(folder: folder, open: { _ in
            opened.fulfill()
            throw CocoaError(.fileReadNoPermission)
        })
        let folderEnded = expectation(description: "folder result returned")
        let captureEnded = expectation(description: "capture result returned")
        let session = ActionSession { action in
            let result = await actions.execute(action)
            if action == .openFolder { folderEnded.fulfill() }
            if action == .captureScreen { captureEnded.fulfill() }
            return result
        }
        let channel = TestChannel()
        let folderRequest = ActionRequest(action: .openFolder)
        let captureRequest = ActionRequest(action: .captureScreen)
        XCTAssertTrue(try channel.receive(folderRequest, in: session))
        await fulfillment(of: [opened, folderEnded], timeout: 2)

        let failure = ActionReceipt(id: folderRequest.id, outcome: .failed)
        XCTAssertEqual(session.pendingReceipt, failure)
        XCTAssertTrue(try channel.receive(captureRequest, in: session, acknowledging: failure))
        await fulfillment(of: [captureEnded], timeout: 2)
        XCTAssertEqual(session.pendingReceipt, ActionReceipt(id: captureRequest.id, outcome: .screenRecordingDenied))
    }

    func testUnresponsiveActionReleasesSessionWithoutReplacingLaterResult() async throws {
        let folderStarted = expectation(description: "folder request started")
        folderStarted.assertForOverFulfill = true
        let folderFinished = expectation(description: "late folder returned")
        let windowsFinished = expectation(description: "windows request returned")
        windowsFinished.assertForOverFulfill = true
        let suspended = AsyncStream<Void>.makeStream()
        let session = ActionSession(timeout: .milliseconds(50)) { action in
            if action == .openFolder {
                folderStarted.fulfill()
                for await _ in suspended.stream { break }
                folderFinished.fulfill()
            } else {
                XCTAssertEqual(action, .showWindows)
                windowsFinished.fulfill()
            }
            return .completed
        }
        let channel = TestChannel()
        let folder = ActionRequest(action: .openFolder)
        let windows = ActionRequest(action: .showWindows)
        XCTAssertTrue(try channel.receive(folder, in: session))
        await fulfillment(of: [folderStarted], timeout: 2)

        let expiry = expectation(description: "unconfirmed request releases the session")
        Task {
            for _ in 0..<100 {
                if session.activeRequest == nil {
                    expiry.fulfill()
                    return
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        await fulfillment(of: [expiry], timeout: 2)
        XCTAssertNil(session.pendingReceipt)

        XCTAssertTrue(try channel.receive(windows, in: session))
        await fulfillment(of: [windowsFinished], timeout: 2)
        let windowsReceipt = ActionReceipt(id: windows.id, outcome: .completed)
        XCTAssertEqual(session.pendingReceipt, windowsReceipt)

        suspended.continuation.yield(())
        suspended.continuation.finish()
        await fulfillment(of: [folderFinished], timeout: 2)
        XCTAssertEqual(session.pendingReceipt, windowsReceipt)
        XCTAssertTrue(try channel.receive(folder, in: session, acknowledging: windowsReceipt))
        XCTAssertNil(session.pendingReceipt)
    }

    func testUnauthenticatedReplyDoesNotStartAnAction() throws {
        let session = ActionSession { _ in
            XCTFail("An unauthenticated request started a Mac action")
            return .failed
        }
        let channel = TestChannel()
        XCTAssertFalse(try session.receive(.rejected, key: channel.key, nonce: SessionCipher.makeChallenge(),
                                           acknowledging: nil))
        XCTAssertThrowsError(try channel.receive(ActionRequest(action: .showWindows), in: session,
                                                  signingKey: SessionCipher.makeKey()))
        XCTAssertNil(session.pendingReceipt)
    }

    func testReplyFromAnotherWiFiExchangeDoesNotAcknowledgeOrExecute() async throws {
        let completed = expectation(description: "original request completed")
        let session = ActionSession { action in
            XCTAssertEqual(action, .openFolder)
            completed.fulfill()
            return .completed
        }
        let channel = TestChannel()
        let original = ActionRequest(action: .openFolder)
        XCTAssertTrue(try channel.receive(original, in: session))
        await fulfillment(of: [completed], timeout: 2)

        let receipt = ActionReceipt(id: original.id, outcome: .completed)
        let phone = SessionCipher.makeChallenge()
        let other = SessionCipher.Context.wifi(mac: SessionCipher.makeChallenge(), phone: phone)
        let expected = SessionCipher.Context.wifi(mac: SessionCipher.makeChallenge(), phone: phone)
        let reply = PhoneStatus(action: ActionRequest(action: .showWindows))
        let sealed = try SessionCipher.seal(reply, key: channel.key, context: other, direction: .toMac)

        XCTAssertThrowsError(try session.receive(.status(sealed), key: channel.key,
                                                  context: expected, acknowledging: receipt))
        XCTAssertEqual(session.pendingReceipt, receipt)
        XCTAssertNil(session.activeRequest)
    }

    private func makeActions(folder: URL, open: @escaping @Sendable (URL) async throws -> Void) -> MacActions {
        let suite = "org.maclounge.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        defaults.set(folder, forKey: "favoriteFolder")
        return MacActions(defaults: defaults, openURL: open, screenRecordingAllowed: { false })
    }

    private struct TestChannel {
        let key = SessionCipher.makeKey()

        @MainActor
        func receive(_ action: ActionRequest?, in session: ActionSession, acknowledging receipt: ActionReceipt? = nil,
                     signingKey: Data? = nil, route: ConnectionRoute = .usb) throws -> Bool {
            let phone = SessionCipher.makeChallenge()
            let context: SessionCipher.Context = route == .usb
                ? .usb(phone) : .wifi(mac: SessionCipher.makeChallenge(), phone: phone)
            let status = PhoneStatus(action: action)
            let sealed = try SessionCipher.seal(status, key: signingKey ?? key, context: context, direction: .toMac)
            return try session.receive(.status(sealed), key: key, context: context, acknowledging: receipt)
        }
    }
}
