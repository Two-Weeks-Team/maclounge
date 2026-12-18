import MacLoungeKit
import SwiftUI

/// The storage suggestion in the LCD. It takes the readings card's place and exactly its size.
struct StorageCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let flow: StorageFlow
    let diskFree: UInt64?
    let isLive: Bool
    @Binding var selected: String?
    let request: (StorageRequest.Kind) -> Void
    let reviewMove: (StorageFile) -> Void
    var checkAgain: () -> Void = {}
    var stopChecking: () -> Void = {}

    private var actionLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
    }

    var body: some View {
        ScrollViewReader { reader in
            content
                .onChange(of: selected) { _, id in
                    if let id { reader.scrollTo(id) }
                }
                .onChange(of: flow.unconfirmedReview?.id) { _, id in
                    if id != nil { reader.scrollTo(ScrollTarget.summary, anchor: .top) }
                }
                .onChange(of: flow.result?.request) { _, request in
                    guard request != nil else { return }
                    if let selected, hasFinderConfirmation, flow.revealed?.id == selected {
                        reader.scrollTo(selected)
                    } else {
                        reader.scrollTo(ScrollTarget.summary, anchor: .top)
                    }
                }
        }
    }

    private enum ScrollTarget { case summary }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                header.id(ScrollTarget.summary)
                if !flow.withheld, let sims = flow.simulators, sims.candidates > 0 {
                    // Counted only, and never started from here: removing a simulator cannot be undone.
                    Text("Test simulators: \(sims.candidates) could go (\(Self.capacity(UInt64(max(0, sims.candidateBytes))))). Review them in Disk Space on your Mac; removing one can’t be undone.")
                        .font(.caption)
                        .foregroundStyle(DeviceFinish.screenInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("storageSimulators")
                }
                if flow.reviewChanged {
                    Text("The file list has changed. Review files again to see your Mac’s current favorite folder.")
                        .font(.caption)
                        .foregroundStyle(DeviceFinish.screenInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("storageReviewChanged")
                }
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
                if let receipt = moveReceipt {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Last Move", systemImage: "checkmark.circle.fill")
                            .fontWeight(.semibold)
                            .foregroundStyle(DeviceFinish.signal)
                        actionLayout {
                            Text(verbatim: receipt.name)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let size = receipt.size {
                                Text(verbatim: size)
                                    .monospacedDigit()
                                    .layoutPriority(1)
                            }
                        }
                        Text(verbatim: "Moved to " + receipt.disk)
                        Text(verbatim: receipt.space)
                    }
                    .font(.caption)
                    .foregroundStyle(DeviceFinish.screenInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: receipt.summary))
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityIdentifier("storageResult")
                } else if !hasFinderConfirmation, let result = resultText {
                    Text(result)
                        .font(.caption)
                        .foregroundStyle(resultIsProblem ? DeviceFinish.warning : DeviceFinish.screenInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("storageResult")
                }
                if let review = flow.unconfirmedReview {
                    Text(review.kind == .scan
                         ? "Couldn’t load the file list. Try again when your Mac is connected."
                         : "Couldn’t confirm the Finder selection. Check the file on your Mac.")
                        .font(.caption)
                        .foregroundStyle(DeviceFinish.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("storageReviewProblem")
                }
                if flow.canCheckAgain || flow.canStopChecking {
                    // A move the Mac could not confirm: ask again now, or stop asking and check on the Mac.
                    // Neither sends the move again.
                    actionLayout {
                        if flow.canCheckAgain {
                            button("Check Again", identifier: "checkMoveAgain", action: checkAgain)
                        }
                        if flow.canStopChecking {
                            button("Stop Checking", identifier: "stopCheckingMove", action: stopChecking)
                                .accessibilityHint("Keeps the move unconfirmed. MacLounge never moves the file again.")
                        }
                    }
                }
                if let listing = flow.listing {
                    files(listing)
                } else if !flow.isWaiting, !flow.hidesNames {
                    if flow.notice == nil && flow.unresolvedMove == nil && !flow.reviewChanged {
                        Text("Review up to 8 of the largest files in your Mac’s favorite folder. Moving a file requires your confirmation.")
                            .font(.caption)
                            .foregroundStyle(DeviceFinish.screenInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("reviewScope")
                    }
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
                .foregroundStyle(flow.openSuggestion == nil && flow.pressure == nil ? DeviceFinish.signal : DeviceFinish.warning)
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
        // The stage the Mac judged comes first: it is the same card the Mac's menu shows.
        if let alert = flow.pressure { return alert.name }
        guard let notice = flow.notice else {
            if flow.unresolvedMove != nil { return "Moving a File" }
            return "Mac Disk Space"
        }
        if notice.resolved { return "Disk Space Recovered" }
        if let diskFree, diskFree >= notice.threshold { return "Disk Space Recovering" }
        return "Low Disk Space"
    }

    private var summary: String {
        if flow.withheld { return "Your Mac stopped sharing disk space, so its files are not shown here." }
        if let alert = flow.pressure {
            var free = "\(Self.capacity(alert.free)) free on your Mac"
            if let total = alert.total, total > 0 {
                free += String(format: " (%.1f%%)", Double(alert.free) * 100 / Double(total))
            }
            return ([free] + alert.why).joined(separator: ". ") + "."
        }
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
            // Keep actions with their file, even when the list fills the entire card.
            VStack(alignment: .leading, spacing: 8) {
                fileRow(file)
                if selected == file.id {
                    fileActions(file, listing: listing)
                }
            }
            .id(file.id)
        }
        button("List Again", identifier: "reviewFiles") { request(.scan) }
    }

    private func fileRow(_ file: StorageFile) -> some View {
        Button {
            selected = selected == file.id ? nil : file.id
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: selected == file.id ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected == file.id ? DeviceFinish.signal : DeviceFinish.screenInk)
                    .accessibilityHidden(true)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(file.name).fixedSize(horizontal: false, vertical: true)
                        Text(Self.capacity(file.bytes)).monospacedDigit().fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(file.name)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(Self.capacity(file.bytes))
                        .monospacedDigit()
                        .fontWeight(.semibold)
                }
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

    // A Finder confirmation belongs to one file. Don't repeat it above a different selection.
    private var hasFinderConfirmation: Bool {
        flow.result?.outcome == .revealed && flow.revealed != nil && !resultIsProblem
    }

    @ViewBuilder
    private func fileActions(_ file: StorageFile, listing: StorageReply) -> some View {
        if hasFinderConfirmation, flow.revealed?.id == file.id, let confirmation = resultText {
            Text(confirmation)
                .font(.caption)
                .foregroundStyle(DeviceFinish.screenInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("storageResult")
        }
        actionLayout {
            button("Show in Finder", identifier: "showInFinder") { request(.reveal(file: file.id)) }
            if flow.revealed?.id == file.id {
                button("Move…", identifier: "reviewMove") { reviewMove(file) }
                    .disabled((listing.destinations ?? []).isEmpty)
            }
        }
        if flow.revealed?.id == file.id {
            let disks = listing.destinations ?? []
            if disks.isEmpty {
                Text("Connect an external disk to your Mac to move this file.")
                    .font(.caption)
                    .foregroundStyle(DeviceFinish.screenInk)
            } else if !disks.contains(where: { $0.problem == nil }) {
                // Say why no connected disk can take the file, in the disk's own words.
                ForEach(disks) { disk in
                    Text(disk.problem ?? "")
                        .font(.caption)
                        .foregroundStyle(DeviceFinish.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("destinationProblem")
                }
            }
        }
    }

    private func button(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(minHeight: 44)
                .padding(.horizontal, 12)
                .background(DeviceFinish.signal.opacity(0.15), in: Capsule())
                .contentShape(Rectangle())
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.plain)
        .foregroundStyle(DeviceFinish.signal)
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
        if flow.checkingStopped { return true }
        if flow.unresolvedMove != nil, !flow.isWaiting || flow.lostMove != nil { return true }
        guard let result = flow.result else { return false }
        return result.outcome != .revealed && result.outcome != .moved
    }

    /// What the Mac said while it could not settle the move yet, such as a disk to connect.
    /// Withheld while disk space is not shared, because it names files and disks.
    private var checkDetail: String {
        guard !flow.hidesNames, let detail = flow.pendingCheck?.detail else { return "" }
        return " " + detail
    }

    private struct MoveReceipt {
        let name: String
        let size: String?
        let disk: String
        let space: String

        var summary: String {
            let file = size.map { "\(name) (\($0))" } ?? name
            return "Done. Moved \(file) to \(disk). \(space)"
        }
    }

    /// Use the same receipt for the visible lines and the spoken summary.
    private var moveReceipt: MoveReceipt? {
        guard !flow.hidesNames, !resultIsProblem, let result = flow.result, result.outcome == .moved else {
            return nil
        }
        let record = flow.move.flatMap { $0.request.id == result.request ? $0 : nil }
        let item = result.file ?? record?.file
        return MoveReceipt(name: item?.name ?? "the file",
                           size: item.map { Self.capacity($0.bytes) },
                           disk: result.destination ?? record?.destination ?? "the other disk",
                           space: spaceChange(result, detailsDue: flow.awaitingFullResult && record != nil))
    }

    // A file's logical size and the disk's net change can differ substantially.
    private func spaceChange(_ result: StorageReply, detailsDue: Bool) -> String {
        guard let before = result.freeBefore, let after = result.freeAfter else {
            return detailsDue ? "Getting the free space it measured from your Mac…" : "Free space was not measured."
        }
        let start = Self.capacity(before)
        let end = Self.capacity(after)
        let comparison = start == end ? "overall" : "(\(start) → \(end))"
        if let freed = result.freedBytes {
            return "Free space grew by \(Self.capacity(freed)) \(comparison)."
        }
        if before > after {
            return "Free space fell by \(Self.capacity(before - after)) \(comparison)."
        }
        return "Free space stayed at \(end)."
    }

    private var resultText: String? {
        if flow.checkingStopped, let result = flow.result {
            let name = flow.hidesNames ? "the file" : flow.move?.file.name ?? "the file"
            let detail = flow.hidesNames ? "" : result.detail.map { " " + $0 } ?? ""
            return "Not confirmed. MacLounge stopped asking your Mac about moving \(name) and never moves it again.\(detail) Check the file on your Mac."
        }
        if case let .unconfirmed(request) = flow.step, case .move = request.kind {
            return "Could not confirm the move yet. MacLounge asks your Mac for the result and never moves the file again." + checkDetail
        }
        if let lost = flow.unresolvedMove, !flow.isWaiting || flow.lostMove != nil {
            // While disk space is not shared, the move's general state shows without the file's name.
            let name = flow.hidesNames ? "the file" : lost.file.name
            return "Could not confirm moving \(name) yet. MacLounge asks your Mac for the result." + checkDetail
        }
        guard let result = flow.result else { return nil }
        let record = flow.move.flatMap { $0.request.id == result.request ? $0 : nil }
        let hidden = flow.hidesNames
        let name = hidden ? "The file" : result.file?.name ?? record?.file.name ?? "The file"
        let disk = hidden ? "the other disk" : result.destination ?? record?.destination ?? "the other disk"
        // Sharing resumed and the full result was asked for: what the phone holds is general, not unmeasured.
        let detailsDue = flow.awaitingFullResult && record != nil
        let hiddenWhy = flow.withheld ? "Your Mac is not sharing its name or free space now."
            : "Its name and free space show once your Mac answers and shares disk space."
        switch result.outcome {
        case .revealed: return "\(name) is selected in Finder on your Mac."
        case .selectionDiffers: return "Finder shows a different selection. Nothing was moved."
        case .finderNotAllowed:
            return "On your Mac, open System Settings → Privacy & Security → Automation. Turn on Finder under MacLounge, then tap Show in Finder again."
        case .moved:
            // While disk space is not shared only the general state shows.
            return "Done. The file was moved. \(hiddenWhy)"
        case .conflict:
            if hidden { return "The other disk already has a file with that name. Nothing was moved." }
            return "\(disk) already has a file named \(name). Nothing was moved."
        case .sourceChanged: return "\(name) changed after it was listed. Nothing was moved."
        case .noRoom:
            if hidden { return "The other disk does not have room for the file. Nothing was moved." }
            return "\(disk) does not have room for \(name). Nothing was moved."
        case .needsAttention:
            if hidden { return "Needs attention. Check the file on your Mac." }
            if result.detail == nil, detailsDue { return "Needs attention with \(name). Getting the details from your Mac…" }
            return "Needs attention: \(result.detail ?? "\(name) is now on both disks.") Check it on your Mac."
        case .interrupted:
            return "Your Mac stopped before moving \(name). \(hidden ? "Nothing was moved." : result.detail ?? "Nothing was moved.")"
        case .unsupportedDisk:
            if hidden { return "The other disk cannot keep the file safely. Nothing was moved." }
            return result.detail ?? "\(disk) cannot keep \(name) safely. Nothing was moved."
        case .unknown:
            return "Could not confirm what happened to \(hidden ? "the file" : name) yet. MacLounge asks your Mac again and never moves the file twice."
        case .notShared: return "Your Mac wasn’t sharing disk space when you requested this. Nothing was started."
        case .busy: return "Your Mac is still working on the previous step."
        case .failed: return hidden ? "The step failed. Nothing was moved." : result.detail ?? "The step failed. Nothing was moved."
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

    /// Format, size and free space, and the mount point when another disk has the same name, so the person
    /// can tell which disk this is on the Mac before approving.
    static func detail(of disk: StorageDestination, among disks: [StorageDestination]) -> String {
        let size = disk.totalBytes.map { "\(StorageCard.capacity($0)) disk" }
        let free = disk.freeBytes.map { "\(StorageCard.capacity($0)) free" } ?? "Free space unknown"
        let shared = disks.contains { $0.id != disk.id && $0.name == disk.name }
        let mount = shared ? disk.mountName.map { "Mounted as \($0)" } : nil
        return [disk.format, size, free, mount].compactMap { $0 }.joined(separator: " · ")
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
                                Text(Self.detail(of: disk, among: destinations))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let problem = disk.problem {
                                    Text(problem)
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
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
