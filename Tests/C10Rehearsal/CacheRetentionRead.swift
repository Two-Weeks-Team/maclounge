// Standalone, read-only compatibility rehearsal. Build this file separately
// against each recorded MacFreeSpace module. The sole argument is an explicit
// SyntheticRetentionInputs directory with the pinned .sample copies below.
// No installed ledger, writer, approval, device or C10-rehearsal.patch needed.
import CryptoKit
import Foundation
import MacFreeSpace

private enum Reader: String { case original, extended, retained }
#if ORIGINAL_V1
private let reader = Reader.original
#elseif EXTENDED_V1
private let reader = Reader.extended
#elseif RETAINED_V3
private let reader = Reader.retained
#else
#error("Choose ORIGINAL_V1, EXTENDED_V1 or RETAINED_V3 for the matching module.")
#endif

private enum Shape { case plain, extended, protected, unknownV1, hold }
private typealias Fixture = (name: String, shape: Shape, sha: String)
private let fixtures: [Fixture] = [
    ("plain", .plain, "bb7b1ea1a70586f14c44eb90c49341c71c0070950f832fa7b65a209830388b5b"),
    ("plain-roundtrip", .plain, "bb7b1ea1a70586f14c44eb90c49341c71c0070950f832fa7b65a209830388b5b"),
    ("refusal", .extended, "720eedb793a571ecc28dda739102165e6411f8d1454a8678310ddc2849c9e343"),
    ("refusal-stripped", .plain, "bb7b1ea1a70586f14c44eb90c49341c71c0070950f832fa7b65a209830388b5b"),
    ("returned", .extended, "1d86dd5790732a1221246d33845881ca0bf832931def4a34ec7d832f91fb59c5"),
    ("returned-stripped", .plain, "33f13e023689af3ca73968ee7689ffd354648573379885c47d76d59bf318541c"),
    ("in-progress", .extended, "25f3e990337b2648b0b7e123a98cf5ff0381dcf5304466ffe98131186efdf74c"),
    ("protected-progress", .protected, "18cfcbcbff0f00ce5f86cbea97aac2edcc7ff539299a0634a1874071ec997884"),
    ("protected-refusal", .protected, "8178d71fe8c173eca1ab9fda3f0e011bf94fbbe3084b6eafc3e33c0732db19db"),
    ("protected-after-attempt", .protected, "8178d71fe8c173eca1ab9fda3f0e011bf94fbbe3084b6eafc3e33c0732db19db"),
    ("proposal-only", .protected, "9496106eb76af556d36589f4fec73a08fbd907aef9c7786f9823a478ecddfc41"),
    ("move", .extended, "c8706af7e4877d094b5488b756836e992226bb215a3518b27006947476d227eb"),
    ("protected-move", .protected, "d6f195132335cce44a033662323bcd39412e487f11c77d6709ee9a0e4423e82a"),
    ("partial-move", .protected, "21ed4fe9f4b4d7e1d8bab62d99da17b1c9a99de28ab8719e2ec038b7e6703898"),
    ("no-completion", .protected, "0ddb98b810e06ad28e6434c6611911105ad6d2121642e00de98d1a819f9c0fc4"),
    ("v1-future", .unknownV1, "1189047aad484695fee13f1c88937c06e4b7d9eb78910bf28d9f5dcfd8871fb2"),
    ("v3-future", .hold, "345719a53ebd05bff6a8d887f4fae66a6f20a6902891d8258b13a9f4de816893"),
    ("v2", .hold, "7589ad971ae165668c8e8746338e9458ddf0ef3b1a21fd095546ab28f014cc75"),
    ("v4", .hold, "b0c2f61682458e3db644cbb765cf325d34a2912ca9bbfbcc3dd09ca37fcdb0aa"),
    ("v3-partial", .hold, "39cb7ce0ce92796afbf0f43007451c16129bb9f49a967e2db6011c2857c9d9fe"),
    ("v3-missing", .hold, "374e5d7825086c756afd3a64b827007842acf1ed10617bb6e3fea8105fd679eb"),
    ("v3-empty", .hold, "12f07034d4ffee714759f0f1e6b4c17ace7bd7cf9f9b68723f979e9b957807c5"),
    ("damaged", .hold, "021fb596db81e6d02bf3d2586ee3981fe519f275c0ac9ca76bbcf2ebb4097d96"),
]

private enum Stop: Error { case evidence, mismatch(String) }
private typealias Object = [String: Any]

private func require(_ pass: Bool, _ check: String) throws {
    guard pass else { throw Stop.mismatch(check) }
}

private func readInputs(_ folder: URL) throws -> [String: Data] {
    let fm = FileManager.default
    guard folder.lastPathComponent == "SyntheticRetentionInputs",
          folder.standardizedFileURL.path == folder.resolvingSymlinksInPath().path,
          try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory,
          Set(try fm.contentsOfDirectory(atPath: folder.path)) == Set(fixtures.map { $0.name + ".sample" })
    else { throw Stop.evidence }
    var bytes = [String: Data]()
    for fixture in fixtures {
        let file = folder.appendingPathComponent(fixture.name + ".sample")
        let info = try fm.attributesOfItem(atPath: file.path)
        guard info[.type] as? FileAttributeType == .typeRegular, info[.referenceCount] as? Int == 1,
              let size = info[.size] as? Int, (1...65536).contains(size) else { throw Stop.evidence }
        let data = try Data(contentsOf: file)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == fixture.sha else { throw Stop.evidence }
        bytes[fixture.name] = data
    }
    return bytes
}

private func object(_ bytes: Data) -> Object? {
    try? JSONSerialization.jsonObject(with: bytes) as? Object
}

private enum Reading: Equatable {
    case blocked
    case equalValues
    case drops(Set<String>)

    var label: String {
        switch self {
        case .blocked: return "unreadable"
        case .equalValues: return "decoded-values-match"
        case .drops(let lost): return "omits=" + lost.sorted().joined(separator: ",")
        }
    }
}

private func inspect(_ file: URL, _ raw: Object?, oldSnapshot: Data?) throws -> Reading {
    let book: CacheRecord
    do { book = try CacheLedger(url: file).read() }
    catch is CacheLedger.Unreadable { return .blocked }
    // Encode in memory only. This is NOT the writer. In particular the current
    // writer can promote an extended v1 on a later successful transaction.
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let encoded = try encoder.encode(book)
    if let oldSnapshot {
        try require(encoded == oldSnapshot, "old encoding differs from recorded rewrite")
    }
    guard var original = raw, let projected = object(encoded) else {
        throw Stop.mismatch("accepted malformed data")
    }
    let lost = Set(original.keys).subtracting(projected.keys)
    for field in lost { original.removeValue(forKey: field) }
    try require((original as NSDictionary).isEqual(projected), "changed values or dropped nested data")
    return lost.isEmpty ? .equalValues : .drops(lost)
}

private func expected(_ shape: Shape, source: Object?) -> Reading {
    switch (reader, shape) {
    case (_, .hold), (.retained, .unknownV1), (.original, .protected), (.extended, .protected):
        return .blocked
    case (.original, .extended), (.original, .unknownV1):
        return .drops(Set((source ?? [:]).keys).subtracting(["version", "cleaned"]))
    case (.extended, .unknownV1):
        return .drops(["notAField"])
    default:
        return .equalValues
    }
}

// The same bytes can describe an ordinary history or a prior destructive
// rewrite. Only an independent earlier witness can establish this difference.
private func checkHistory(_ inputs: [String: Data]) throws {
    func get(_ name: String) throws -> Object {
        guard let bytes = inputs[name], let fields = object(bytes) else { throw Stop.evidence }
        return fields
    }
    try require(inputs["plain"] == inputs["plain-roundtrip"], "plain witness")
    try require(inputs["plain"] == inputs["refusal-stripped"], "indistinguishable v1")
    try require(inputs["protected-refusal"] == inputs["protected-after-attempt"], "refused writer")
    let facts = ["phoneResults", "phoneReturns", "hostSequence", "hostStamps"]
    for (name, removed) in [("refusal", ["phoneResults", "hostSequence"]), ("returned", facts)] {
        var original = try get(name)
        for key in removed { try require(original.removeValue(forKey: key) != nil, "absent witness") }
        try require((original as NSDictionary).isEqual(try get(name + "-stripped")), "legacy rewrite")
        print("EARLIER-REWRITE", name, "lost", removed.joined(separator: ","))
    }
    for (before, after) in [("in-progress", "protected-progress"), ("move", "protected-move")] {
        var kept = try get(after)
        let initial = try get(before)
        try require(kept.removeValue(forKey: "version") as? Int == 3, "missing protected version")
        try require(kept.removeValue(forKey: "protectedFields") as? [String] ==
                    facts.filter { initial[$0] != nil }, "missing protected facts")
        kept["version"] = 1
        try require((kept as NSDictionary).isEqual(initial), "migration changed facts")
    }
    let proposal = try get("proposal-only")
    try require((proposal["cleaned"] as? [Any])?.isEmpty == true &&
                proposal["phoneResults"] == nil && proposal["hostSequence"] as? Int == 1, "empty vs absent")
    try require((try get("v3-empty")["phoneResults"] as? Object)?.isEmpty == true, "empty extension")
    print("HISTORY", "plain=plain-roundtrip=refusal-stripped", "one-file-history=unknown")
    print("HISTORY", "protected-refusal=protected-after-attempt", "move-and-in-progress=preserved")
}

private func describe(_ source: Object?, _ result: Reading) -> String {
    guard let source else { return "raw-version=unknown raw-cleaned=unknown raw-receipts=unknown hold" }
    let version = (source["version"] as? Int).map(String.init) ?? "unknown"
    let rows = (source["cleaned"] as? [Any]).map { String($0.count) } ?? "unknown"
    let receipts = (source["phoneResults"] as? Object).map { String($0.count) } ??
        (source["phoneResults"] == nil ? "absent" : "unknown")
    let state: String
    switch result {
    case .blocked: state = "hold"
    case .drops: state = "loss-on-encoding"
    case .equalValues:
        state = Set(source.keys) == ["version", "cleaned"] ? "history-unproven" : "preserve-separately"
    }
    return "raw-version=\(version) raw-cleaned=\(rows) raw-receipts=\(receipts) \(state)"
}

private func run(_ folder: URL) throws {
    let inputs = try readInputs(folder)  // refuse missing evidence before read() can return a default
    var byDigest = [String: Reading]()
    for fixture in fixtures {
        guard let data = inputs[fixture.name] else { throw Stop.evidence }
        let source = object(data)
        let file = folder.appendingPathComponent(fixture.name + ".sample")
        let witness = inputs[fixture.name + "-stripped"] ?? inputs[fixture.name + "-roundtrip"]
        let current = try byDigest[fixture.sha] ?? inspect(file, source, oldSnapshot: reader == .original ? witness : nil)
        byDigest[fixture.sha] = current
        try require(current == expected(fixture.shape, source: source), fixture.name + " " + current.label)
        print(reader.rawValue, fixture.name, current.label, describe(source, current))
    }
    try checkHistory(inputs)
    try require(try readInputs(folder) == inputs, "inputs changed")
    print("PASS", reader.rawValue, fixtures.count, "copies", byDigest.count,
          "distinct", "format-only", "no replacement decision")
}

@main private enum CacheRetentionRead {
    static func main() {
        do {
            guard CommandLine.arguments.count == 2 else { throw Stop.evidence }
            try run(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        } catch Stop.mismatch(let check) {
            print("FAIL", reader.rawValue, check)
            exit(1)
        } catch {
            print("HOLD", reader.rawValue, "missing, changed or unreadable test evidence")
            exit(4)
        }
    }
}
