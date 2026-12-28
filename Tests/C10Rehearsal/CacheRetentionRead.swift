// Standalone, read-only compatibility rehearsal. Build this file separately
// against each recorded MacFreeSpace module. The sole argument is an explicit
// SyntheticRetentionInputs directory with the pinned .sample copies below.
// Run rehearse.py to build this tool and the path-free sample set.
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
    ("refusal", .extended, "e69361e75ed0fa09332cbe2bb123e9ceacc48b9c74966a9d04f1234a7c7335ad"),
    ("refusal-stripped", .plain, "bb7b1ea1a70586f14c44eb90c49341c71c0070950f832fa7b65a209830388b5b"),
    ("returned", .extended, "7e5cc8d7f7a542006a0ff18433db1e2f34689a016cdf7c8687d784c543a43f06"),
    ("returned-stripped", .plain, "bec67d94cedfec669854ced6ecfdd844a7fd33e391842e36a0f1af0b049b15f6"),
    ("in-progress", .extended, "430d228487cbbf1d20d8e210eb43728abe870dc6132cd6f84a2d939317ac7797"),
    ("protected-progress", .protected, "0c5e07bc63ef5ca8d210d0b98d322da3a087a4d786127d6d7684555d1fe44491"),
    ("protected-refusal", .protected, "a71c116f63f6dfeb7ed2018153fff98093ced48a4eda1c622d8621f42c18acfc"),
    ("protected-after-attempt", .protected, "a71c116f63f6dfeb7ed2018153fff98093ced48a4eda1c622d8621f42c18acfc"),
    ("proposal-only", .protected, "723fa5c899be724a5605236eef763ee03d8f8d58be897642b9540ff1909824ec"),
    ("move", .extended, "fe7c62d9b0b194dbad9cbfe6125189c548867d5aec7fd1b1eefb7a93c8910130"),
    ("protected-move", .protected, "ddc97992eea197e53cc8390d83563e7404a0db7eb29e1268d5aab603d537da7b"),
    ("partial-move", .protected, "fe7d7c5a18f520df74a213fba9da6535701e63661f4be1f11c065da84cde8b6e"),
    ("no-completion", .protected, "9c2874362d8cf2eee216bf6dea11fbec1faa7b3f9c63dd57fc76b11ca256e55a"),
    ("v1-future", .unknownV1, "1946cf131216785f3723f7adb89f6f2214521a08851254bff5104a834539e165"),
    ("v3-future", .hold, "c0bd88632b103a143161151600561972f4e12c5d1fdd21da1eb1b484ec83a738"),
    ("v2", .hold, "ab792f46423bfe428066dff59fdfb8a625c38a76de5f1fe6c62abf22f5da2a2f"),
    ("v4", .hold, "70a1fa4039b88b934817dc0a52812e4d73d492ac784eeef19227fd7a9026355a"),
    ("v3-partial", .hold, "49643b7c58a6c481c488e24efefd619fdf59e178d178ab14a89c6175de337eef"),
    ("v3-missing", .hold, "cdb0e7707db62d4cb63010a7167416a7899e5a120870c295c64b75a3d15a3226"),
    ("v3-empty", .hold, "36219b75be4fbd8268264d62aecd4e3b4dc1295095155ed9d389cb716cdc7ed5"),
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

// ReturnProgress uses sets. Compare all indices, including duplicates in the
// raw input, without depending on per-process Swift hash iteration order.
private func comparable(_ raw: Object) -> NSDictionary {
    var copy = raw
    if var progress = copy["phoneReturns"] as? [String: Object] {
        for (id, var row) in progress {
            for name in ["inFlight", "finished"] {
                if let values = row[name] as? [Int] { row[name] = values.sorted() }
            }
            progress[id] = row
        }
        copy["phoneReturns"] = progress
    }
    return copy as NSDictionary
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
    try require(comparable(original).isEqual(comparable(projected)), "changed values or dropped nested data")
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
