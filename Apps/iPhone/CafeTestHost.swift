#if DEBUG
import MacLoungeKit
import SwiftUI

/// An isolated UI-test root. It creates neither PhoneLink nor a room decision.
/// Only the UI test bundle owns sample grants, actors and recorded replies.
struct CafeTestHost: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visit = CafeVisit()
    @State private var step = 0
    @State private var started = false
    @State private var replay: Replay?
    private let process = ProcessInfo.processInfo

    var body: some View {
        ZStack {
            if visit.showing, let page = visit.page {
                CafeView(visit: visit, page: page,
                         reduceMotion: reduceMotion || process.arguments.contains("-MacLoungeUITestCafeReduceMotion"),
                         current: { _ in false }, open: { _ in })
            } else {
                VStack {
                    Text("Café UI Test").accessibilityIdentifier("cafe-test-host")
                    CafeEntrance(visit: visit)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let replay, let encoded = process.environment["MACLOUNGE_CAFE_UPDATE"],
               let data = Data(base64Encoded: encoded) {
                let reset = process.environment["MACLOUNGE_CAFE_RESET"].flatMap { Data(base64Encoded: $0) }
                if step == 0 && visit.showing {
                    Button {
                        replay.update(data, full: reset == nil)
                        if reset == nil { self.replay = nil } else { step = 1 }
                    } label: {
                        Text("Apply test update").frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("cafe-test-update")
                } else if step == 1, let reset {
                    Button {
                        replay.update(reset, full: false)
                        step = 2
                    } label: {
                        Text("Read current page").frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("cafe-test-reset")
                } else if step == 2 && visit.showing {
                    Button {
                        replay.repeatFirst()
                        self.replay = nil
                    } label: {
                        Text("Repeat old callback").frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("cafe-test-late")
                }
            }
        }
        .onChange(of: phase, initial: true) { _, value in
            visit.activate(paired: true, active: value == .active, live: true)
            // A preloaded feed bound before pairing is correctly purged by the reader.
            guard value == .active, !started else { return }
            started = true
            if let input = process.environment["MACLOUNGE_CAFE_TEST"] {
                replay = Replay(input)
                visit.bind(replay)
            }
        }
        .task(id: visit.deadline) { await visit.waitForExpiry() }
    }
}

#if targetEnvironment(simulator)
extension CafeVisit {
    // Opt-in room UI test only. The test supplies the publication separately
    // from the mock Mac's offer and must pin that exact offer before launch.
    func bindTestRoom(_ review: PhoneCacheChoice.Review) {
        let env = ProcessInfo.processInfo.environment
        guard env["MACLOUNGE_CAFE_OFFER"] == review.offer.id.uuidString,
              let input = env["MACLOUNGE_CAFE_TEST"], let replay = Replay(input, review: review) else { return }
        bind(replay)
    }
}
#endif

@MainActor private final class Replay: CafeSource {
    typealias Index = CottageEvidenceIndex
    private struct Script: Decodable {
        struct Grant: Decodable {
            let agentID, assignmentID: String
            let role: Index.Role
        }
        struct Source: Decodable {
            let revision: Int64
            let grants: [Grant]
            let researcher, reviewer: String?
        }
        let device, reader: String
        let since, now, expires: Int64
        let stream: Index.Stream
        let sources: [String: Source]
        let replies: [Data]
        let offline: Bool
    }
    let index = Index()
    let key: Index.Key
    var changed: (() -> Void)?
    private var frame: UInt64 = 0
    private let grant: CafeAccess
    private var room: CafeRoute?
    private var full: Data?
    private var missed = false
    private var first: (Index.Request, Data)?

    init?(_ input: String, review: PhoneCacheChoice.Review? = nil) {
        guard let script = try? JSONDecoder().decode(Script.self, from: Data(input.utf8)) else { return nil }
        key = .init(deviceID: script.device, stream: script.stream)
        let registration = UUID()
        let roomCase = ProcessInfo.processInfo.environment["MACLOUNGE_CAFE_CASE"]
        var sources = [String: Index.Source]()
        for (id, source) in script.sources {
            let members = Set(source.grants.map {
                Index.Assignment(agentID: $0.agentID, assignmentID: $0.assignmentID, role: $0.role)
            })
            var pairs = Set<CacheWorkView.Pair>()
            if let from = source.researcher, let to = source.reviewer {
                pairs.insert(.init(researcher: from, reviewer: to, permission: UUID()))
            }
            let publication = UUID()
            sources[id] = .init(publication: publication, revision: source.revision,
                                assignments: members, consultations: pairs)
            if let review, id == roomCase {
                room = CafeRoute(registration: registration, publication: publication,
                                 caseID: id, revision: source.revision, card: .cache(review))
                full = script.replies.first
            }
        }
        let agents = Set(script.sources.values.flatMap { $0.grants.map(\.agentID) })
        let channel = DocumentReadbackView.Scope(source: script.device, reader: script.reader, registration: registration,
                                                  roster: UUID(), consent: UUID(), since: script.since,
                                                  actors: agents, cases: Set(sources.keys))
        let feed: Index.Feed = script.stream == .document ? .document : .cache(setup: UUID(), grant: UUID())
        let scope = Index.Scope(channel: channel, feed: feed, sources: sources, expires: script.expires)
        let pipe = UUID()
        let current = Index.Current(scope: scope, connection: pipe, now: script.now)
        grant = .init(current: script.offline ? .init(scope: scope, connection: nil, now: script.now) : current,
                      until: .now + .seconds(max(0, script.expires - script.now)))
        for reply in script.replies {
            guard let request = index.begin(key, frame: nextFrame(), current: current),
                  index.receive(reply, for: request, current: current) == .updated else { return nil }
            if first == nil, ProcessInfo.processInfo.environment["MACLOUNGE_CAFE_RESET"] != nil {
                first = (request, reply)
            }
        }
    }

    // Apply a later public snapshot through the original reader, with no new grant.
    func update(_ data: Data, full: Bool) {
        let current = grant.current
        guard let request = index.begin(key, frame: nextFrame(), current: current, full: full) else { return }
        _ = index.receive(data, for: request, current: current)
        changed?()
    }

    func repeatFirst() {
        guard let (request, data) = first else { return }
        _ = index.receive(data, for: request, current: grant.current)
        changed?()
    }

    func access() -> CafeAccess? { grant }
    func route(for evidence: Index.Evidence) -> CafeRoute? { room }
    func nextFrame() -> UInt64 { frame += 1; return frame }
    func request(_ request: Index.Request, completion: @escaping (Data?) -> Void) {
        // Simulate one missing reply. Only a second tap gets the supplied full page.
        let reply = missed ? full : nil
        missed = true
        completion(reply)
    }
}
#endif
