import SwiftUI

struct StatusApple: View {
    let cpu: Double?
    let staticColors: Bool

    @State private var phaseAnchor = 0.0
    @State private var anchorTime = Date.now
    @State private var speed = 0.0

    private let palette: [Color] = [
        Color(red: 0.46, green: 0.76, blue: 0.36),
        Color(red: 0.95, green: 0.80, blue: 0.34),
        Color(red: 0.96, green: 0.56, blue: 0.32),
        Color(red: 0.90, green: 0.36, blue: 0.38),
        Color(red: 0.70, green: 0.42, blue: 0.70),
        Color(red: 0.35, green: 0.70, blue: 0.86),
    ]

    private var animationSpeed: Double {
        staticColors ? 0 : 0.40 + min(100, max(0, cpu ?? 0)) / 60
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.10, paused: staticColors)) { context in
            let phase = staticColors ? 0 : Int(phase(at: context.date))
            Canvas { canvas, size in
                let side = min(size.width, size.height)
                let square = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2,
                                    width: side, height: side)
                let point: (CGFloat, CGFloat) -> CGPoint = { x, y in
                    CGPoint(x: square.minX + x * side, y: square.minY + y * side)
                }
                let skin = fruitOutline(point)
                var fruit = canvas
                fruit.clip(to: skin)
                for band in palette.indices {
                    let start = 0.24 + CGFloat(band) * 0.119
                    let end = start + 0.121
                    let index = ((band - phase) % palette.count + palette.count) % palette.count
                    fruit.fill(skinBand(from: start, to: end, point: point), with: .color(palette[index]))
                }
                fruit.fill(Path(square), with: .radialGradient(
                    Gradient(colors: [.white.opacity(0.22), .clear, .black.opacity(0.37)]),
                    center: point(0.37, 0.43), startRadius: side * 0.025, endRadius: side * 0.63
                ))
                canvas.stroke(skin, with: .color(.white.opacity(0.20)), lineWidth: side * 0.014)

                let stem = Path { path in
                    path.move(to: point(0.50, 0.37))
                    path.addQuadCurve(to: point(0.47, 0.17), control: point(0.50, 0.24))
                    path.addLine(to: point(0.52, 0.15))
                    path.addQuadCurve(to: point(0.56, 0.37), control: point(0.56, 0.24))
                    path.closeSubpath()
                }
                canvas.fill(stem, with: .color(Color(red: 0.62, green: 0.42, blue: 0.26)))
                let leaf = Path { path in
                    path.move(to: point(0.53, 0.25))
                    path.addQuadCurve(to: point(0.80, 0.10), control: point(0.59, 0.10))
                    path.addQuadCurve(to: point(0.53, 0.25), control: point(0.76, 0.27))
                    path.closeSubpath()
                }
                canvas.fill(leaf, with: .linearGradient(
                    Gradient(colors: [Color(red: 0.65, green: 0.87, blue: 0.43),
                                      Color(red: 0.24, green: 0.50, blue: 0.26)]),
                    startPoint: point(0.62, 0.12), endPoint: point(0.65, 0.27)
                ))
            }
        }
        .onChange(of: animationSpeed, initial: true) { _, newSpeed in
            let now = Date.now
            phaseAnchor = phase(at: now).truncatingRemainder(dividingBy: Double(palette.count))
            anchorTime = now
            speed = newSpeed
        }
    }

    private func fruitOutline(_ point: (CGFloat, CGFloat) -> CGPoint) -> Path {
        Path { path in
            path.move(to: point(0.52, 0.36))
            path.addCurve(to: point(0.26, 0.30), control1: point(0.42, 0.35), control2: point(0.37, 0.27))
            path.addCurve(to: point(0.11, 0.64), control1: point(0.12, 0.33), control2: point(0.06, 0.49))
            path.addCurve(to: point(0.38, 0.94), control1: point(0.14, 0.77), control2: point(0.27, 0.95))
            path.addQuadCurve(to: point(0.52, 0.90), control: point(0.44, 0.92))
            path.addQuadCurve(to: point(0.66, 0.93), control: point(0.57, 0.90))
            path.addCurve(to: point(0.90, 0.60), control1: point(0.76, 0.93), control2: point(0.88, 0.77))
            path.addCurve(to: point(0.74, 0.29), control1: point(0.93, 0.45), control2: point(0.86, 0.31))
            path.addCurve(to: point(0.52, 0.36), control1: point(0.65, 0.27), control2: point(0.57, 0.35))
            path.closeSubpath()
        }
    }

    private func skinBand(from top: CGFloat, to bottom: CGFloat,
                          point: (CGFloat, CGFloat) -> CGPoint) -> Path {
        Path { path in
            path.move(to: point(0, top))
            path.addQuadCurve(to: point(1, top), control: point(0.5, top + 0.055))
            path.addLine(to: point(1, bottom))
            path.addQuadCurve(to: point(0, bottom), control: point(0.5, bottom + 0.055))
            path.closeSubpath()
        }
    }

    private func phase(at date: Date) -> Double {
        phaseAnchor + max(0, date.timeIntervalSince(anchorTime)) * speed
    }
}
