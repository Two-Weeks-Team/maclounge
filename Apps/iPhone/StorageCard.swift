import MacLoungeKit
import SwiftUI

/// The storage suggestion in the LCD. It takes the readings card's place and exactly its size.
struct StorageCard: View {
    let flow: StorageFlow
    let diskFree: UInt64?
    let isLive: Bool
    @Binding var selected: String?
    let request: (StorageRequest.Kind) -> Void
    let reviewMove: (StorageFile) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                header
                if let step = waitingTitle {
                    HStack(spacing: 8) {
                        ProgressView().tint(DeviceFinish.signal)
                        Text(step)
                    }
                    .font(.caption)
                    .foregroundStyle(DeviceFinish.screenInk)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("storageProgress")
                }
                if let result = resultText {
                    Text(result)
                        .font(.caption)
                        .foregroundStyle(resultIsProblem ? DeviceFinish.warning : DeviceFinish.screenInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("storageResult")
                }
                if let listing = flow.listing {
                    files(listing)
                } else if !flow.isWaiting, !flow.withheld {
                    button("Review Files", identifier: "reviewFiles") { request(.scan) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("storageCard")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(flow.openSuggestion == nil ? DeviceFinish.signal : DeviceFinish.warning)
                .accessibilityAddTraits(.isHeader)
            Text(summary)
                .font(.caption)
                .foregroundStyle(DeviceFinish.screenInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("storageSummary")
    }

    private var title: String {
        if flow.withheld { return "Disk Space Not Shared" }
        guard let notice = flow.notice else { return "Moving a File" }
        if notice.resolved { return "Disk Space Recovered" }
        if let diskFree, diskFree >= notice.threshold { return "Disk Space Recovering" }
        return "Low Disk Space"
    }

    private var summary: String {
        if flow.withheld { return "Your Mac stopped sharing disk space, so its files are not shown here." }
        guard let diskFree else { return "Free space on your Mac is not available right now." }
        let free = Self.capacity(diskFree)
        guard let notice = flow.notice, !notice.resolved else { return "\(free) free on your Mac." }
        // Between the alert level and the recovery level the suggestion stays open on purpose.
        if diskFree >= notice.threshold {
            return "\(free) free on your Mac. This suggestion closes at \(Self.capacity(notice.recoveryLevel)) free."
        }
        return "\(free) free on your Mac, below \(Self.capacity(notice.threshold))."
    }

    @ViewBuilder
    private func files(_ listing: StorageReply) -> some View {
        let files = listing.files ?? []
        Text(files.isEmpty ? "No files to review in \(listing.folder ?? "the folder")." : "Largest files in \(listing.folder ?? "the folder")")
            .font(.caption.weight(.semibold))
            .foregroundStyle(DeviceFinish.screenInk)
        ForEach(files) { file in
            Button {
                selected = selected == file.id ? nil : file.id
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: selected == file.id ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected == file.id ? DeviceFinish.signal : DeviceFinish.screenInk)
                        .accessibilityHidden(true)
                    Text(file.name)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(Self.capacity(file.bytes))
                        .monospacedDigit()
                        .fontWeight(.semibold)
                }
                .font(.caption)
                .foregroundStyle(DeviceFinish.screenInk)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(flow.isWaiting)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(file.name)
            .accessibilityValue(Self.capacity(file.bytes))
            .accessibilityAddTraits(selected == file.id ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("storageFile")
        }
        if let file = files.first(where: { $0.id == selected }) {
            HStack(spacing: 8) {
                button("Show in Finder", identifier: "showInFinder") { request(.reveal(file: file.id)) }
                if flow.revealed?.id == file.id {
                    button("Move…", identifier: "reviewMove") { reviewMove(file) }
                        .disabled((listing.destinations ?? []).isEmpty)
                }
            }
            if flow.revealed?.id == file.id, (listing.destinations ?? []).isEmpty {
                Text("Connect an external disk to your Mac to move this file.")
                    .font(.caption)
                    .foregroundStyle(DeviceFinish.screenInk)
            }
        }
        button("List Again", identifier: "reviewFiles") { request(.scan) }
    }

    private func button(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .tint(DeviceFinish.signal)
            .frame(minHeight: 44)
            .disabled(!isLive || flow.isWaiting)
            .accessibilityIdentifier(identifier)
    }

    private var waitingTitle: String? {
        guard case let .waiting(request) = flow.step else { return nil }
        switch request.kind {
        case .scan: return "Listing files on your Mac…"
        case .reveal: return "Selecting the file in Finder…"
        case .move: return "Moving the file. The original stays until the copy is checked…"
        }
    }

    private var resultIsProblem: Bool {
        if case .unconfirmed = flow.step { return true }
        if flow.unresolvedMove != nil, !flow.isWaiting || flow.lostMove != nil { return true }
        guard let result = flow.result else { return false }
        return result.outcome != .revealed && result.outcome != .moved
    }

    private var resultText: String? {
        if case let .unconfirmed(request) = flow.step {
            if case .move = request.kind {
                return "Could not confirm the move yet. MacLounge asks your Mac for the result and never moves the file again."
            }
            return "Could not confirm the result."
        }
        if let lost = flow.unresolvedMove, !flow.isWaiting || flow.lostMove != nil {
            return "Could not confirm moving \(lost.file.name) yet. MacLounge asks your Mac for the result."
        }
        guard let result = flow.result else { return nil }
        let record = flow.move.flatMap { $0.request.id == result.request ? $0 : nil }
        let name = result.file?.name ?? record?.file.name ?? "The file"
        let disk = result.destination ?? record?.destination ?? "the other disk"
        switch result.outcome {
        case .revealed: return "\(name) is selected in Finder on your Mac."
        case .selectionDiffers: return "Finder shows a different selection. Nothing was moved."
        case .finderNotAllowed: return "Allow MacLounge to control Finder on your Mac, then try again."
        case .moved:
            let done = "Done. Moved \(name) to \(disk)."
            guard result.isMeasured, let before = result.freeBefore, let after = result.freeAfter else {
                return flow.withheld ? "\(done) Free space is not shared." : "\(done) Free space was not measured."
            }
            let measured = "\(Self.capacity(before)) → \(Self.capacity(after))"
            if let freed = result.freedBytes {
                return "\(done) Free space grew by \(Self.capacity(freed)) (\(measured))."
            }
            return "\(done) Free space on your Mac has not grown yet (\(measured))."
        case .conflict: return "\(disk) already has a file named \(name). Nothing was moved."
        case .sourceChanged: return "\(name) changed after it was listed. Nothing was moved."
        case .noRoom: return "\(disk) does not have room for \(name). Nothing was moved."
        case .needsAttention:
            return "Needs attention: \(result.detail ?? "\(name) is now on both disks.") Check it on your Mac."
        case .interrupted: return "Your Mac stopped before moving \(name). \(result.detail ?? "Nothing was moved.")"
        case .unsupportedDisk: return result.detail ?? "\(disk) cannot keep \(name) safely. Nothing was moved."
        case .unknown: return "Your Mac has no record of moving \(name), so nothing was moved."
        case .notShared: return "Your Mac is not sharing disk space now, so nothing was started."
        case .busy: return "Your Mac is still working on the previous step."
        case .failed: return result.detail ?? "The step failed. Nothing was moved."
        case .listed: return nil
        }
    }

    static func capacity(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .decimal)
    }
}

/// Shows exactly what will move and where before anything moves.
struct StorageMoveApproval: View {
    let file: StorageFile
    let folder: String
    let destinations: [StorageDestination]
    let move: (StorageDestination) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var destination: String?

    private var usable: [StorageDestination] { destinations.filter { $0.problem == nil } }

    /// Format and free space, so two disks with the same name can be told apart.
    static func detail(of disk: StorageDestination) -> String {
        let free = disk.freeBytes.map { "\(StorageCard.capacity($0)) free" } ?? "Free space unknown"
        let parts = [disk.format, free] + (disk.problem == nil ? [] : ["Cannot keep files safely"])
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("File") {
                    LabeledContent("Name", value: file.name)
                    LabeledContent("Size", value: StorageCard.capacity(file.bytes))
                    if let modified = file.modified {
                        LabeledContent("Modified", value: modified.formatted(date: .abbreviated, time: .shortened))
                    }
                    LabeledContent("From", value: "\(folder) on your Mac")
                }
                Section {
                    Picker("To", selection: $destination) {
                        ForEach(destinations) { disk in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(disk.name) › \(StorageDestination.folderName)")
                                Text(Self.detail(of: disk))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                            .tag(Optional(disk.id))
                            .disabled(disk.problem != nil)
                        }
                    }
                    .pickerStyle(.inline)
                    .accessibilityIdentifier("moveDestination")
                } header: {
                    Text("Destination")
                } footer: {
                    Text("MacLounge copies the file with its permissions and attributes, checks the copy on the disk, and only then removes the original. It never replaces a file that is already there.")
                }
                ForEach(destinations.filter { $0.problem != nil }) { disk in
                    Text(disk.problem ?? "")
                        .font(.caption)
                        .accessibilityIdentifier("destinationProblem")
                }
            }
            .navigationTitle("Move File?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("cancelMove")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        guard let disk = usable.first(where: { $0.id == destination }) else { return }
                        move(disk)
                        dismiss()
                    }
                    .disabled(!usable.contains { $0.id == destination })
                    .accessibilityIdentifier("approveMove")
                }
            }
            .onAppear { if usable.count == 1 { destination = usable[0].id } }
        }
    }
}
