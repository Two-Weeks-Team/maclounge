import SwiftUI
import XCTest
@testable import MacFreeSpace

/// Pictures of the simulators window from made-up devices, for a person to look at; nothing reads simctl.
@MainActor
final class SimulatorReviewPictureTests: XCTestCase {
    func testDrawsTheListAndTheGuidance() throws {
        guard let out = ProcessInfo.processInfo.environment["MACLOUNGE_PICTURES"] else {
            throw XCTSkip("set MACLOUNGE_PICTURES to a folder to draw the simulators window")
        }
        let now = Date()
        func device(_ name: String, _ state: String = "Shutdown", bytes: Int64 = 2_400_000_000) -> SimulatorDevice {
            SimulatorDevice(udid: UUID().uuidString, name: name, runtime: "com.apple.CoreSimulator.SimRuntime.iOS-18-5",
                            deviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation", state: state,
                            isAvailable: true, dataBytes: bytes, dataPath: nil,
                            lastBootedAt: now.addingTimeInterval(-3 * 86_400))
        }
        let ready = device("ML UI 18.5 mlj-3f9a1c2e")
        let owner = SimulatorOwner(udid: ready.udid, job: "maclounge · xcodebuild", createdAt: now.addingTimeInterval(-5 * 86_400),
                                   set: "/tmp/synthetic-set", tag: "mlj-3f9a1c2e")
        let rows = [
            SimulatorCandidate(device: ready, status: .ready, owner: owner),
            SimulatorCandidate(device: device("ML UI 26.5", "Booted"), status: .keep([.running, .recentlyUsed]), owner: owner),
            SimulatorCandidate(device: device("iPhone 17"), status: .keep([.unknownOwner]), owner: nil),
            SimulatorCandidate(device: device("Clone 1 of iPhone SE"), status: .keep([.ownerUnproven]), owner: nil),
            SimulatorCandidate(device: device("ML UI failed"), status: .keep([.failureEvidence]), owner: owner),
        ]
        let set = URL(fileURLWithPath: "/tmp/synthetic-set")
        let guidance = try SimulatorCleanup.prepare(SimulatorApproval(device: ready, set: set, now: now), set: set,
                                                    list: { [ready] }, owners: [owner], failures: [], runningJobs: [],
                                                    now: now, free: { _ in 40_000_000_000 }).get()
        for (name, korean, g) in [("simulators-ko", true, guidance), ("simulators-en", false, guidance),
                                  ("simulators-list-ko", true, nil)] as [(String, Bool, SimulatorGuidance?)] {
            let view = SimulatorReview(korean: korean, done: {}, set: set, preset: rows, presetSelection: ready.udid,
                                       presetGuidance: g)
                .frame(width: 1_000, height: 720).background(Color.white).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1.5
            let image = try XCTUnwrap(renderer.nsImage)
            let tiff = try XCTUnwrap(image.tiffRepresentation)
            let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
    }
}
