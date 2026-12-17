import MacLoungeKit
import SwiftUI

/// The free space level below which the cat suggests reviewing files, and the current suggestion.
struct LowSpaceSettings: View {
    @ObservedObject var link: MacLink
    @State private var nextJob: StorageJobKey?
    @State private var need = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Stepper(value: Binding(get: { link.lowSpaceThreshold },
                                   set: { link.setLowSpaceThreshold($0) }),
                    in: StorageLimits.thresholdRange, step: Int(StorageLimits.thresholdStep)) {
                Text("Suggest Reviewing Files Below \(Self.gigabytes(link.lowSpaceThreshold))")
                    .monospacedDigit()
            }
            .accessibilityValue(Self.gigabytes(link.lowSpaceThreshold))
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // Asked at any moment, answered from the readings here; parts that cannot be worked out say so.
            DisclosureGroup("Disk Now") {
                let korean = Locale.current.language.languageCode?.identifier == "ko"
                DiskNowPanel(korean: korean,
                             lines: link.storageAnswer(korean: korean, next: nextJob, stated: DiskNowPanel.bytes(gigabytes: need)),
                             goal: Binding(get: { link.storageTarget }, set: { link.setStorageTarget($0) }),
                             jobs: link.storageJobKeys, job: $nextJob, need: $need)
            }
            .font(.footnote)
        }
    }

    private var detail: String {
        if let alert = link.storageAlert {
            return ([alert.title] + alert.why).joined(separator: ". ") + "."
        }
        if let lowSpace = link.lowSpaceTitle {
            return link.sharesDiskSpace ? "\(lowSpace). Review files on the iPhone." : "\(lowSpace). Turn on disk space sharing to review files on the iPhone."
        }
        return "The cat lets you know once when free space stays below this level for two minutes."
    }

    static func gigabytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .decimal)
    }
}

extension MacLink {
    /// Shown in the menu and the window while a low-space suggestion is open.
    var lowSpaceTitle: String? {
        guard let notice = storageNotice, !notice.resolved else { return nil }
        let free = metrics?.diskFree.map { LowSpaceSettings.gigabytes($0) } ?? "Unknown"
        return "Low Disk Space: \(free) free"
    }
}
