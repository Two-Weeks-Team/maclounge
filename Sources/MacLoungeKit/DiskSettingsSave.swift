/// Whether the two visible disk preferences agree with the last successful load or save.
/// An off goal is a known value. A failed load leaves both previous values unknown.
public enum DiskSettingsSave: Equatable, Sendable {
    case unreadable
    case current(goal: UInt64?, threshold: UInt64)
    case retrying(previousGoal: UInt64?, previousThreshold: UInt64)

    /// The disk checkpoint also holds observations. A failed observation write alone
    /// does not make the person's unchanged preferences unsaved.
    public func afterFailure(goal: UInt64?, threshold: UInt64) -> Self {
        switch self {
        case .unreadable:
            return .unreadable
        case let .current(oldGoal, oldThreshold), let .retrying(oldGoal, oldThreshold):
            if goal == oldGoal && threshold == oldThreshold {
                return .current(goal: goal, threshold: threshold)
            }
            return .retrying(previousGoal: oldGoal, previousThreshold: oldThreshold)
        }
    }

    /// Name only the settings that could change if the app quits before the next successful save.
    public func notice(goal: UInt64?, threshold: UInt64, size: (UInt64) -> String) -> String? {
        switch self {
        case .current:
            return nil
        case .unreadable:
            return "Can’t read saved disk settings. Changes last until you quit. "
                + "Note your choices before you reopen MacLounge to retry. Earlier settings may return."
        case let .retrying(oldGoal, oldThreshold):
            var changes: [String] = []
            if goal != oldGoal {
                changes.append(oldGoal.map { "your goal may return to \(size($0))" } ?? "your goal may turn off")
            }
            if threshold != oldThreshold {
                changes.append("the alert level may return to \(size(oldThreshold))")
            }
            guard !changes.isEmpty else { return nil }
            return "Changes apply now but aren’t saved. Keep MacLounge open to retry at the next disk check. "
                + "After a restart, \(changes.joined(separator: " and "))."
        }
    }
}
