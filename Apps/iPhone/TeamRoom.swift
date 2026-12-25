import MacLoungeKit
import SwiftUI

/// A team.v1 card the Mac is waiting on, said in the room's notice spot with a way to review it.
struct TeamNotice {
    let text: String
    let review: () -> Void
}

/// The notice line: the card's own title and a Review button, each at least 44 points tall.
struct TeamNoticeLine: View {
    let notice: TeamNotice

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { title; button }
            VStack(alignment: .leading, spacing: 6) { title; button }
        }
        .font(.footnote.weight(.semibold))
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 4)
        .frame(minHeight: 52)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("teamNoticeLine")
    }

    private var title: some View {
        Text(verbatim: notice.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("teamNotice")
    }

    private var button: some View {
        Button(action: notice.review) {
            Text("Review")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .background(TeamPalette.approve, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the decision")
        .accessibilityIdentifier("team-review")
    }
}

/// Colors of the decision screen. Text on each fill keeps at least 4.5:1.
enum TeamPalette {
    /// Mint, under black text (about 14:1).
    static let approve = Color(red: 0.60, green: 0.87, blue: 0.70)
}
