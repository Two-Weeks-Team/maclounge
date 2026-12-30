import MacLoungeKit
import SwiftUI

/// One opened suggestion on one uninterrupted connection. A change in the live count does not replace it.
struct ReadGapPresentation: Identifiable, Equatable {
    enum Announcement: Equatable { case waiting, visible, quiet }
    let id: UUID
    let card: ReadGapCard
    var sending: ReadGapConsent.Choice?
    var unsaved: Bool
    var announcement: Announcement

    var heading: String {
        switch card.phase {
        case .pending: "Watch for missed readings?"
        case .accepted: card.active ? "Watching for missed readings" : "Watching is paused"
        case .rejected: "Not added"
        case .revoked: "Watching turned off"
        case .withdrawn: "Suggestion withdrawn"
        case .blocked:
            card.answer == nil && Date().timeIntervalSince1970 >= card.expires
                ? "This suggestion expired" : "This check is unavailable"
        }
    }

    var detail: String {
        switch card.phase {
        case .pending:
            "Your Mac can flag repeated failures. This won’t move files or stop work."
        case .accepted:
            card.active ? "Your Mac will flag this pattern if it happens again."
                : "Your Mac saved this check. It isn’t watching right now."
        case .rejected:
            "Your Mac won’t ask about this check again for this registration."
        case .revoked:
            "Your Mac removed this check from the watch list."
        case .withdrawn, .blocked:
            "Your Mac is no longer offering this check."
        }
    }
}

private struct ReadGapBadge: View {
    var body: some View {
        Image(systemName: "bell.fill")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(LoungeStyle.ink)
            .frame(width: 34, height: 34)
            .printed(LoungeStyle.butter, radius: 17, depth: 2)
            .accessibilityHidden(true)
    }
}

struct ReadGapListSection<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                ReadGapBadge()
                Text("Watch List")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
            }
            content()
        }
        .fixedSize(horizontal: false, vertical: true)
        .paperCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gap-watch-list")
    }
}

/// Checking the saved order is read-only. Only a newer, successfully stored card can offer a choice.
struct ReadGapHistoryNotice: View {
    let issue: ReadGapPhone.HistoryIssue
    let check: () -> Void

    private var message: String {
        switch issue {
        case .unavailable: "This iPhone couldn’t read or save the update. Choices are paused."
        case .unverified: "This iPhone can’t verify the saved update. Choices are paused."
        case .waiting: "Waiting for a newer reading from your Mac."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Free space readings").font(.headline)
            Text(message)
                .foregroundStyle(LoungeStyle.warning)
                .accessibilityIdentifier("gap-history-issue")
            Text("We retry on new readings. Checking again sends no choice.")
                .font(.callout)
                .foregroundStyle(LoungeStyle.muted)
            Button("Check Again", action: check)
                .buttonStyle(LoungeAction.neutral)
                .accessibilityHint("Checks the saved record on this iPhone.")
                .accessibilityIdentifier("gap-history-check")
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Acknowledging a tap is separate from the Mac returning a stored decision.
private struct ReadGapFeedback: View {
    let item: ReadGapPresentation

    var body: some View {
        if item.sending != nil {
            Text("Waiting for your Mac to confirm this choice.")
                .foregroundStyle(LoungeStyle.muted)
                .accessibilityIdentifier("gap-sending")
        } else if item.unsaved {
            Text(item.card.phase == .accepted
                 ? "Your Mac couldn’t save this change. The check is still on the list. Choose Stop Watching to try again."
                 : "Your Mac couldn’t save this choice. Nothing was added. Choose again to retry.")
                .foregroundStyle(LoungeStyle.warning)
                .accessibilityIdentifier("gap-unsaved")
        }
    }
}

private struct ReadGapDetection: View {
    let card: ReadGapCard

    var body: some View {
        if card.phase == .accepted, card.active, let count = card.detectedFailures {
            Text("It happened again. \(count) free space checks failed in a row.")
                .font(.headline)
                .foregroundStyle(LoungeStyle.warning)
                .accessibilityIdentifier("gap-recurrence")
        }
    }
}

/// A paused acceptance can still be revoked, even after the original invitation has expired.
private struct StopWatching: View {
    let link: PhoneLink
    let item: ReadGapPresentation

    var body: some View {
        if item.card.phase == .accepted {
            Button("Stop Watching") { link.chooseReadGap(.revoke, for: item) }
                .buttonStyle(LoungeAction.neutral)
                .disabled(item.sending != nil)
                .accessibilityHint("Removes missed free space readings from the watch list on your Mac.")
                .accessibilityIdentifier("gap-revoke")
        }
    }
}

struct ReadGapSetting: View {
    @ObservedObject var link: PhoneLink
    let item: ReadGapPresentation
    let review: () -> Void
    @AccessibilityFocusState(for: .voiceOver) private var noticeFocused: Bool

    var body: some View {
        ReadGapListSection {
            Text("Free space readings").font(.headline)
            Text(item.card.phase == .pending ? "Suggested · Not added" : item.heading)
                .accessibilityIdentifier("gap-list-status")
            ReadGapDetection(card: item.card)
            ReadGapFeedback(item: item)
                .accessibilityFocused($noticeFocused)
            if item.card.phase == .pending {
                Button("Review Suggestion", action: review)
                    .buttonStyle(LoungeAction.neutral)
                    .accessibilityIdentifier("gap-list-review")
            }
            StopWatching(link: link, item: item)
        }
        .onChange(of: item.unsaved) { _, failed in noticeFocused = failed }
    }
}

struct ReadGapReview: View {
    @ObservedObject var link: PhoneLink
    let opened: ReadGapPresentation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @AccessibilityFocusState(for: .voiceOver) private var headingFocused: Bool

    private var current: ReadGapPresentation? {
        guard let item = link.readGap, item.id == opened.id else { return nil }
        return item
    }

    private var heading: String {
        if link.readGapIssue != nil { return "Watch list unavailable" }
        guard let current else { return "This review is no longer available" }
        if current.unsaved { return "Choice not saved" }
        if current.sending != nil { return "Checking your choice" }
        return current.heading
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 10) {
                            ReadGapBadge()
                            Text(heading)
                                .font(.system(.title2, design: .rounded, weight: .bold))
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("gap-heading")
                                .accessibilityFocused($headingFocused)
                        }
                        .id("gap-heading")
                        if let item = current {
                            ReadGapFeedback(item: item)
                            details(item)
                            actions(item)
                        } else if let issue = link.readGapIssue {
                            ReadGapHistoryNotice(issue: issue, check: link.recheckReadGapHistory)
                        } else {
                            Text("This screen can’t send a choice. Close it and check Settings for the latest update.")
                                .accessibilityIdentifier("gap-unavailable")
                        }
                    }
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560, alignment: .leading)
                    .padding(19)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: heading, initial: true) { _, _ in
                    reader.scrollTo("gap-heading", anchor: .top)
                    headingFocused = true
                }
            }
            .foregroundStyle(LoungeStyle.text)
            .background(LoungeStyle.page.ignoresSafeArea())
            .navigationTitle("Free Space Readings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("gap-close")
                }
            }
        }
    }

    @ViewBuilder private func details(_ item: ReadGapPresentation) -> some View {
        if item.card.phase == .pending || item.card.phase == .accepted {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(item.card.phase == .pending ? "On your Mac" : "Original suggestion",
                              systemImage: "laptopcomputer")
                            .font(.subheadline.bold())
                        Text("\(item.card.failures) failed checks in a row")
                            .font(.system(.title2, design: .rounded, weight: .heavy)).monospacedDigit()
                            .accessibilityIdentifier("gap-failures")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    if item.card.phase == .pending, !type.isAccessibilitySize,
                       let cat = LoungeImages.swiftUI("living-bell-curious") {
                        cat.resizable().scaledToFit()
                            .frame(width: type > .large ? 96 : 130)
                            .background(Circle().fill(.white.opacity(0.5)))
                            .padding(.trailing, 8)
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(LoungeStyle.ink)
                .background(LoungeStyle.butter)
                Rectangle().fill(LoungeStyle.ink).frame(height: 1.5)
                Text("Your Mac couldn’t measure free disk space.")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .accessibilityIdentifier("gap-reading")
            }
            .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
            .printed(LoungeStyle.surface)
        }
        ReadGapDetection(card: item.card)
        Text(item.detail).accessibilityIdentifier("gap-effect")
    }

    @ViewBuilder private func actions(_ item: ReadGapPresentation) -> some View {
        if item.card.phase == .pending {
            let deadline = Date(timeIntervalSince1970: item.card.expires)
            Text("Choose by \(deadline.formatted(date: .abbreviated, time: .standard))")
                .font(.headline)
                .accessibilityIdentifier("gap-deadline")
            if item.sending == nil {
                Text("Stop watching anytime in Settings. Close leaves this suggestion there. Don’t Add declines it for this registration.")
                    .font(.callout).foregroundStyle(LoungeStyle.muted)
                    .accessibilityIdentifier("gap-consequences")
                Button("Add to Watch List") { link.chooseReadGap(.accept, for: item) }
                    .buttonStyle(LoungeAction())
                    .accessibilityIdentifier("gap-accept")
                Button("Don’t Add") { link.chooseReadGap(.reject, for: item) }
                    .buttonStyle(LoungeAction.neutral)
                    .accessibilityHint("Declines this suggestion for this registration.")
                    .accessibilityIdentifier("gap-reject")
            }
        }
        StopWatching(link: link, item: item)
    }
}
