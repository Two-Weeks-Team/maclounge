import SwiftUI

/// The practice room has no connection to a client, file store or live room.
/// Closing the sheet discards both sample profiles and the session counters.
public struct PracticeRoomButton: View {
  public enum Connection {
    case first, reconnect, connected, mac

    var heading: String {
      switch self {
      case .first: "First connection"
      case .reconnect: "Reconnect"
      case .connected: "Connected"
      case .mac: "First assignment"
      }
    }

    var guidance: String {
      switch self {
      case .first: "For live work, register your Mac over USB. You can practice without registering."
      case .reconnect: "This iPhone is registered. Reconnect by USB or the same Wi-Fi. No new code needed."
      case .connected: "Your Mac is connected. Practice stays on this device."
      case .mac: "For live work, connect your iPhone by USB. Practice works offline."
      }
    }
  }

  private let connection: Connection
  @State private var presented = false
  @State private var room = PracticeSession()

  public init(_ connection: Connection) { self.connection = connection }

  public var body: some View {
    Button("Open practice room", systemImage: "person.2") {
      room = PracticeSession()
      presented = true
    }
      #if os(iOS)
      .tint(PracticeInk.title)
      #endif
      .accessibilityIdentifier("practice-room")
      .sheet(isPresented: $presented) {
        FirstAssignment(connection: connection, room: room)
          #if os(macOS)
          .frame(width: 480, height: 520)
          #endif
      }
  }
}

#if os(iOS)
/// System blue measured 2.4–3.6:1 on these titles, below WCAG 1.4.3. These blues keep 4.5:1 in light and dark,
/// with or without Increase Contrast. Bordered buttons keep their gray fill; filled ones keep white titles.
enum PracticeInk {
  static let fill = Color(red: 0, green: 0x3D / 255, blue: 0xCC / 255)
  static let title = Color(uiColor: UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor(red: 0x85 / 255, green: 0xC0 / 255, blue: 1, alpha: 1)
      : UIColor(red: 0, green: 0x3D / 255, blue: 0xCC / 255, alpha: 1)
  })
}
#endif

private extension View {
  func practiceTitle() -> some View {
    #if os(iOS)
    foregroundStyle(PracticeInk.title)
    #else
    self
    #endif
  }

  /// On macOS the fill stays the user's accent color.
  func practiceProminent() -> some View {
    #if os(iOS)
    buttonStyle(.borderedProminent).tint(PracticeInk.fill)
    #else
    buttonStyle(.borderedProminent)
    #endif
  }
}

/// The two profiles exist only while this sheet is open.
final class PracticeSession: ObservableObject {
  enum Step { case welcome, choose, unavailable, review, result }
  struct Profile {
    let name: String
    let canReview: Bool
    var assigned = false
    var checklist = false
  }

  @Published private(set) var step = Step.welcome
  @Published private(set) var alex = Profile(name: "Alex · Profile A", canReview: true)
  let blair = Profile(name: "Blair · Profile B", canReview: false)
  @Published private(set) var cancellations = 0
  @Published var help = false
  @Published private(set) var requests = 0

  func choose() {
    guard step != .result else { return }
    if step == .review { cancellations += 1 }
    help = false
    step = .choose
  }

  func selectReviewer(_ profile: Profile) {
    guard step == .choose else { return }
    step = profile.name == alex.name && profile.canReview ? .review : .unavailable
  }

  func confirm() {
    guard step == .review else { return }
    alex.assigned = true
    step = .result
  }

  func setChecklist(_ loaded: Bool) {
    guard step == .result, alex.assigned else { return }
    alex.checklist = loaded
  }

  func toggleHelp() {
    help.toggle()
    if help { requests += 1 }
  }
}

struct FirstAssignment: View {
  let connection: PracticeRoomButton.Connection
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.dismiss) private var dismiss
  private enum ChecklistAction { case load, remove }
  @AccessibilityFocusState(for: .voiceOver) private var checklistFocus: ChecklistAction?
  @State private var checklistWasLoaded = false
  #if os(macOS)
  @AccessibilityFocusState(for: .voiceOver) private var focusedStep: PracticeSession.Step?
  #else
  @AccessibilityFocusState private var headingFocused: Bool
  #endif
  @ObservedObject var room: PracticeSession

  private var heading: String {
    switch room.step {
    case .welcome: connection.heading
    case .choose: "Choose a reviewer"
    case .unavailable: "No permission to review"
    case .review: "Check the assignment"
    case .result: "Assigned to " + room.alex.name
    }
  }

  #if os(macOS)
  private var spokenHeading: String {
    switch room.step {
    case .welcome: heading
    case .choose: heading + ". No assignment made."
    case .unavailable: heading + ". Blair remains unassigned."
    case .review: heading + " for Alex."
    case .result: heading + ". Review pending."
    }
  }
  #endif

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        if typeSize.isAccessibilitySize {
          Text("Practice").font(.headline)
        } else {
          Label("Practice room", systemImage: "person.2").font(.headline)
        }
        Spacer()
        Button("Close", systemImage: "xmark") { dismiss() }
          .labelStyle(.iconOnly).practiceTitle()
          .accessibilityIdentifier("practice-close")
      }.padding()
      Divider()
      #if os(macOS)
      // Make the heading reachable before VoiceOver enters the scroll area.
      Text(heading).font(.title2.bold()).accessibilityAddTraits(.isHeader)
        .accessibilityLabel(Text(spokenHeading))
        .accessibilityFocused($focusedStep, equals: room.step)
        .padding([.horizontal, .top])
      #endif
      ScrollViewReader { proxy in
        steps.onChange(of: room.alex.checklist) { _, loaded in
          let next: ChecklistAction = loaded ? .remove : .load
          proxy.scrollTo(next, anchor: .bottom)
          checklistFocus = next
        }
      }
    }
    .buttonStyle(.bordered)
    .controlSize(.large)
    .lineLimit(nil)
    #if os(macOS)
    .onChange(of: room.step, initial: true) { _, step in
      focusedStep = step
    }
    #endif
  }

  private var steps: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        #if !os(macOS)
        Text(heading).font(.title2.bold()).accessibilityAddTraits(.isHeader)
          .accessibilityFocused($headingFocused)
        #endif
        content
        if room.step == .choose {
          Button(room.help ? "Hide help" : "Help choosing a role") {
            room.toggleHelp()
          }.practiceTitle().accessibilityIdentifier("practice-help")
          if room.help {
            Text("Choose a reviewer to check dates. Observers can only read back results. You can cancel before assigning.")
          }
          if room.requests + room.cancellations > 0 {
            Text("Help requests \(room.requests) · Cancellations \(room.cancellations)").font(.footnote)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding()
    }
    #if !os(macOS)
    .id(room.step)
    .onAppear { headingFocused = true }
    #endif
  }

  @ViewBuilder private var content: some View {
    switch room.step {
    case .welcome:
      Text(connection.guidance)
      Text("Try assigning a schedule review with two sample profiles. No permissions or real files are needed. Closing clears this practice session.")
      Button("Practice offline") { room.choose() }
        .practiceProminent().accessibilityIdentifier("practice-offline")
    case .choose:
      schedule
      Text("Assign one person to review the change. Only a reviewer can take this task.")
      Button("Alex · Profile A · Reviewer") { room.selectReviewer(room.alex) }
        .practiceTitle().accessibilityIdentifier("practice-A")
      Button("Blair · Profile B · Observer") { room.selectReviewer(room.blair) }
        .practiceTitle().accessibilityIdentifier("practice-B")
    case .unavailable:
      Text("Blair can read back results only. No assignment or permission changed.")
      Button("Back to practice") { room.choose() }
        .practiceTitle().accessibilityIdentifier("practice-back")
    case .review:
      schedule
      Text("Alex · Profile A · Reviewer").font(.headline)
      Text("Review only · No approval or file changes")
      Button("Assign review to Alex") { room.confirm() }
        .practiceProminent().accessibilityIdentifier("practice-confirm")
      Button("Cancel") {
        room.choose()
      }.practiceTitle().accessibilityIdentifier("practice-cancel")
    case .result:
      schedule
      Text("Review pending. No approval or file changes.")
      Text(room.blair.name + (room.blair.assigned ? " · Assigned" : " · No assignments"))
      Divider()
      Text("Optional reviewer checklist · Version 1").font(.headline)
      Text("For Alex’s practice profile only. No added permissions.")

      // Keep these three items in the order of the AgentCottage reviewer checklist.
      Text("Compare the candidate revision with the reviewed revision.")
      Text("Check the test results and list unverified cases.")
      Text("Confirm that the release notes describe recovery limits.")
      if !room.alex.checklist {
        if checklistWasLoaded { Text("Checklist removed for Alex").bold() }
        checklistButton("Load checklist for Alex", load: true)
          .accessibilityIdentifier("practice-checklist")
      } else {
        Text("Checklist loaded for Alex").bold()
        checklistButton("Remove practice checklist", load: false)
          .accessibilityIdentifier("practice-remove")
      }
    }
  }

  private func checklistButton(_ title: LocalizedStringKey, load: Bool) -> some View {
    Button(title) {
      #if os(macOS)
      // The opposite action can appear under the pointer between clicks.
      if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 {
        return
      }
      #endif
      room.setChecklist(load)
      checklistWasLoaded = true
    }
      #if os(iOS)
      .buttonStyle(ChecklistButtonStyle())
      #endif
      .accessibilityValue(load ? Text("Not loaded") : Text("Loaded for Alex"))
      .accessibilityFocused($checklistFocus, equals: load ? .load : .remove)
      .id(load ? ChecklistAction.load : .remove)
  }

  #if os(iOS)
  // A slow scroll can end inside a large button. Require a tap for touch input.
  private struct ChecklistButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
      configuration.label
        .foregroundStyle(Color(uiColor: .label))
        .padding(.horizontal, 24).padding(.vertical, 14)
        .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
        // Treat a quick second tap as part of the same choice, not its reversal.
        .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { _ in
          configuration.trigger()
        })
        .accessibilityAction { configuration.trigger() }
    }
  }
  #endif

  private var schedule: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Schedule change · Version 2").font(.headline)
      Text("Proposed deadline · Dec 22 to Dec 27, 2026")
    }
  }
}
