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

    /// The stated need in bytes, from what was typed in gigabytes; nil when empty or not a number above zero.
    public static func bytes(gigabytes text: String) -> UInt64? {
        guard let value = Double(text.trimmingCharacters(in: .whitespaces)), value > 0, value < 1e6 else { return nil }
        return UInt64(value * 1e9)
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
            Picker(t("다음 작업", "Next Job"), selection: $job) {
                Text(t("선택 안 함", "None")).tag(StorageJobKey?.none)
                ForEach(jobs, id: \.self) { key in Text(Self.label(key)).tag(StorageJobKey?.some(key)) }
            }
            TextField(t("필요량 GB (선택)", "Need in GB (optional)"), text: $need)
                .disabled(job == nil)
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
