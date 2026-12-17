#if canImport(SwiftUI)
import SwiftUI

/// "How is the disk doing?" with the person's own goal (off unless they set one) and a next job to check room for,
/// either one run before or with a stated need. It only shows what `lines` says; nothing here reads or changes the disk.
public struct DiskNowPanel: View {
    public let korean: Bool
    public let lines: [String]
    @Binding public var goal: UInt64?
    public let jobs: [StorageJobKey]
    @Binding public var job: StorageJobKey?
    @Binding public var need: String

    public static let goalStep: UInt64 = 10_000_000_000
    public static let goalRange: ClosedRange<UInt64> = 10_000_000_000...4_000_000_000_000
    /// Where the goal starts when it is turned on; the person sets their own.
    public static let goalStart: UInt64 = 50_000_000_000

    public init(korean: Bool, lines: [String], goal: Binding<UInt64?>, jobs: [StorageJobKey], job: Binding<StorageJobKey?>,
                need: Binding<String>) {
        self.korean = korean; self.lines = lines; _goal = goal; self.jobs = jobs; _job = job; _need = need
    }

    func t(_ ko: String, _ en: String) -> String { korean ? ko : en }

    public static func label(_ key: StorageJobKey) -> String {
        [key.project, key.tool, key.version].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Names for a list of jobs: project, tool and version, and where two share those, the conditions that tell them
    /// apart (system, model, isolation, recording). Different paths are told apart by number only, never shown.
    public static func labels(_ keys: [StorageJobKey], korean: Bool) -> [StorageJobKey: String] {
        var out: [StorageJobKey: String] = [:]
        let groups = Dictionary(grouping: keys, by: label)
        for (name, same) in groups {
            guard same.count > 1 else { out[same[0]] = name; continue }
            let paths = Array(Set(same.map(\.path))).sorted()
            for key in same {
                var parts: [String] = []
                func differs(_ f: (StorageJobKey) -> String) -> Bool { Set(same.map(f)).count > 1 }
                if differs(\.os) { parts.append(key.os.isEmpty ? "OS -" : key.os) }
                if differs(\.model) { parts.append(key.model.isEmpty ? (korean ? "모델 -" : "model -") : key.model) }
                if differs(\.isolation) { parts.append(key.isolation.isEmpty ? (korean ? "격리 -" : "isolation -") : key.isolation) }
                if differs(\.capture) {
                    let v = key.capture.lowercased()
                    parts.append(korean ? "녹화 " + (v == "on" ? "켬" : v == "off" ? "끔" : v.isEmpty ? "-" : v)
                                        : "recording " + (v.isEmpty ? "-" : v))
                }
                if differs(\.path), let i = paths.firstIndex(of: key.path) { parts.append((korean ? "위치 " : "location ") + "\(i + 1)") }
                out[key] = name + " (" + parts.joined(separator: ", ") + ")"
            }
        }
        return out
    }

    /// What was typed as the need.
    public enum Need: Equatable, Sendable {
        case empty
        case bytes(UInt64)
        case invalid
        /// A comma that could group thousands or mark decimals (1,000): asked to be written plainly, no judgement.
        case ambiguous
    }

    /// Less than this is not a need anyone means; it is refused rather than read as nothing.
    public static let smallestNeed: UInt64 = 1_000_000

    /// Reads a need typed in gigabytes: a plain number is gigabytes; GB, G, TB and T are read as written; a comma may be
    /// the decimal mark. Anything else, zero or less, is invalid and gives no judgement.
    public static func need(_ text: String) -> Need {
        var s = text.trimmingCharacters(in: .whitespaces).uppercased()
        if s.isEmpty { return .empty }
        var scale = 1e9
        for (suffix, value) in [("TB", 1e12), ("GB", 1e9), ("T", 1e12), ("G", 1e9)] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            scale = value
            break
        }
        let commas = s.filter { $0 == "," }.count
        if commas > 0 {
            // 1,000 could be a thousand or one: only a comma before one or two digits reads as a decimal mark.
            guard commas == 1, !s.contains("."), let after = s.split(separator: ",", omittingEmptySubsequences: false).last,
                  (1...2).contains(after.count) else {
                return s.allSatisfy({ $0.isNumber || $0 == "," || $0 == "." }) ? .ambiguous : .invalid
            }
            s = s.replacingOccurrences(of: ",", with: ".")
        }
        guard !s.isEmpty, s.allSatisfy({ $0.isNumber || $0 == "." }), let value = Double(s), value > 0, value * scale < 1e15,
              UInt64(value * scale) >= smallestNeed else {
            return .invalid
        }
        return .bytes(UInt64(value * scale))
    }

    /// The stated need in bytes; nil when empty or invalid.
    public static func bytes(gigabytes text: String) -> UInt64? {
        if case let .bytes(n) = need(text) { return n }
        return nil
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(t("개인 여유 목표", "Free Space Goal"), isOn: Binding(get: { goal != nil },
                                                                      set: { goal = $0 ? (goal ?? Self.goalStart) : nil }))
            if let current = goal {
                Stepper(value: Binding(get: { current }, set: { goal = min(max($0, Self.goalRange.lowerBound), Self.goalRange.upperBound) }),
                        in: Self.goalRange, step: Int(Self.goalStep)) {
                    Text(t("목표 ", "Goal ") + String(format: "%.0fGB", Double(current) / 1e9)).monospacedDigit()
                }
            }
            let names = Self.labels(jobs, korean: korean)
            Picker(t("다음 작업", "Next Job"), selection: $job) {
                Text(t("새 작업 (이력 없음, 필요량으로 확인)", "New job (no history, by its need)")).tag(StorageJobKey?.none)
                ForEach(jobs, id: \.self) { key in Text(names[key] ?? Self.label(key)).tag(StorageJobKey?.some(key)) }
            }
            TextField(t("필요량 GB (예: 80, 80GB)", "Need in GB (e.g. 80, 80GB)"), text: $need)
            switch Self.need(need) {
            case .invalid:
                Text(t("필요량을 해석할 수 없습니다. 숫자와 GB 또는 TB로 적어 주세요.", "The need cannot be read. Use a number with GB or TB."))
                    .font(.footnote).foregroundStyle(.red)
            case .ambiguous:
                Text(t("쉼표가 천 단위인지 소수점인지 알 수 없습니다. 1000GB나 1TB처럼 적어 주세요.", "Is the comma a thousands separator or a decimal mark? Write it as 1000GB or 1TB."))
                    .font(.footnote).foregroundStyle(.red)
            default:
                EmptyView()
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(lines, id: \.self) { line in
                    Text(line).font(.footnote).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(t("디스크 지금", "Disk now"))
        }
    }
}
#endif
