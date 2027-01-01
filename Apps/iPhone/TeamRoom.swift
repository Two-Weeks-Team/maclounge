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
    /// When space is short the sentence stays and the title goes: for a request this iPhone can't decide, the sentence
    /// is all the cat has to say.
    var keepsText = false
    let act: (() -> Void)?

    static func == (a: CatCall, b: CatCall) -> Bool {
        a.signal == b.signal && a.id == b.id && a.text == b.text && a.title == b.title && (a.act == nil) == (b.act == nil)
    }

    /// Where the cat is when it says this, for VoiceOver's one announcement.
    var place: String {
        if signal == .bell { return "The cat heard the bell" }
        return signal == .wand ? "The cat is on the TV" : "The cat is in the box"
    }
}

/// The first saved suggestion gets one tap of the bell. Coming back to the room keeps the button still.
struct ReadGapBell: View {
    nonisolated static let x = 48.0
    nonisolated static let y = 177.0
    let reduceMotion: Bool
    let rings: Int
    let action: () -> Void

    var body: some View {
        RoomTouch { touch in
            Button(action: action) {
                Image(systemName: "bell.fill")
                    .font(.system(size: 23, weight: .semibold))
                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : rings)
                    .foregroundStyle(LoungeStyle.ink)
                    .frame(width: 48, height: 48)
                    .printed(LoungeStyle.butter, radius: 24)
                    .frame(width: max(48, touch), height: max(48, touch))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(CatSignal.bell.name)
            .accessibilityValue("\(CatSignal.bell.meaning). Missed free space readings.")
            .accessibilityHint("Shows the suggestion to watch for missed readings.")
            .accessibilityIdentifier("signalBell")
            .sensoryFeedback(.impact(weight: .light), trigger: rings)
        }
        .position(x: Self.x, y: Self.y)
    }
}

/// The cat's speech bubble. In the room it points at the cat; at large text sizes it sits above the room at the
/// reader's text size and is not closed by itself.
struct CatBubble: View {
    let call: CatCall
    var expanded = false
    /// Which side the tail is on, toward the cat. Nil leaves it out, as while the cat visits the Mac.
    var tail: Edge? = nil
    /// How far a bottom tail sits from the bubble's middle, so it points at the cat below.
    var tailShift: CGFloat = 0

    /// In the room the bubble keeps to the space it has; a long request title leaves out the opening sentence first,
    /// as the signal's own name still says what it means, unless the call keeps its sentence.
    var maxHeight: CGFloat? = nil

    var body: some View {
        if let maxHeight, !expanded {
            ViewThatFits(in: .vertical) {
                content(opening: true, titled: true)
                if call.keepsText {
                    content(opening: true, titled: false)
                } else {
                    content(opening: false, titled: true)
                }
            }
            .frame(maxHeight: maxHeight, alignment: .top)
        } else {
            content(opening: true, titled: true)
        }
    }

    private func content(opening: Bool, titled: Bool) -> some View {
        VStack(alignment: .leading, spacing: expanded ? 8 : 4) {
            if call.id == "sharing" {
                Text(verbatim: call.text)
                    .font(expanded ? .headline : .system(size: 17, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("teamNotice")
            } else if opening || call.title == nil {
                Text(verbatim: call.text)
                    .font(expanded ? .body : .system(size: 15, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if titled, let title = call.title {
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
                        .printed(TeamPalette.approve, radius: 20, depth: 1)
                        .contentShape(Capsule())
                }
                .buttonStyle(LoungePress())
                .accessibilityIdentifier(call.actionID)
            }
        }
        .foregroundStyle(TeamPalette.bubbleInk)
        .padding(.horizontal, 13).padding(.vertical, expanded ? 14 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The shadow belongs to the bubble's shape only, so the words keep clean edges.
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(TeamPalette.bubble)
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(LoungeStyle.ink, lineWidth: 1.7) }
                .overlay(alignment: tail == .bottom ? .bottom : .bottomLeading) {
                    if let tail {
                        BubbleTail()
                            .fill(TeamPalette.bubble)
                            .frame(width: 18, height: 14)
                            .rotationEffect(.degrees(tail == .leading ? 90 : 0))
                            .offset(x: tail == .leading ? -14 : tailShift, y: tail == .leading ? -26 : 13)
                    }
                }
                .compositingGroup()
                .shadow(color: LoungeStyle.ink, radius: 0, y: 2)
                .accessibilityHidden(true)
        }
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

/// The fishing wand for a waiting decision: a pale bamboo stick reaching in from the left, steeper than the curtain
/// rod and drawn apart from it, a line, and a bunch of pointed, barbed feathers that come down to the TV's top beside
/// the cat. It stays below the header and left of the bubble, comes down once and then stays still.
struct FishingWand: View {
    let call: CatCall
    let reduceMotion: Bool
    let tap: () -> Void
    @State private var down = false

    /// Where the feathers hang, to the right of the cat on the TV's top.
    static let featherX: CGFloat = 178
    static let featherY: CGFloat = 214
    /// The stick, from where it comes in over the left curtain to its tip, where the line hangs. Below the header
    /// (which ends near 90) and above the cat's ears on the TV (near 170).
    static let stickStart = CGPoint(x: 30, y: 152)
    static let stickTip = CGPoint(x: featherX + 6, y: 110)

    var body: some View {
        let drop: CGFloat = down ? 0 : -150
        let lineTop = Self.stickTip.y
        let lineLength = max(1, Self.featherY - 26 - lineTop + drop)
        ZStack(alignment: .topLeading) {
            WandStick(from: Self.stickStart, to: Self.stickTip)
            Rectangle().fill(TeamPalette.line)
                .frame(width: 1.5, height: lineLength)
                .position(x: Self.stickTip.x, y: lineTop + lineLength / 2)
            Button(action: tap) { feathers.frame(width: 52, height: 66).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .position(x: Self.stickTip.x, y: Self.featherY + drop)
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

    /// Three feathers tied at the line's end and fanned out, tips down, with a bead at the knot.
    private var feathers: some View {
        ZStack(alignment: .top) {
            WandFeather().fill(TeamPalette.featherBack)
                .overlay(WandFeather.Quill().stroke(TeamPalette.quill, lineWidth: 1))
                .frame(width: 15, height: 42).rotationEffect(.degrees(24), anchor: .top).offset(y: 6)
            WandFeather().fill(TeamPalette.featherSide)
                .overlay(WandFeather.Quill().stroke(TeamPalette.quill, lineWidth: 1))
                .frame(width: 15, height: 42).rotationEffect(.degrees(-24), anchor: .top).offset(y: 6)
            WandFeather().fill(TeamPalette.featherFront)
                .overlay(WandFeather.Quill().stroke(TeamPalette.quill, lineWidth: 1.2))
                .frame(width: 17, height: 48).offset(y: 6)
            Circle().fill(TeamPalette.bead).frame(width: 7, height: 7).offset(y: 3)
        }
        .frame(width: 52, height: 66, alignment: .top)
        .accessibilityHidden(true)
    }
}

/// A bamboo stick with a dark edge, so it reads on the night window and on the wall, and two rings.
private struct WandStick: View {
    let from, to: CGPoint

    var body: some View {
        let path = Path { $0.move(to: from); $0.addLine(to: to) }
        ZStack {
            path.stroke(TeamPalette.stickEdge, style: StrokeStyle(lineWidth: 7, lineCap: .round))
            path.stroke(TeamPalette.stick, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
            ForEach([0.35, 0.68], id: \.self) { t in
                let x = from.x + (to.x - from.x) * t, y = from.y + (to.y - from.y) * t
                Capsule().fill(TeamPalette.stickEdge).frame(width: 2, height: 7)
                    .rotationEffect(.radians(atan2(to.y - from.y, to.x - from.x)))
                    .position(x: x, y: y)
            }
        }
        .frame(width: 390, height: 844, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// One feather hanging tip down: a quill at the top, a vane that widens and ends in a point, with notches cut into
/// both edges so it reads as a feather rather than a petal or a heart.
private struct WandFeather: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, mid = rect.midX
        let top = rect.minY + h * 0.16
        var path = Path()
        path.move(to: CGPoint(x: mid, y: top))
        // Right edge, top to tip, with two notches.
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: top + h * 0.22), control: CGPoint(x: rect.maxX, y: top))
        path.addLine(to: CGPoint(x: mid + w * 0.18, y: top + h * 0.30))
        path.addLine(to: CGPoint(x: rect.maxX - w * 0.04, y: top + h * 0.40))
        path.addLine(to: CGPoint(x: mid + w * 0.20, y: top + h * 0.52))
        path.addLine(to: CGPoint(x: rect.maxX - w * 0.14, y: top + h * 0.60))
        path.addQuadCurve(to: CGPoint(x: mid, y: rect.maxY), control: CGPoint(x: mid + w * 0.30, y: rect.maxY - h * 0.08))
        // Left edge, tip back to the top, with two notches.
        path.addQuadCurve(to: CGPoint(x: rect.minX + w * 0.14, y: top + h * 0.56), control: CGPoint(x: mid - w * 0.30, y: rect.maxY - h * 0.10))
        path.addLine(to: CGPoint(x: mid - w * 0.20, y: top + h * 0.46))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.04, y: top + h * 0.36))
        path.addLine(to: CGPoint(x: mid - w * 0.18, y: top + h * 0.26))
        path.addLine(to: CGPoint(x: rect.minX, y: top + h * 0.18))
        path.addQuadCurve(to: CGPoint(x: mid, y: top), control: CGPoint(x: rect.minX, y: top))
        path.closeSubpath()
        return path
    }

    /// The quill down the middle, from the knot to near the tip.
    struct Quill: Shape {
        func path(in rect: CGRect) -> Path {
            Path {
                $0.move(to: CGPoint(x: rect.midX, y: rect.minY))
                $0.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.12))
            }
        }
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
            .background(LoungeStyle.lime, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(LoungeStyle.ink, lineWidth: 1.6))
            .rotationEffect(.degrees(-8))
            .accessibilityHidden(true)
    }
}

/// Colors of the decision screen. Text on each fill keeps at least 4.5:1.
enum TeamPalette {
    /// Lime, under black text (about 14:1).
    static let approve = LoungeStyle.lime
    /// The TV's screen and its quieter text (about 10:1 on it); the new value in lime.
    static let tv = Color(red: 0.07, green: 0.09, blue: 0.14)
    static let tvSoft = Color(white: 0.78)
    static let tvNew = LoungeStyle.lime
    /// The wooden board, its quieter text and its dark buttons, under white text.
    static let board = Color(red: 0.29, green: 0.18, blue: 0.13)
    static let boardSoft = Color(white: 0.86)
    static let quiet = Color(red: 0.13, green: 0.08, blue: 0.06)
    /// The bubble and its ink (about 16:1).
    static let bubble = Color(red: 0.99, green: 0.97, blue: 0.94)
    static let bubbleInk = Color(red: 0.13, green: 0.10, blue: 0.09)
    /// The wand's wood and the feather's two soft colors, from the room's palette.
    static let rod = Color(red: 0.45, green: 0.30, blue: 0.20)
    /// The wand's bamboo stick and its edge: paler and greener than the copper curtain rod.
    static let stick = Color(red: 0.90, green: 0.84, blue: 0.60)
    static let stickEdge = Color(red: 0.42, green: 0.36, blue: 0.20)
    static let line = Color(red: 0.36, green: 0.30, blue: 0.24)
    static let featherFront = Color(red: 0.93, green: 0.55, blue: 0.47)
    static let featherBack = Color(red: 0.98, green: 0.80, blue: 0.55)
    static let featherSide = Color(red: 0.62, green: 0.80, blue: 0.78)
    static let quill = Color(red: 0.98, green: 0.95, blue: 0.88)
    static let bead = Color(red: 0.45, green: 0.30, blue: 0.20)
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
        Group {
            if let drawer {
                // On one line when it fits, else the value under its label: never cut short.
                ViewThatFits(in: .horizontal) {
                    HStack {
                        label(drawer)
                        Spacer(minLength: 8)
                        value(drawer)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        label(drawer)
                        value(drawer).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(width: 190, height: 46)
        .foregroundStyle(LoungeStyle.text)
        .padding(.horizontal, 9)
        .printed(LoungeStyle.page, radius: 11, depth: 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("teamDrawer")
    }

    private func label(_ drawer: TeamDecisionScreen.Drawer) -> some View {
        Text(verbatim: drawer.label).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
    }

    private func value(_ drawer: TeamDecisionScreen.Drawer) -> some View {
        Text(verbatim: drawer.value).font(.system(size: 17, weight: .bold)).monospacedDigit().lineLimit(1)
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
        case .confirmed: "team-confirmed"
        case .cannotDecide: "team-cannot-decide"
        default: "teamMessage"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: expanded ? 12 : 10) {
            if expanded {
                Text(verbatim: screen.headline).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(screen.message.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(mark)
            // Long dates can include both years. Keep the current outcome in view above them.
            if expanded { details }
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
        .printed(TeamPalette.board, radius: 28)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("teamBoard")
    }

    /// From just below the cushion (the floor line is at 664) to the bottom edge of the 390 × 844 room.
    static let roomHeight: CGFloat = 176

    @ViewBuilder private var details: some View {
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
                .buttonStyle(LoungePress())
                .accessibilityIdentifier("team-back")
        }
    }

    // The sharing question uses the same two buttons for its answers.
    private var reject: some View {
        choice(screen.phase == .sharing ? "Don’t Receive" : "Reject", role: .reject, fill: TeamPalette.quiet, ink: .white)
    }
    private var approve: some View {
        choice(screen.phase == .sharing ? "Receive" : "Approve", role: .approve, fill: TeamPalette.approve, ink: .black)
    }

    private func choice(_ title: String, role: TeamDecisionScreen.Action, fill: Color, ink: Color) -> some View {
        Button { decision.decide(role) } label: { label(title, fill: fill, ink: ink) }
            .buttonStyle(LoungePress())
            .accessibilityIdentifier("team-" + role.rawValue)
    }

    private func label(_ title: String, fill: Color, ink: Color) -> some View {
        Text(title)
            .font(expanded ? .headline : .system(size: 17, weight: .semibold))
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 50)
            .printed(fill, radius: 17, depth: 2)
            .contentShape(Capsule())
    }
}
