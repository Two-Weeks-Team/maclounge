import AppKit
import MacLoungeKit
import SwiftUI

/// The free space level below which the cat suggests reviewing files, and the current suggestion.
struct LowSpaceSettings: View {
    @ObservedObject var link: MacLink
    @State private var nextJob: StorageJobKey?
    @State private var need = ""
    @State private var cleanupNote: String?

    var body: some View {
        let saveNotice = link.diskSettingsSave.notice(goal: link.storageTarget, threshold: link.lowSpaceThreshold,
                                                      size: Self.gigabytes)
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
            if let saveNotice {
                Label {
                    Text(saveNotice).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                .font(.footnote)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(saveNotice))
                .accessibilityIdentifier("diskSettingsSaveNotice")
            }
            // Asked at any moment, answered from the readings here; parts that cannot be worked out say so.
            DisclosureGroup("Disk Now") {
                DiskNowPanel(korean: false,
                             lines: link.storageAnswer(korean: false, next: nextJob, need: need),
                             goal: Binding(get: { link.storageTarget }, set: { link.setStorageTarget($0) }),
                             jobs: link.storageJobKeys, job: $nextJob, need: $need)
            }
            .font(.footnote)
            // Closed unless the person picks a folder. Each file asked about gets its own approval card in the
            // lounge, checked again right before anything moves; a move to the shelf can be put back.
            DisclosureGroup("Cleanup Proposals") {
                Toggle("Let the Lounge Propose Cleanup in One Folder", isOn: Binding(
                    get: { link.cleanupFolder != nil },
                    set: { on in link.allowCleanup(in: on ? Self.chooseFolder() : nil) }))
                Text(link.cleanup.status).font(.caption)
                    .foregroundStyle(link.cleanup.confirmed ? Color.secondary : Color.orange)
                if link.cleanup.needsSending {
                    Button("Send Again") { link.sendCleanupChoice() }
                }
                if let folder = link.cleanupFolder {
                    Text(folder.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    HStack {
                        Button("Ask to Check a File…") { ask(in: folder, want: "inspect") }
                        Button("Ask to Move a File to the Shelf…") { ask(in: folder, want: "trash") }
                    }
                    .disabled(!link.cleanup.canPropose)
                    // Only what the lounge's ledger holds as moved and not yet put back, in this folder.
                    ForEach(link.cleanup.restorable, id: \.self) { file in
                        HStack {
                            Text(file.path).font(.caption).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Ask to Put Back") { cleanupNote = link.proposeCleanup(path: file.path, want: "restore") }
                                .disabled(!link.cleanup.canPropose)
                        }
                    }
                    Text("Nothing moves until you approve its card in the Lounge. A move to the shelf frees no space yet.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let cleanupNote { Text(cleanupNote).font(.caption).foregroundStyle(.orange) }
            }
            .font(.footnote)
        }
        .onChange(of: saveNotice, initial: true) { previous, notice in
            guard notice != nil || previous != nil else { return }
            AccessibilityNotification.Announcement(notice ?? "Disk settings warning cleared.").post()
        }
    }

    private func ask(in folder: URL, want: String) {
        let panel = NSOpenPanel()
        panel.directoryURL = folder
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        cleanupNote = link.proposeCleanup(file, want: want)
    }

    private static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Allow"
        return panel.runModal() == .OK ? panel.url : nil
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
