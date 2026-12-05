import Foundation
import MacLoungeKit
import XCTest
@testable import MacLoungeHost

@MainActor
final class ActionSessionTests: XCTestCase {
    func testAuthenticatedFolderRequestDoesNotBlockUpdatesOrRunTwice() async throws {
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
        XCTAssertTrue(try channel.receive(nil, in: session))
        XCTAssertTrue(try channel.receive(request, in: session))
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
                     signingKey: Data? = nil) throws -> Bool {
            let nonce = SessionCipher.makeChallenge()
            let status = PhoneStatus(action: action)
            let sealed = try SessionCipher.seal(status, key: signingKey ?? key, challenge: nonce, direction: .toMac)
            return try session.receive(.status(sealed), key: key, nonce: nonce, acknowledging: receipt)
        }
    }
}
