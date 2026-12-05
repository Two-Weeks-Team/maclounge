import SwiftUI

struct PixelApple: View {
    let cpu: Double?
    let staticColors: Bool

    @State private var phaseAnchor = 0.0
    @State private var anchorTime = Date.now
    @State private var speed = 0.0

    private let pixels = [
        "..........##...",
        ".........###...",
        "........###....",
        ".....##.#.##...",
        "...############",
        "..#############",
        ".##############",
        ".##############",
        ".##############",
        "..############.",
        "..############.",
        "...##########..",
        "....########...",
        ".....###.##....",
        "......#..#.....",
    ]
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
                let unit = floor(min(size.width, size.height) / CGFloat(pixels.count))
                let left = (size.width - unit * CGFloat(pixels.count)) / 2
                let top = (size.height - unit * CGFloat(pixels.count)) / 2
                for (row, cells) in pixels.enumerated() {
                    let band = row * palette.count / pixels.count
                    let index = ((band - phase) % palette.count + palette.count) % palette.count
                    for (column, cell) in cells.enumerated() where cell == "#" {
                        let rect = CGRect(x: left + CGFloat(column) * unit, y: top + CGFloat(row) * unit,
                                          width: unit, height: unit)
                        canvas.fill(Path(rect), with: .color(palette[index]))
                    }
                }
            }
        }
        .onChange(of: animationSpeed, initial: true) { _, newSpeed in
            let now = Date.now
            phaseAnchor = phase(at: now).truncatingRemainder(dividingBy: Double(palette.count))
            anchorTime = now
            speed = newSpeed
        }
    }

    private func phase(at date: Date) -> Double {
        phaseAnchor + max(0, date.timeIntervalSince(anchorTime)) * speed
    }
}
