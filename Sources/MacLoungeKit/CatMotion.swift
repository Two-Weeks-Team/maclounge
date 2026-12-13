/// Each strip contains one action on the same floor, ordered left to right.
public enum CatMotion: String, CaseIterable, Sendable {
    case sit, tail, listen, type, knead, groom, eat, sleep, tuck, purr, carry, watch, sniff
    case wave, think, alert, scratch, stretch, blink, settle, stand, spring, leap, happy, swat, bow, wash, roll

    public var count: Int {
        switch self {
        case .roll: 17
        case .blink, .settle, .stand, .spring, .leap, .happy, .swat, .bow, .wash: 6
        default: 8
        }
    }

    public var duration: Double {
        switch self {
        case .sit, .sleep: 2.8
        case .stretch, .roll: 1.5
        case .think, .purr, .listen: 1.2
        case .blink: 0.13
        case .leap, .spring, .swat, .happy: 0.23
        case .type, .stand, .wash, .bow: 0.38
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
