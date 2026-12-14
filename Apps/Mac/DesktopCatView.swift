import AppKit
import MacLoungeKit

/// A manual visit owns one small panel. Automatic and Finder visits keep their short pointing clip.
@MainActor
final class DesktopCatView: VisitCatView, NSMenuDelegate {
    private enum Move {
        case clip(CatMotion, reverse: Bool = false)
        case walk(cycles: Int)
        case turn

        var settlingOnFloor: Bool {
            switch self {
            case .clip(.land, _), .clip(.stand, true): return true
            default: return false
            }
        }
    }

    private var queue: [Move] = []
    private var current: Move = .clip(.sit)
    private var elapsed = 0.0
    private var previous = 0.0
    private var left = true
    private var chasing = false
    private var automatic = true
    private var lastImage = ""
    private var origin = CGPoint.zero
    private var velocity = CGVector.zero
    private var falling = false
    private var grab: CGPoint?
    private var dragging = false
    private var petting = false
    private var pressTime = 0.0
    private var lastDrag = 0.0
    private var lastInput = 0.0
    private var agentPhase: AgentUpdate.Phase = .ready
    private var routine = 0
    private var pointer = CGPoint.zero
    private var pounceTarget: CGPoint?
    private var menuOpen = false
    private var reduced = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var scale: CGFloat { (bounds.width - 12) / 400 }
    private var area: CGRect { window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero }
    private var floorY: CGFloat { area.minY + 2 }
    private var stride: CGFloat { 8 * scale }
    private var facingLeft: Bool {
        if case .turn = current, elapsed > CatMotion.pivot.duration / 2 { return !left }
        return left
    }
    private static let wake: [Move] = [.clip(.tuck, reverse: true), .clip(.settle, reverse: true),
                                       .clip(.stand), .clip(.stretch), .clip(.stand, reverse: true)]

    private func roomToWalk(left: Bool) -> Int {
        guard let frame = window?.frame else { return 0 }
        let room = left ? frame.minX - area.minX : area.maxX - frame.maxX
        return max(0, Int(room / stride))
    }

    func begin(reduced: Bool) {
        self.reduced = reduced
        setAccessibilityHelp("Pet the cat. Right-click for activities or to send it home.")
        toolTip = "Pet, drag or right-click for activities"
        previous = now
        pointer = NSEvent.mouseLocation
        lastInput = now
        play(reduced ? [.clip(.sit)] : [.walk(cycles: 3), .clip(.stride, reverse: true),
                                        .clip(.stand, reverse: true), .clip(.wave)])
    }

    private func play(_ moves: [Move], automatic: Bool = false) {
        if !dragging, let window, window.frame.minY > floorY + 1 {
            move(CGPoint(x: window.frame.minX, y: floorY))
        }
        self.automatic = automatic
        left = facingLeft
        queue = moves
        advance()
    }

    private func advance() {
        if queue.isEmpty {
            automatic = true
            if reduced { queue = [.clip(.sit)] }
            else if chasing {
                let pointer = NSEvent.mouseLocation
                let walking: Bool
                if case .walk = current { walking = true } else { walking = false }
                if !area.contains(pointer) {
                    chasing = false
                    var finish: [Move] = [.clip(.stand, reverse: true), .clip(.listen)]
                    if walking { finish.insert(.clip(.stride, reverse: true), at: 0) }
                    play(finish)
                    return
                }
                let distance = pointer.x - (window?.frame.midX ?? 0)
                let turning = left != (distance < 0)
                let pouncing = abs(distance) < bounds.width * 0.54 || roomToWalk(left: distance < 0) < 16
                if !walking && (turning || !pouncing) { queue.append(.clip(.stride)) }
                if turning { queue.append(.turn) }
                if pouncing {
                    if walking || turning { queue.append(.clip(.stride, reverse: true)) }
                    pounceTarget = pointer
                    queue += [.clip(.watch), .clip(.spring), .clip(.leap), .clip(.land),
                              .clip(.swat), .clip(.swat, reverse: true)]
                } else {
                    queue.append(.walk(cycles: 1))
                }
            } else if agentPhase == .thinking || agentPhase == .running { queue = [.clip(.think)] }
            else if case .clip(.sleep, _) = current {
                queue = now - lastInput > 55 ? [.clip(.sleep)] : Self.wake
            } else if now - lastInput > 55 { queue = [.clip(.settle), .clip(.tuck), .clip(.sleep)] }
            else {
                // Shuffle the idle activity without repeating the previous choice.
                routine = (routine + Int.random(in: 1...7)) % 8
                switch routine {
                case 0: queue = [.clip(.sit), .clip(.blink), .clip(.blink, reverse: true)]
                case 1: queue = [.clip(.groom), .clip(.wash)]
                case 2: queue = [.clip(.listen), .clip(.sit)]
                case 3: queue = [.clip(.settle), .clip(.roll), .clip(.settle, reverse: true)]
                case 4: queue = [.clip(.knead), .clip(.knead), .clip(.scratch)]
                case 5: queue = [.clip(.stand), .clip(.stretch), .clip(.stride), .walk(cycles: 4),
                                 .clip(.stride, reverse: true), .clip(.sniff), .clip(.stand, reverse: true)]
                case 6: queue = [.clip(.tail), .clip(.happy), .clip(.happy, reverse: true), .clip(.sit)]
                default: queue = [.clip(.stand), .clip(.stride), .walk(cycles: 4), .turn, .walk(cycles: 2),
                                  .clip(.stride, reverse: true), .clip(.stand, reverse: true)]
                }
            }
        }
        current = queue.removeFirst()
        elapsed = 0
        origin = window?.frame.origin ?? .zero
        if case .walk(let cycles) = current {
            let steps = CatMotion.walkSteps(cycles: cycles, available: roomToWalk(left: left))
            if steps > 0 {
                current = .walk(cycles: steps / 16)
            } else if roomToWalk(left: !left) >= 16 {
                queue.insert(current, at: 0)
                current = .turn
            } else {
                current = .clip(.sit)
            }
        }
    }

    private func display(_ name: String) {
        guard name != lastImage else { return }
        if let next = LoungeImages.image(name) {
            lastImage = name
            image = next
        }
    }

    private func move(_ point: CGPoint) {
        guard let window else { return }
        let frame = area
        let next = CGPoint(x: min(max(frame.minX, point.x), frame.maxX - bounds.width),
                           y: min(max(floorY, point.y), frame.maxY - bounds.height))
        if next != window.frame.origin { window.setFrameOrigin(next) }
    }

    func tick(agent: AgentUpdate.Phase) {
        guard let window, !menuOpen else { return }
        let prefersStill = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduced != prefersStill {
            reduced = prefersStill
            chasing = false
            falling = false
            play([.clip(petting ? .purr : .sit)])
            if petting { elapsed = CatMotion.purr.duration / 2 }
        }
        let time = now
        let dt = CGFloat(min(0.06, max(0, time - previous)))
        // A slow decode or a delayed display callback must not skip an entire paw pose.
        let limit: Double
        if case let .clip(clip, _) = current {
            limit = clip.duration / Double(clip.count)
        } else {
            limit = chasing ? 0.032 : 0.04
        }
        if grab == nil || petting {
            elapsed += min(time - previous, elapsed == 0 ? limit * 0.5 : limit)
        }
        previous = time
        if dragging {
            display(CatMotion.carry.image(reduced ? 0 : Int(time * 9) % 8))
            return
        }
        if grab != nil && !falling {
            // Holding a jump catches the cat. Releasing it resumes gravity.
            if window.frame.minY > floorY + 2 { return }
            if !petting && time - pressTime > 0.32 {
                petting = true
                chasing = false
                play([.clip(.purr)])
            }
            if !petting { return }
        }
        if falling {
            velocity.dy -= 1850 * dt
            let point = window.frame.origin
            move(CGPoint(x: point.x + velocity.dx * dt, y: point.y + velocity.dy * dt))
            if window.frame.minX <= area.minX || window.frame.maxX >= area.maxX { velocity.dx *= -0.35 }
            display(CatMotion.leap.image(velocity.dy < -350 ? 8 : 4))
            if window.frame.minY <= floorY + 1 {
                falling = false
                play([.clip(.land), .clip(.stand, reverse: true)])
            }
            return
        }
        if agent != agentPhase && grab == nil && !current.settlingOnFloor && window.frame.minY <= floorY + 1 {
            agentPhase = agent
            if !chasing {
                switch agent {
                case .thinking, .running: play([.clip(.think)])
                case .review: play([.clip(.wave), .clip(.listen)])
                case .done: play([.clip(.happy), .clip(.happy, reverse: true), .clip(.bow), .clip(.bow, reverse: true)])
                case .failed: play([.clip(.alert)])
                default: break
                }
            }
        }
        // Observe pointer movement and elapsed keyboard idle time. Never read keys or text.
        var typing = false
        if !reduced && !chasing && grab == nil {
            typing = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 0.28
            let position = NSEvent.mouseLocation
            let moved = pointer != position
            pointer = position
            if typing || moved {
                lastInput = time
                if automatic, case .clip(.sleep, _) = current {
                    play(Self.wake + [.clip(typing ? .type : .listen)], automatic: true)
                } else if automatic, typing, case .clip(let clip, _) = current,
                          [.sit, .listen, .blink, .tail].contains(clip) {
                    play([.clip(.type)], automatic: true)
                }
            }
        }
        switch current {
        case let .clip(clip, reverse):
            // While held, rock between the closed-eye poses. On release
            // either direction finishes in the same seated pose.
            if petting && clip == .purr && elapsed >= clip.duration * 0.75 {
                if !reduced { current = .clip(.purr, reverse: !reverse) }
                elapsed = clip.duration * 0.25
                return
            }
            let progress = min(1, elapsed / clip.duration)
            display(clip.image(clip.index(at: reduced ? 0.5 : progress, reverse: reverse)))
            if !reduced && (clip == .happy || clip == .leap) {
                let t = clip == .happy ? (reverse ? 1 + progress : progress) / 2 : progress
                let targetHeight = (pounceTarget?.y ?? floorY + 135) - floorY - 59
                let height = clip == .happy ? 42.0 : (chasing ? min(185, max(12, targetHeight)) : 76)
                move(CGPoint(x: origin.x, y: floorY + height * CGFloat(CatMotion.elevation(at: t))))
            }
            if progress >= 1 {
                if automatic && clip == .type && typing {
                    play([.clip(.type)], automatic: true)
                } else { advance() }
            }
        case let .walk(cycles):
            let steps = cycles * 16
            let step = min(steps, Int(elapsed / (chasing ? 0.032 : CatMotion.walkStep)))
            let x = origin.x + (left ? -1 : 1) * CGFloat(step) * stride
            move(CGPoint(x: x, y: floorY))
            display("walk-\(step % 16)")
            if step == steps { advance() }
        case .turn:
            let t = min(1, elapsed / CatMotion.pivot.duration)
            if t >= 1 {
                left.toggle()
                display("walk-0")
                advance()
            } else {
                display(CatMotion.pivot.image(CatMotion.pivot.index(at: t, reverse: false)))
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        if left {
            let transform = NSAffineTransform()
            transform.translateX(by: bounds.width, yBy: 0)
            transform.scaleX(by: -1, yBy: 1)
            transform.concat()
        }
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseDown(with event: NSEvent) {
        grab = event.locationInWindow
        lastInput = now
        pressTime = now
        lastDrag = now
        velocity = .zero
        falling = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab, let panel = window else { return }
        let point = NSEvent.mouseLocation
        let next = CGPoint(x: point.x - grab.x, y: point.y - grab.y)
        let delta = CGVector(dx: next.x - panel.frame.minX, dy: next.y - panel.frame.minY)
        guard dragging || hypot(delta.dx, delta.dy) > 4 else { return }
        dragging = true
        let dt = CGFloat(max(1.0 / 120, now - lastDrag))
        velocity = CGVector(dx: max(-900, min(900, delta.dx / dt)), dy: max(-900, min(900, delta.dy / dt)))
        lastDrag = now
        move(next)
    }

    override func mouseUp(with event: NSEvent) {
        defer { grab = nil; dragging = false; petting = false }
        guard let grab else { return }
        lastInput = now
        chasing = false
        if dragging || (window?.frame.minY ?? 0) > floorY + 2 {
            if now - lastDrag > 0.1 { velocity = .zero }
            if reduced {
                move(CGPoint(x: window?.frame.minX ?? 0, y: floorY))
                play([.clip(.sit)])
            } else {
                falling = true
                left = facingLeft
                current = .clip(.leap)
                if velocity.dx != 0 { left = velocity.dx < 0 }
            }
        } else if petting {
            return
        } else if event.clickCount == 3 && !reduced {
            showcase()
        } else {
            let x = facingLeft ? bounds.width - grab.x : grab.x
            let tail = x < bounds.width * 0.33 && grab.y < bounds.height * 0.5
            play(tail ? [.clip(.tail)] : [.clip(.purr)])
        }
    }

    private func showcase() {
        play([.clip(.stand), .clip(.stride), .walk(cycles: 2), .turn, .walk(cycles: 2),
              .clip(.stride, reverse: true), .clip(.stretch), .clip(.sniff),
              .clip(.watch), .clip(.spring), .clip(.leap), .clip(.land), .clip(.swat), .clip(.swat, reverse: true),
              .clip(.stand, reverse: true), .clip(.sit), .clip(.blink), .clip(.blink, reverse: true),
              .clip(.listen), .clip(.tail), .clip(.groom), .clip(.wash),
              .clip(.scratch), .clip(.happy), .clip(.happy, reverse: true), .clip(.knead), .clip(.knead),
              .clip(.type), .clip(.type), .clip(.purr), .clip(.wave), .clip(.think), .clip(.alert),
              .clip(.bow), .clip(.bow, reverse: true), .clip(.carry), .clip(.land),
              .clip(.lower), .clip(.eat), .clip(.lower, reverse: true), .clip(.stand, reverse: true), .clip(.settle),
              .clip(.roll), .clip(.tuck), .clip(.sleep), .clip(.tuck, reverse: true), .clip(.settle, reverse: true)])
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.delegate = self
        for title in ["Feed", "Play with Pointer", "Jump", "Roll Over", "Take a Nap", "Show All Moves", "Go Home"] {
            if reduced && ["Play with Pointer", "Jump", "Roll Over", "Show All Moves"].contains(title) { continue }
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
        }
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        previous = now
    }

    @objc private func choose(_ item: NSMenuItem) {
        chasing = false
        lastInput = now
        switch item.title {
        case "Feed":
            play([.clip(.stand), .clip(.sniff), .clip(.lower), .clip(.eat), .clip(.eat), .clip(.eat),
                  .clip(.lower, reverse: true), .clip(.stand, reverse: true), .clip(.groom), .clip(.wash)])
        case "Play with Pointer":
            chasing = true
            play([.clip(.stand), .clip(.watch)])
        case "Jump": play([.clip(.stand), .clip(.spring), .clip(.leap), .clip(.land), .clip(.stand, reverse: true)])
        case "Roll Over": play([.clip(.settle), .clip(.roll), .clip(.settle, reverse: true)])
        case "Take a Nap": play([.clip(.settle), .clip(.tuck), .clip(.sleep), .clip(.sleep)] + Self.wake)
        case "Show All Moves": showcase()
        case "Go Home": onPress?()
        default: break
        }
    }
}
