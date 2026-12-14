/// Each strip contains one action on the same floor, ordered left to right.
public enum CatMotion: String, CaseIterable, Sendable {
    case sit, tail, listen, type, knead, groom, eat, sleep, tuck, purr, carry, watch, sniff
    case wave, think, alert, scratch, stretch, blink, settle, stand, spring, leap, happy, swat, bow, wash, roll
    case pivot, land, stride, lower

    /// Two original poses per 110 ms beat. Travel is measured in source pixels.
    public static let walkStep: Double = 0.055

    /// Each turn begins on walk-0. Reserve a complete cycle before moving.
    public static func walkSteps(cycles: Int, available: Int) -> Int {
        min(cycles, max(0, available / 16)) * 16
    }

    public static func elevation(at t: Double) -> Double {
        4 * t * (1 - t)
    }

    public var count: Int {
        switch self {
        case .roll, .pivot: 17
        case .leap: 9
        case .blink, .settle, .stand, .happy, .swat, .bow, .wash, .stride: 6
        default: 8
        }
    }

    public var duration: Double {
        switch self {
        case .sit, .sleep: 2.8
        case .stretch, .roll: 1.5
        case .think, .purr, .listen: 1.2
        case .blink: 0.13
        case .pivot: 0.68
        case .spring: 0.32
        case .land: 0.32
        case .lower: 0.48
        case .leap: 0.36
        case .swat, .happy, .stride: 0.23
        case .stand: 0.33
        case .type, .wash, .bow: 0.38
        default: 0.76
        }
    }

    public func index(at progress: Double, reverse: Bool) -> Int {
        // The second half of tuck uncurls again. Sleep starts at its midpoint.
        let last = self == .tuck ? 4 : count - 1
        let index = min(last, Int(max(0, min(1, progress)) * Double(last + 1)))
        return reverse ? last - index : index
    }

    public func image(_ index: Int) -> String { "cat-\(rawValue)@\(index)" }
}
