import MacLoungeKit
import SwiftUI

struct RoomWindow: View {
    let dark: Bool
    let reduceMotion: Bool
    @State private var brightness = UIScreen.main.brightness

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { tick in
            #if DEBUG && targetEnvironment(simulator)
            // Exercise the real sky at another instant without moving deadlines or the system clock.
            let date = ProcessInfo.processInfo.environment["MacLoungeUITestSkyTime"]
                .flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } ?? tick.date
            #else
            let date = tick.date
            #endif
            let sky = RoomSky(date: date)
            let altitude = sky.sun.altitude
            let mix = min(1, max(0, (altitude + 9) / 8))
            let daylight = min(1, max(0, (altitude + 1) / 9))
            ZStack {
                if mix < 1 { plate("night") }
                if mix > 0 && daylight < 1 { plate("dusk").opacity(mix) }
                if daylight > 0 { plate("day").opacity(daylight) }
                if altitude >= -0.27 {
                    Circle().fill(Color(red: 1, green: 0.99, blue: 0.88))
                        .frame(width: 24, height: 24)
                        .shadow(color: .yellow, radius: 14)
                        .shadow(color: .white, radius: 21)
                        .position(point(sky.sun))
                }
                if sky.moon.altitude >= -0.27 && sky.illuminated > 0.005 {
                    Moon(phase: sky.illuminated)
                        .fill(Color(red: 1, green: 0.98, blue: 0.87))
                        .frame(width: 29, height: 29)
                        .rotationEffect(.radians(atan2(sky.towardSun.y, sky.towardSun.x)))
                        .shadow(color: .white.opacity(0.45), radius: 7)
                        .opacity(1 - 0.52 * daylight)
                        .position(point(sky.moon))
                }
            }
        }
        // Screen brightness is only a gentle indoor cue. Never write to the system setting.
        .brightness((brightness - 0.6) * 0.1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 1.2), value: brightness)
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
            brightness = UIScreen.main.brightness
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func plate(_ time: String) -> some View {
        LoungeImages.swiftUI("living-\(time)")?.resizable()
            .brightness(dark ? -0.13 : 0)
    }

    private func point(_ body: RoomSky.Position) -> CGPoint {
        CGPoint(x: min(221, max(58, 139 + (body.azimuth - 180) * 0.59)),
                y: 226 - min(87, max(0, body.altitude)) * 1.08)
    }
}

private struct Moon: Shape {
    let phase: Double

    func path(in rect: CGRect) -> Path {
        let r = rect.width / 2
        var path = Path()
        path.addArc(center: CGPoint(x: r, y: r), radius: r,
                    startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        for i in 1...40 {
            let angle = Double(i) * .pi / 40
            path.addLine(to: CGPoint(x: r + r * (1 - 2 * phase) * sin(angle), y: r + r * cos(angle)))
        }
        path.closeSubpath()
        return path
    }
}
