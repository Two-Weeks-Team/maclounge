#if C5_ROW_FIXTURE
// Offline companion for the Python parent test. Compile only with virtual discovery and metadata.
import Foundation
@testable import MacLoungeKit
@testable import MacFreeSpace

@main
final class CacheLiveRowFixture: @unchecked Sendable {
    let root = URL(fileURLWithPath: "/virtual/selected", isDirectory: false)
    let original = "/virtual/selected/.build/debug", destination = "/virtual/away/debug"
    let fingerprint = "fixture-basis-fingerprint"
    let volume = UUID(uuidString: "01234567-89ab-4cde-8fab-0123456789ab")!
    let registration = "fixture-reg"
    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    var ledger: CacheLedger { CacheLedger(url: directory.appendingPathComponent("book.json")) }
    var spent: SpentApprovals { SpentApprovals(url: directory.appendingPathComponent("spent.json")) }
    var clock = Date(timeIntervalSince1970: 1699999999)
    var away = false, partial = false
    var moves = 0, bindings = 0
    var pin: CacheMoveBridge.PlanRow?
    #if !BEFORE_CITE
    var proposals: [PhoneCacheDesk.Proposal] = []
    #endif
    struct Next: Encodable { let offer: String; let seq: Int; let at: Int64; let pinned: Bool; let selection: String; var binding: String? = nil }
    func live(_ binding: String = "project") -> PhoneCacheDesk.Live {
        .init(registration: registration, folders: .init(registration: registration,
              paths: ["alias": root.path], bindings: ["alias": binding]))
    }
    func sample(_ path: String) -> CacheReceipt.Reading? {
        guard path == (away ? destination : original) else { return nil }
        return .init(path: path, fingerprint: fingerprint, volume: volume, freeBytes: away ? 101 : 91)
    }
    var io: ResultCleanup.RestoreIO {
        .init(probe: { path, _ in
            if self.partial && self.away { return .unknown }
            return self.sample(path) == nil ? .absent : .matching
        }, putBack: { _ in self.away = false; return true })
    }
    func open() -> PhoneCacheDesk {
        var tools = PhoneCacheDesk.Tools(now: { self.clock },
            activity: .init(openFiles: { _ in false }, working: { _ in false }, reproducible: { _ in true }),
            ledger: ledger, spent: spent, free: { _ in fatalError() }, restoreIO: io, mover: { u in
                precondition(u.path == self.original && !self.away)
                self.moves += 1
                self.away = true
                self.clock = Date(timeIntervalSince1970: 1700000002)
                return URL(fileURLWithPath: self.destination, isDirectory: true)
            }, confirm: { $0.path == self.root.path })
        tools.volume = sample
        tools.closedRow = { _, _, _, _ in self.bindings += 1; return self.pin }
        #if !BEFORE_CITE
        tools.proposed = { self.proposals.append($0) }
        #endif
        let desk = PhoneCacheDesk(tools: tools)
        desk.update(live())
        return desk
    }
    func emit<T: Encodable>(_ value: T) throws {
        let data = try JSONEncoder().encode(value)
        print(String(decoding: data, as: UTF8.self))
        fflush(stdout)
    }
    func run() throws {
        let cardURL = directory.appendingPathComponent("card.json")
        let first = CommandLine.arguments[2] == "start"
        let card: CacheOffer
        let desk = open()
        if first {
            desk.searchIfNeeded()
            desk.settle()
            card = desk.cacheOffer!
            try JSONEncoder().encode(card).write(to: cardURL)
        } else {
            card = try JSONDecoder().decode(CacheOffer.self, from: Data(contentsOf: cardURL))
            away = true
        }
        let scope = live().scope(root)!
        let key = CacheMoveBridge.selectionKey(offer: card.id, scope: scope, target: card.target, index: 0)
        if first {
            try emit(CacheTeamLink.Key(proposals[0])!)
        } else {
            try emit(["offer": card.id.uuidString.lowercased(), "selection": key])
        }
        guard let line = readLine() else { return }
        pin = try JSONDecoder().decode(CacheMoveBridge.PlanRow.self, from: Data(line.utf8))
        let answer = CacheAnswer(offer: card.id, target: card.target, revision: card.revision, approve: true)
        defer {
            if first {
                precondition(moves == 1 && bindings == 1)
                try! JSONEncoder().encode([moves, bindings]).write(to: directory.appendingPathComponent("counts.json"))
            }
        }
        while let action = readLine() {
            if action.hasPrefix("cite") {
                let parts = action.split(separator: " ")
                let challenge = parts.count == 2 ? UUID(uuidString: String(parts[1]))! : UUID()
                #if BEFORE_CITE
                // Only the first-reading lookup exists before the change.
                try emit(CacheMoveBridge.completed(pin!, challenge: challenge, scope: scope, target: card.target,
                    original: original, fingerprint: fingerprint, volume: volume, ledger: ledger,
                    current: { self.live() }, read: sample))
                #else
                try emit(CacheMoveBridge.cited(pin!, challenge: challenge, scope: scope, target: card.target,
                    original: original, fingerprint: fingerprint, volume: volume, ledger: ledger,
                    current: { self.live() }))
                #endif
                continue
            }
            switch action {
            case "next":
                // A second, real offer B from the same chosen folder after A's move: a new cache appears.
                setenv("C5_ROW_NEXT", "1", 1)
                clock = Date(timeIntervalSince1970: 1700000006)
                desk.searchIfNeeded()
                desk.settle()
                guard let b = desk.cacheOffer, b.id != card.id else { try emit(Optional<Next>.none); continue }
                #if BEFORE_CITE
                let seq = try ledger.read().hostSequence ?? 0
                try emit(Next(offer: b.id.uuidString.lowercased(), seq: seq, at: 1700000006000, pinned: false, selection: ""))
                #else
                guard proposals.count == 1, let made = proposals.last, made.offer == b.id else {
                    try emit(Optional<Next>.none); continue
                }
                try emit(Next(offer: b.id.uuidString.lowercased(), seq: made.stamp.sequence,
                              at: Int64(made.stamp.at.timeIntervalSince1970) * 1000, pinned: true,
                              selection: CacheMoveBridge.selectionKey(offer: made.offer, scope: made.scope,
                                                                     target: made.target, index: 0), binding: CacheTeamLink.Key(made)?.binding))
                #endif
            case "answer", "partial", "replay":
                partial = action == "partial"
                clock = Date(timeIntervalSince1970: 1700000001)
                desk.receive(answer, registration: registration)
                desk.settle()
                try emit(desk.cacheOutcome!.state)
            case "counts": try emit([moves, bindings])
            case "restore":
                let request = PhoneCacheReturn(offer: card.id, target: card.target, revision: card.revision)
                let snapshot = request.resolve(registration: registration, current: { self.live() },
                    ledger: ledger, io: io, choice: .init(generation: 0, indices: [0]),
                    now: { Date(timeIntervalSince1970: 1700000010) })
                try emit(snapshot!.folders[0].state)
            case "watermark":
                try emit(ledger.stampProposal(at: Date(timeIntervalSince1970: 1700000009))?.sequence)
            default:
                let current = { () -> PhoneCacheDesk.Live? in
                    action == "off" ? nil : self.live(action == "changed" ? "different" : "project")
                }
                let drive = action == "volume" ? UUID() : volume
                #if BEFORE
                try emit(CacheMoveBridge.project(closeID: pin!.closeID, offer: card.id, target: card.target,
                    scope: scope, index: 0, original: original, fingerprint: fingerprint,
                    volume: drive, ledger: ledger, current: current, read: sample))
                #else
                let parts = action.split(separator: " ")
                let challenge = parts.count == 2 ? UUID(uuidString: String(parts[1]))! : UUID()
                try emit(CacheMoveBridge.completed(pin!, challenge: challenge, scope: scope, target: card.target,
                    original: original, fingerprint: fingerprint, volume: drive, ledger: ledger,
                    current: current, read: { path in
                        if parts[0] == "missing" { return nil }
                        if parts[0] == "swapped" {
                            return .init(path: path, fingerprint: self.fingerprint, volume: UUID(), freeBytes: 101)
                        }
                        return self.sample(path)
                    }))
                #endif
            }
        }
    }
    static func main() throws { try CacheLiveRowFixture().run() }
}
#endif
