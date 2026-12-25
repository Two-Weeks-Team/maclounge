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
    /// The TV's screen and its quieter text (about 10:1 on it); the new value in mint.
    static let tv = Color(red: 0.07, green: 0.09, blue: 0.14)
    static let tvSoft = Color(white: 0.78)
    static let tvNew = Color(red: 0.55, green: 0.90, blue: 0.72)
    /// The wooden board, its quieter text and its dark buttons, under white text.
    static let board = Color(red: 0.29, green: 0.18, blue: 0.13)
    static let boardSoft = Color(white: 0.86)
    static let quiet = Color(red: 0.13, green: 0.08, blue: 0.06)
}


/// The decision screen's parts drawn into the room: what changes on the TV, the deadline or state in the drawer, and
/// the choices on a board over the bowls. At large text sizes everything moves to one board outside the drawing.
struct TeamDecision {
    let screen: TeamDecisionScreen
    let decide: (TeamDecisionScreen.Action) -> Void
    let close: () -> Void
}

/// On the TV: the card's title, its file, and the change from one value to the other.
struct TeamTV: View {
    let screen: TeamDecisionScreen

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: screen.headline)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let target = screen.target {
                    Text(verbatim: target).font(.system(size: 12, weight: .medium)).foregroundStyle(TeamPalette.tvSoft)
                }
            }
            if let change = screen.change {
                HStack(alignment: .bottom) {
                    TeamValue(label: "From", value: change.from, tint: .white)
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.right").font(.system(size: 18, weight: .semibold))
                        .padding(.bottom, 8).accessibilityHidden(true)
                    Spacer(minLength: 4)
                    TeamValue(label: "To", value: change.to, tint: TeamPalette.tvNew)
                }
            }
            if let version = screen.version {
                Text(verbatim: version).font(.system(size: 12, weight: .medium)).foregroundStyle(TeamPalette.tvSoft)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(width: 286, height: 152, alignment: .topLeading)
        .foregroundStyle(.white)
        .background(TeamPalette.tv, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("teamTV")
    }
}

private struct TeamValue: View {
    let label, value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label).font(.system(size: 12, weight: .medium)).foregroundStyle(TeamPalette.tvSoft)
            Text(verbatim: value).font(.system(size: 30, weight: .bold)).foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
    }
}

/// In the drawer under the TV: when the decision is due, or the state the card is in.
struct TeamDrawer: View {
    let drawer: TeamDecisionScreen.Drawer?
    let dark: Bool

    var body: some View {
        HStack {
            if let drawer {
                Text(verbatim: drawer.label).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(verbatim: drawer.value).font(.system(size: 17, weight: .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(width: 190, height: 46)
        .foregroundStyle(dark ? Color.white : DeviceFinish.caseInk)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("teamDrawer")
    }
}

/// The board with the sentences and the choices the card allows. `expanded` also carries what the TV and the drawer
/// show, for the large-text layout where those stay out of the drawing. In the room it keeps one height for every
/// state, so the board always covers the bowls' place and stops below the cushion.
struct TeamBoard: View {
    let decision: TeamDecision
    var expanded = false

    private var screen: TeamDecisionScreen { decision.screen }

    /// The sentences are one element named for the state, so tests and VoiceOver meet them together.
    private var mark: String {
        switch screen.phase {
        case .saved: "team-readback"
        case .onHold: "team-hold"
        case .unconfirmed: "team-unconfirmed"
        case .disconnected: "team-disconnected"
        case .changed: "team-changed"
        case .expired: "team-expired"
        default: "teamMessage"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: expanded ? 12 : 10) {
            if expanded { details }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(screen.message.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(mark)
            choices
            if let footnote = screen.footnote {
                Text(verbatim: footnote).font(expanded ? .footnote : .system(size: 13))
                    .foregroundStyle(TeamPalette.boardSoft)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
        }
        .font(expanded ? .body : .system(size: 15))
        .foregroundStyle(.white)
        .padding(expanded ? 20 : 16)
        .frame(maxWidth: .infinity, minHeight: expanded ? nil : TeamBoard.roomHeight, alignment: .topLeading)
        .background(TeamPalette.board, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("teamBoard")
    }

    /// From just below the cushion (the floor line is at 664) to the bottom edge of the 390 × 844 room.
    static let roomHeight: CGFloat = 176

    @ViewBuilder private var details: some View {
        Text(verbatim: screen.headline).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
        if let target = screen.target { Text(verbatim: target).foregroundStyle(TeamPalette.boardSoft) }
        if let change = screen.change {
            Text(verbatim: "From \(change.from) to \(change.to)").font(.title3.weight(.bold))
        }
        if let version = screen.version { Text(verbatim: version).foregroundStyle(TeamPalette.boardSoft) }
        if let drawer = screen.drawer { Text(verbatim: "\(drawer.label): \(drawer.value)") }
    }

    @ViewBuilder private var choices: some View {
        if screen.actions == [.reject, .approve] {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { reject; approve }
                VStack(spacing: 10) { approve; reject }
            }
        } else if screen.actions == [.revoke] {
            choice("Undo", role: .revoke, fill: TeamPalette.quiet, ink: .white)
        } else if screen.phase != .deciding, screen.phase != .undoWindow {
            Button(action: decision.close) { label("Back to the room", fill: TeamPalette.approve, ink: .black) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("team-back")
        }
    }

    private var reject: some View { choice("Reject", role: .reject, fill: TeamPalette.quiet, ink: .white) }
    private var approve: some View { choice("Approve", role: .approve, fill: TeamPalette.approve, ink: .black) }

    private func choice(_ title: String, role: TeamDecisionScreen.Action, fill: Color, ink: Color) -> some View {
        Button { decision.decide(role) } label: { label(title, fill: fill, ink: ink) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("team-" + role.rawValue)
    }

    private func label(_ title: String, fill: Color, ink: Color) -> some View {
        Text(title)
            .font(expanded ? .headline : .system(size: 17, weight: .semibold))
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
    }
}
