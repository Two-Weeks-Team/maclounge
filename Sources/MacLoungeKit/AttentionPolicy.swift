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
  /// The items the state on screen stands for: one item, or every item a summary after focus covered.
  private var shownItems: Set<String> = []
  /// Items taken back after they were said: they no longer stand.
  private var withdrawn: Set<String> = []
  public init() {}

  var quiet: Bool { focused || acting || locked }

  /// Items starting with `prefix` that were said to the user and not taken back since: what still waits on them.
  /// An item held while the user was busy is not here until it is said.
  public func standing(_ prefix: String) -> [String] {
    Set(announced.map(Self.item(of:))).subtracting(withdrawn).filter { $0.hasPrefix(prefix) }.sorted()
  }

  static func item(of key: String) -> String { key.split(separator: "/").dropLast().joined(separator: "/") }
  static let interrupting: Set<String> = ["wait", "bring"]
}

public enum AttentionInput: Equatable, Sendable {
  /// A host state for one item. The key names the goal, its revision and the state.
  case state(String, key: String, urgent: Bool = false)
  case focus(Bool)
  /// The user works with the keyboard or the pointer. The cat waits like it does for focus.
  case acting(Bool)
  case locked(Bool)
  /// The item no longer needs the user, as when an offer is answered or its task ended: whatever it held is dropped,
  /// and the cat leaves its state if it was showing this item. Other items are untouched.
  case withdraw(String)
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
        if interrupting.contains(state) {
          next.held[key] = state
        } else if next.shownItems.contains(item) {
          // What the cat shows has moved on: settling is no interruption, so it follows quietly, without a word.
          next.shownItems.remove(item)
          if next.shownItems.isEmpty {
            next.shown = state == "sleep" ? nil : state
            if next.shown != nil { next.shownItems = [item] }
          }
        }
        break
      }
      next.shown = state == "sleep" ? nil : state
      next.shownItems = next.shown == nil ? [] : [item]
      if interrupting.contains(state), !next.announced.contains(key) {
        keys = [key]
      }
    case .focus(let on):
      next.focused = on
    case .acting(let on):
      next.acting = on
    case .locked(let on):
      next.locked = on
    case .withdraw(let item):
      next.withdrawn.insert(item)
      next.held = next.held.filter { $0.key.split(separator: "/").dropLast().joined(separator: "/") != item }
      // The cat leaves its state only when nothing it stands for is left.
      if next.shownItems.remove(item) != nil, next.shownItems.isEmpty { next.shown = nil }
    }
    if previous.quiet, !next.quiet, !next.held.isEmpty {
      // One summary when focus ends, for whatever still needs the user.
      next.shown = next.held.values.contains("wait") ? "wait" : "bring"
      next.shownItems = Set(next.held.keys.map(Self.item(of:)))
      keys = next.held.keys.sorted().filter { !next.announced.contains($0) }
      next.held = [:]
    }
    next.announced.formUnion(keys)
    for key in keys { next.withdrawn.remove(Self.item(of: key)) }
    return AttentionDecision(attention: next, transition: next.shown != previous.shown, announce: keys)
  }
}
