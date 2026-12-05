import AppKit

@MainActor
enum MacMenuIcon {
    static let waiting = make(connected: false, label: "MacLounge, Waiting for USB")
    static let connected = make(connected: true, label: "MacLounge, Connected via USB")
    static let wifi = NSImage(systemSymbolName: "wifi", accessibilityDescription: "MacLounge, Connected via Wi-Fi") ?? connected

    private static func make(connected: Bool, label: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let display = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 6, width: 12, height: 8.5),
                                       xRadius: 1.75, yRadius: 1.75)
            display.lineWidth = 1.5
            display.stroke()

            let stand = NSBezierPath()
            stand.move(to: NSPoint(x: 7.5, y: 6))
            stand.line(to: NSPoint(x: 7.5, y: 3.5))
            stand.move(to: NSPoint(x: 4.75, y: 3.5))
            stand.line(to: NSPoint(x: 10.25, y: 3.5))
            stand.lineWidth = 1.5
            stand.lineCapStyle = .round
            stand.stroke()

            let plug = NSBezierPath(ovalIn: NSRect(x: 16.1, y: 7.5, width: 2.8, height: 2.8))
            if connected {
                let cable = NSBezierPath()
                cable.move(to: NSPoint(x: 13.5, y: 8.9))
                cable.line(to: NSPoint(x: 17.5, y: 8.9))
                cable.lineWidth = 1.5
                cable.stroke()
                plug.fill()
            } else {
                plug.lineWidth = 1.2
                plug.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}
