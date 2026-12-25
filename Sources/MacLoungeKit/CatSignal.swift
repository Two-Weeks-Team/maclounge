import Foundation

/// The cat's things in the living room, each with one meaning when it signals. One table, so a later signal adds a
/// row here instead of a new kind of notice. A thing signals only for a real record; otherwise it is a plain toy.
public enum CatSignal: String, CaseIterable, Sendable {
  case wand, box, yarn, mouse, bell

  /// The thing's name, as VoiceOver reads it.
  public var name: String {
    switch self {
    case .wand: "Fishing wand"
    case .box: "Box"
    case .yarn: "Yarn ball"
    case .mouse: "Toy mouse"
    case .bell: "Bell"
    }
  }

  /// What it means when it signals, read after its name.
  public var meaning: String {
    switch self {
    case .wand: "A request is waiting for your decision"
    case .box: "Something on your Mac needs cleaning up"
    case .yarn: "An agent is working on something"
    case .mouse: "Finished work has a result"
    case .bell: "An agent found something new"
    }
  }

  /// What the cat does with it before it speaks.
  public var behaviour: String {
    switch self {
    case .wand: "Sees the feather come down, jumps onto the TV, paws at it and waves"
    case .box: "Goes to the box, sits inside and waves"
    case .yarn: "Follows the rolling ball and bats it"
    case .mouse: "Brings it and puts it down in front of you"
    case .bell: "Turns toward the sound and listens"
    }
  }

  /// Signals the room shows now. The yarn ball, the mouse and the bell wait for records of work in progress, results
  /// and new findings; until then the yarn ball is only a toy and the other two are not in the room.
  public var inUse: Bool { self == .wand || self == .box }

  /// Where the cat goes for it.
  public var spot: RoomMotion.Spot? {
    switch self {
    case .wand: .tvTop
    case .box: .box
    default: nil
    }
  }

  /// The signal the cat tells first when several wait: a decision before anything to clean up. The rest stay marked.
  public static func lead(_ waiting: [CatSignal]) -> CatSignal? {
    allCases.first { waiting.contains($0) && $0.inUse }
  }
}
