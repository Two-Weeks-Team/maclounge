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
                } else if !flow.isWaiting {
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
            Text(flow.openSuggestion == nil ? "Disk Space Recovered" : "Low Disk Space")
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

    private var summary: String {
        let free = diskFree.map(Self.capacity) ?? "Unknown"
        guard let notice = flow.notice else { return "\(free) free on your Mac." }
        return notice.resolved
            ? "\(free) free on your Mac."
            : "\(free) free on your Mac, below \(Self.capacity(notice.threshold))."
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
        guard let result = flow.result else { return false }
        return result.outcome != .revealed && result.outcome != .moved
    }

    private var resultText: String? {
        if case let .unconfirmed(request) = flow.step {
            if case .move = request.kind {
                return "MacLounge could not confirm the move yet. It shows the result when your Mac answers."
            }
            return "MacLounge could not confirm the result."
        }
        guard let result = flow.result else { return nil }
        let name = result.file?.name ?? "The file"
        let disk = result.destination ?? "the other disk"
        switch result.outcome {
        case .revealed: return "\(name) is selected in Finder on your Mac."
        case .selectionDiffers: return "Finder shows a different selection. Nothing was moved."
        case .finderNotAllowed: return "Allow MacLounge to control Finder on your Mac, then try again."
        case .moved:
            let measured = result.freeBefore.flatMap { before in
                result.freeAfter.map { "\(Self.capacity(before)) → \(Self.capacity($0))" }
            } ?? "not measured"
            if let freed = result.freedBytes {
                return "Done. Moved \(name) to \(disk). Free space grew by \(Self.capacity(freed)) (\(measured))."
            }
            return "Done. Moved \(name) to \(disk). Free space on your Mac did not grow (\(measured))."
        case .conflict: return "\(disk) already has a file named \(name). Nothing was moved."
        case .sourceChanged: return "\(name) changed after it was listed. Nothing was moved."
        case .noRoom: return "\(disk) does not have room for \(name). Nothing was moved."
        case .needsAttention: return "Needs attention: \(name) is now on both disks. Check it on your Mac."
        case .busy: return "Your Mac is still working on the previous step."
        case .failed: return "The step failed. Nothing was moved."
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

    var body: some View {
        NavigationStack {
            Form {
                Section("File") {
                    LabeledContent("Name", value: file.name)
                    LabeledContent("Size", value: StorageCard.capacity(file.bytes))
                    LabeledContent("From", value: "\(folder) on your Mac")
                }
                Section {
                    Picker("To", selection: $destination) {
                        ForEach(destinations) { disk in
                            Text("\(disk.name) › \(StorageDestination.folderName)").tag(Optional(disk.id))
                        }
                    }
                    .pickerStyle(.inline)
                    .accessibilityIdentifier("moveDestination")
                } header: {
                    Text("Destination")
                } footer: {
                    Text("MacLounge copies the file, checks the copy, and only then removes the original. It never replaces a file that is already there.")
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
                        guard let disk = destinations.first(where: { $0.id == destination }) else { return }
                        move(disk)
                        dismiss()
                    }
                    .disabled(destination == nil)
                    .accessibilityIdentifier("approveMove")
                }
            }
            .onAppear { if destinations.count == 1 { destination = destinations[0].id } }
        }
    }
}
