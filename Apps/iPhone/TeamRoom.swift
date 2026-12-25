import MacLoungeKit
import SwiftUI

/// Something the cat tells the user about one of its signals: a sentence, the request's own title when there is one,
/// and what the button in the bubble opens.
struct CatCall: Equatable {
    let signal: CatSignal
    /// One per request or warning: the cat draws attention once for it.
    let id: String
    let text: String
    var title: String? = nil
    var actionTitle = "Review"
    var actionID = "team-review"
    let act: (() -> Void)?

    static func == (a: CatCall, b: CatCall) -> Bool {
        a.signal == b.signal && a.id == b.id && a.text == b.text && a.title == b.title && (a.act == nil) == (b.act == nil)
    }

    /// Where the cat is when it says this, for VoiceOver's one announcement.
    var place: String { signal == .wand ? "The cat is on the TV" : "The cat is in the box" }
}

/// The cat's speech bubble. In the room it points at the cat; at large text sizes it sits above the room at the
/// reader's text size and is not closed by itself.
struct CatBubble: View {
    let call: CatCall
    var expanded = false
    /// Which side the tail is on, toward the cat. Nil leaves it out, as while the cat visits the Mac.
    var tail: Edge? = nil

    /// In the room the bubble keeps to the space it has; a long request title leaves out the opening sentence first,
    /// as the signal's own name still says what it means.
    var maxHeight: CGFloat? = nil

    var body: some View {
        if let maxHeight, !expanded {
            ViewThatFits(in: .vertical) {
                content(opening: true)
                content(opening: false)
            }
            .frame(maxHeight: maxHeight, alignment: .top)
        } else {
            content(opening: true)
        }
    }

    private func content(opening: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if opening || call.title == nil {
                Text(verbatim: call.text)
                    .font(expanded ? .body : .system(size: 15, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let title = call.title {
                Text(verbatim: title)
                    .font(expanded ? .headline : .system(size: 17, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("teamNotice")
            }
            if let act = call.act {
                Button(action: act) {
                    Text(call.actionTitle)
                        .font(expanded ? .headline : .system(size: 16, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(TeamPalette.approve, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(call.actionID)
            }
        }
        .foregroundStyle(TeamPalette.bubbleInk)
        .padding(expanded ? 14 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TeamPalette.bubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: tail == .bottom ? .bottom : .bottomLeading) {
            if let tail {
                BubbleTail()
                    .fill(TeamPalette.bubble)
                    .frame(width: 18, height: 14)
                    .rotationEffect(.degrees(tail == .leading ? 90 : 0))
                    .offset(x: tail == .leading ? -14 : 0, y: tail == .leading ? -26 : 13)
                    .accessibilityHidden(true)
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .onTapGesture { call.act?() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("catBubble")
    }
}

/// A downward point under the bubble; turned for a tail on the side.
private struct BubbleTail: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// The fishing wand for a waiting decision: a rod under the header, a line, and a feather that comes down to the TV's
/// top beside the cat. Drawn here in the room's wood and soft colors; it comes down once and then stays still.
struct FishingWand: View {
    let call: CatCall
    let reduceMotion: Bool
    let tap: () -> Void
    @State private var down = false

    /// Where the feather hangs, to the right of the cat on the TV's top.
    static let featherX: CGFloat = 178
    static let featherY: CGFloat = 214

    var body: some View {
        let drop: CGFloat = down ? 0 : -150
        ZStack(alignment: .topLeading) {
            Capsule().fill(TeamPalette.rod)
                .frame(width: 120, height: 5)
                .rotationEffect(.degrees(-6))
                .position(x: Self.featherX - 52, y: 101)
            Rectangle().fill(TeamPalette.rod.opacity(0.8))
                .frame(width: 1.5, height: max(1, Self.featherY - 20 - 104 + drop))
                .position(x: Self.featherX + 6, y: 104 + (Self.featherY - 20 - 104 + drop) / 2)
            Button(action: tap) { feather.frame(width: 44, height: 56).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .position(x: Self.featherX + 6, y: Self.featherY + drop)
                .accessibilityLabel(CatSignal.wand.name)
                .accessibilityValue("\(CatSignal.wand.meaning). \(call.title ?? call.text)")
                .accessibilityHint("Shows what the cat says")
                .accessibilityIdentifier("signalWand")
        }
        .frame(width: 390, height: 844, alignment: .topLeading)
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 1.4)) { down = true }
        }
    }

    private var feather: some View {
        ZStack {
            Ellipse().fill(TeamPalette.featherBack).frame(width: 14, height: 34).rotationEffect(.degrees(-18))
                .offset(x: -5, y: 4)
            Ellipse().fill(TeamPalette.featherFront).frame(width: 13, height: 36).rotationEffect(.degrees(14))
                .offset(x: 5, y: 2)
            Capsule().fill(TeamPalette.rod).frame(width: 2, height: 30).offset(y: 6)
        }
        .accessibilityHidden(true)
    }
}

/// On the box while something on the Mac needs cleaning up: a paper tag with an exclamation mark, so the box says it
/// without color alone.
struct BoxTag: View {
    var body: some View {
        Image(systemName: "exclamationmark")
            .font(.system(size: 13, weight: .heavy))
            .foregroundStyle(TeamPalette.bubbleInk)
            .frame(width: 24, height: 24)
            .background(TeamPalette.bubble, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(TeamPalette.rod.opacity(0.6), lineWidth: 1))
            .rotationEffect(.degrees(-8))
            .accessibilityHidden(true)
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
    /// The bubble and its ink (about 16:1).
    static let bubble = Color(red: 0.99, green: 0.97, blue: 0.94)
    static let bubbleInk = Color(red: 0.13, green: 0.10, blue: 0.09)
    /// The wand's wood and the feather's two soft colors, from the room's palette.
    static let rod = Color(red: 0.45, green: 0.30, blue: 0.20)
    static let featherFront = Color(red: 0.93, green: 0.55, blue: 0.47)
    static let featherBack = Color(red: 0.98, green: 0.80, blue: 0.55)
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
