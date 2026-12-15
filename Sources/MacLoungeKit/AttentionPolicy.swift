/// When the cat may move or speak. Pure, so the same frames always give the same answer.
public struct Attention: Equatable, Sendable {
  /// The state on screen: wait, work or bring. nil while the cat sleeps.
  public private(set) var shown: String?
  public private(set) var focused = false
  /// The user is typing or clicking right now.
  public private(set) var acting = false
  /// The screen is locked: nothing moves or speaks, urgent or not.
  public private(set) var locked = false
  /// Items that asked for attention while the user was busy, by key, with the state they asked for.
  public private(set) var held: [String: String] = [:]
  private var announced: Set<String> = []
  public init() {}

  var quiet: Bool { focused || acting || locked }
  static let interrupting: Set<String> = ["wait", "bring"]
}

public enum AttentionInput: Equatable, Sendable {
  /// A host state for one item. The key names the goal, its revision and the state.
  case state(String, key: String, urgent: Bool = false)
  case focus(Bool)
  /// The user works with the keyboard or the pointer. The cat waits like it does for focus.
  case acting(Bool)
  case locked(Bool)
}

public struct AttentionDecision: Equatable, Sendable {
  public var attention: Attention
  /// The cat moves only when this is true.
  public var transition: Bool
  /// Keys one announcement covers. Never more than one announcement per input.
  public var announce: [String]
}

extension Attention {
  public static func reduce(previous: Attention, input: AttentionInput) -> AttentionDecision {
    var next = previous
    var keys = [String]()
    switch input {
    case .state(let state, let key, let urgent):
      let item = key.split(separator: "/").dropLast().joined(separator: "/")
      // A newer state for the same item replaces what was waiting for it.
      next.held = next.held.filter { $0.key.split(separator: "/").dropLast().joined(separator: "/") != item }
      if previous.quiet && (!urgent || previous.locked) {
        if interrupting.contains(state) { next.held[key] = state }
        break
      }
      next.shown = state == "sleep" ? nil : state
      if interrupting.contains(state), !next.announced.contains(key) {
        keys = [key]
      }
    case .focus(let on):
      next.focused = on
    case .acting(let on):
      next.acting = on
    case .locked(let on):
      next.locked = on
    }
    if previous.quiet, !next.quiet, !next.held.isEmpty {
      // One summary when focus ends, for whatever still needs the user.
      next.shown = next.held.values.contains("wait") ? "wait" : "bring"
      keys = next.held.keys.sorted().filter { !next.announced.contains($0) }
      next.held = [:]
    }
    next.announced.formUnion(keys)
    return AttentionDecision(attention: next, transition: next.shown != previous.shown, announce: keys)
  }
}
