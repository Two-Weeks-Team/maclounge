import Foundation

/// What a decorating window follows while it edits: the saved room the draft started from, and the room as it last
/// arrived from elsewhere. Saving in the window moves the first but not the second, so an undo step from before a
/// room arrived still returns to that arrived room after a Save.
public struct LoungeEditBase: Equatable, Sendable {
    /// The saved room, or the standard room when nothing is saved yet.
    public private(set) var base: LoungeLayout
    /// The room as the window opened with it or as it last arrived from elsewhere. A Save here leaves it.
    public private(set) var arrived: LoungeLayout
    /// How many rooms arrived from elsewhere while the window was open.
    public private(set) var arrivals = 0
    /// The room this window is saving, so the saved room it hears back is not mistaken for one that arrived.
    private var savedHere: LoungeLayout?

    public init(_ layout: LoungeLayout) {
        base = layout
        arrived = layout
    }

    /// One undo step: the draft before it, and what it was based on then.
    public struct Step: Equatable, Sendable {
        let previous: LoungeLayout
        let previousBase: LoungeLayout
        let arrivals: Int
    }

    public func step(from previous: LoungeLayout) -> Step {
        Step(previous: previous, previousBase: base, arrivals: arrivals)
    }

    /// When an edit moves away from a pending recovery, compare that field
    /// with the phone's proposal even if the new choice matches the old disk value.
    public mutating func step(from previous: LoungeLayout, to next: LoungeLayout, recovery: LoungeLayout?) -> Step {
        if let recovery {
            let comparison = recovery.rebased(from: next, onto: base)
            _ = follow(comparison, draft: previous)
        }
        return step(from: previous)
    }

    /// The draft that undoes the step. A room that arrived since keeps what the step did not touch; saving here
    /// changes nothing about undo.
    public func undo(_ step: Step) -> LoungeLayout {
        step.arrivals == arrivals ? step.previous : step.previous.rebased(from: step.previousBase, onto: arrived)
    }

    public mutating func saving(_ draft: LoungeLayout) { savedHere = draft }
    public mutating func saveFailed() { savedHere = nil }

    /// Follows the saved room and returns the draft to show. Edits in progress carry over onto a room that arrived:
    /// only what was changed here replaces it. The window's own Save leaves the draft as it is.
    public mutating func follow(_ layout: LoungeLayout, draft: LoungeLayout) -> LoungeLayout {
        guard base != layout else { return draft }
        if layout == savedHere {
            base = layout
            savedHere = nil
            return draft
        }
        let next = draft.rebased(from: base, onto: layout)
        base = layout
        arrived = layout
        arrivals += 1
        return next
    }
}
