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

    func testDrawsTestResults() throws {
        guard let out = ProcessInfo.processInfo.environment["MACLOUNGE_PICTURES"] else {
            throw XCTSkip("set MACLOUNGE_PICTURES to a folder to draw the results window")
        }
        func file(_ name: String, _ kind: ResultFile.Kind, _ mb: Int64) -> ResultFile {
            ResultFile(name: name, kind: kind, allocated: mb * 1_000_000, fingerprint: "x", modified: Date(), shared: false,
                       wellFormed: true)
        }
        func bundle(_ id: String, _ outcome: ResultBundle.Outcome) -> ResultBundle {
            ResultBundle(id: id, files: [file(id + ".log", .log, 0), file(id + ".mov", .video, 210), file(id + ".xcresult", .result, 140)],
                         outcome: outcome, key: "DashboardTests/testDiskStage() @ iPhone 16 18.5", finished: Date())
        }
        let rows = [
            ResultCandidate(bundle: bundle("ui18-run1", .passed), status: .ready, referencedBy: []),
            ResultCandidate(bundle: bundle("ui18-run2", .passed), status: .keep([.representative]), referencedBy: []),
            ResultCandidate(bundle: bundle("ui18-fail", .failed), status: .keep([.failed]), referencedBy: []),
            ResultCandidate(bundle: bundle("ui26-cited", .passed), status: .keep([.referenced]), referencedBy: ["EVIDENCE.md"]),
            ResultCandidate(bundle: bundle("ui26-live", .unknown), status: .keep([.running, .outcomeUnknown]), referencedBy: []),
        ]
        let view = ResultReview(korean: true, done: {}, preset: (URL(fileURLWithPath: "/tmp/synthetic-runs"), rows),
                                presetSelection: "ui18-run1")
            .frame(width: 1_000, height: 760).background(Color.white).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.5
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(renderer.nsImage?.tiffRepresentation))?
            .representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("results-ko.png"))
    }

    func testDrawsBuildCaches() throws {
        guard let out = ProcessInfo.processInfo.environment["MACLOUNGE_PICTURES"] else {
            throw XCTSkip("set MACLOUNGE_PICTURES to a folder to draw the caches window")
        }
        func item(_ name: String, _ mb: Int64) -> ResultFile {
            ResultFile(name: name, kind: .other, allocated: mb * 1_000_000, fingerprint: "x", modified: Date(), shared: false, wellFormed: true)
        }
        func cache(_ tool: BuildCache.Tool, _ part: BuildCache.Part, _ folder: String, _ mb: Int64) -> BuildCache {
            BuildCache(home: "/synthetic/rusty/target", project: tool == .cargo ? "/synthetic/rusty" : "/synthetic/App", tool: tool,
                       part: part, items: [item(folder, mb)], folders: ["/synthetic/" + folder])
        }
        let rows = [
            CacheCandidate(cache: cache(.cargo, .incremental, "incremental", 820), status: .ready, regenerated: false),
            CacheCandidate(cache: cache(.cargo, .dependencies, "deps", 1_400), status: .keep([.shared]), regenerated: false),
            CacheCandidate(cache: cache(.xcode, .index, "Index.noindex", 610), status: .ready, regenerated: true),
            CacheCandidate(cache: cache(.xcode, .intermediates, "Intermediates.noindex", 2_300), status: .keep([.activeWork]),
                           regenerated: false),
        ]
        let view = CacheReview(korean: true, done: {}, preset: (URL(fileURLWithPath: "/synthetic"), rows), presetSelection: rows[0].cache.id)
            .frame(width: 1_000, height: 720).background(Color.white).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.5
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(renderer.nsImage?.tiffRepresentation))?
            .representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("caches-ko.png"))
    }

    func testDrawsVirtualMachineDisks() throws {
        guard let out = ProcessInfo.processInfo.environment["MACLOUNGE_PICTURES"] else {
            throw XCTSkip("set MACLOUNGE_PICTURES to a folder to draw the virtual machine window")
        }
        let gb: Int64 = 1_000_000_000
        let docker = VMDisk(tool: .docker, name: "Docker Desktop", path: "/synthetic/DockerDesktop/Docker.raw", logical: 64 * gb,
                            allocated: 21_210_000_000, identity: "1:2:3:4")
        let tart = VMDisk(tool: .tart, name: "qa", path: "/synthetic/.tart/vms/qa/disk.img", logical: 50 * gb, allocated: 9 * gb,
                          identity: "1:5:6:7")
        let usage = [["Images", "9.8GB", "2.1GB (21%)"], ["Build Cache", "6.4GB", "6.4GB"]]
        let images = (1...17).map { "sha256:\($0)" }
        let before = GuestSnapshot(taken: Date(), disk: docker, running: true, images: images, containers: ["c1"], usage: usage,
                                   free: 54_240_000_000)
        let afterDisk = VMDisk(tool: .docker, name: "Docker Desktop", path: docker.path, logical: 64 * gb, allocated: 14_910_000_000,
                               identity: "1:2:9:9")
        let after = GuestSnapshot(taken: Date(), disk: afterDisk, running: true, images: images, containers: ["c1"],
                                  usage: [["Images", "9.8GB", "2.1GB (21%)"], ["Build Cache", "0B", "0B"]], free: 60_530_000_000)
        let view = VMReview(korean: true, done: {}, preset: ([docker, tart], before, after))
            .frame(width: 1_000, height: 1_020).background(Color.white).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.5
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(renderer.nsImage?.tiffRepresentation))?
            .representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("vms-ko.png"))
        // Docker on, but unable to list its images: the steps give way to a warning.
        let failed = GuestSnapshot(taken: Date(), disk: docker, running: true, openBy: ["com.apple.Virtualization.Virtua"], images: nil,
                                   containers: [], usage: nil, listsFailed: true, free: 92_758_593_536)
        let blocked = VMReview(korean: true, done: {}, preset: ([docker], failed, nil))
            .frame(width: 1_000, height: 720).background(Color.white).environment(\.colorScheme, .light)
        let r2 = ImageRenderer(content: blocked)
        r2.scale = 1.5
        let png2 = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(r2.nsImage?.tiffRepresentation))?
            .representation(using: .png, properties: [:]))
        try png2.write(to: URL(fileURLWithPath: out).appendingPathComponent("vms-failed-ko.png"))
    }

    func testDrawsCompression() throws {
        guard let out = ProcessInfo.processInfo.environment["MACLOUNGE_PICTURES"] else {
            throw XCTSkip("set MACLOUNGE_PICTURES to a folder to draw the compression window")
        }
        let rows = [
            CompressionCandidate(path: "/synthetic/out/maclounge-job", size: 11_852_144, allocated: 11_853_824, status: .ready),
            CompressionCandidate(path: "/synthetic/out/MacFreeSpaceTests", size: 9_334_624, allocated: 9_334_784, status: .ready),
            CompressionCandidate(path: "/synthetic/out/App.dSYM.zip", size: 40_000_000, allocated: 40_001_536, status: .keep([.openFile])),
            CompressionCandidate(path: "/synthetic/out/Frameworks.bin", size: 7_000_000, allocated: 2_000_000, status: .keep([.alreadyCompressed])),
        ]
        let trials = [CompressionTrial(path: rows[0].path, before: 11_853_824, after: 3_567_616, problem: nil),
                      CompressionTrial(path: rows[1].path, before: 9_334_784, after: 2_789_376, problem: nil)]
        let receipt = CompressionReceipt(
            done: [.init(path: rows[0].path, before: 11_853_824, after: 3_567_616, original: "/synthetic/.Trash/maclounge-job")],
            left: [.init(path: rows[1].path, why: "check after swap; could not put the original back",
                         originalAt: "/synthetic/out/.maclounge-compress-B9DD5D65"),
                   .init(path: "/synthetic/out/App.log", why: "saved by another app during compression; the new save is in place and the earlier version is kept",
                         originalAt: "/synthetic/out/.maclounge-compress-41C07A2E", newerInPlace: true),
                   .init(path: "/synthetic/out/Run.log", why: "check after swap",
                         changedAt: "/synthetic/out/.maclounge-compress-7D2E11F0")])
        let view = CompressReview(korean: true, done: {}, preset: (URL(fileURLWithPath: "/synthetic/out"), rows, trials, receipt))
            .frame(width: 1_000, height: 940).background(Color.white).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.5
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(renderer.nsImage?.tiffRepresentation))?
            .representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("compress-ko.png"))
    }

    func testDrawsIdenticalModels() throws {
        guard let out = ProcessInfo.processInfo.environment["MACLOUNGE_PICTURES"] else {
            throw XCTSkip("set MACLOUNGE_PICTURES to a folder to draw the identical files window")
        }
        let base = "/synthetic/models/"
        func f(_ p: String, _ alone: Int64?, _ s: DedupFile.Status) -> DedupFile {
            DedupFile(path: base + p, size: 1_610_612_736, allocated: 1_610_612_736, alone: alone, status: s, identity: "")
        }
        let g1 = DedupGroup(sha256: "9f2c1e7a4b3d8e6f", size: 1_610_612_736, files: [
            f("archive/model.safetensors", 1_610_612_736, .keeper),
            f("downloads/model.safetensors", 1_610_612_736, .ready),
            f("projectB/.venv/lib/model.safetensors", 1_610_612_736, .keep([.environment])),
            f("hub/blobs/9f2c1e7a", 1_610_612_736, .keep([.referenced])),
            f("projectC/model.safetensors", 0, .keep([.sharedBlocks])),
            f("projectD/model.safetensors", 1_610_612_736, .keep([.openFile])),
        ])
        let g2 = DedupGroup(sha256: "41aa07c3e5d2b9f0", size: 268_435_456, files: [
            DedupFile(path: base + "wheels/torch.whl", size: 268_435_456, allocated: 268_435_456, alone: 268_435_456, status: .keeper, identity: ""),
            DedupFile(path: base + "wheels/torch.whl.bak", size: 268_435_456, allocated: 268_435_456, alone: 268_435_456, status: .keep([.recoveryCopy]), identity: ""),
        ])
        let scan = DedupScan(groups: [g1, g2], listed: 12_884_901_888, looked: 9, seen: Date(), tooDeep: 2, changed: 1)
        let view = DedupReview(korean: true, done: {}, preset: (URL(fileURLWithPath: "/synthetic/models"), scan, nil))
            .frame(width: 1_100, height: 780).background(Color.white).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.5
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(renderer.nsImage?.tiffRepresentation))?
            .representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("dedup-ko.png"))
    }
}
