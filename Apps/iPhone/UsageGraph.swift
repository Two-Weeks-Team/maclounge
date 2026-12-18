import MacLoungeKit
import SwiftUI

struct UsageGraph: View {
    let samples: [MetricsHistory.Sample]
    let start: TimeInterval
    let range: HistoryRange
    let memory: Bool
    var highlightLatest = false

    var body: some View {
        let color = highlightLatest ? (memory ? Color.cyan : Color.mint) : DeviceFinish.signal
        return Canvas(rendersAsynchronously: true) { context, size in
            let inset: CGFloat = highlightLatest ? 4 : 2
            let plotHeight = max(0, size.height - 2 * inset)
            var grid = Path()
            for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
                let y = inset + fraction * plotHeight
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            for fraction in [0.25, 0.50, 0.75] {
                let x = fraction * size.width
                grid.move(to: CGPoint(x: x, y: inset))
                grid.addLine(to: CGPoint(x: x, y: plotHeight + inset))
            }
            context.stroke(grid, with: .color(.white.opacity(0.12)), lineWidth: 0.5)

            var curve = Path()
            var starts = Path()
            var previousHadValue = false
            for sample in samples {
                guard let fraction = memory ? sample.usage : sample.cpuPercent.map({ $0 / 100 }) else {
                    previousHadValue = false
                    continue
                }
                let x = (sample.receivedAt - start) / range.seconds * (size.width - (highlightLatest ? 4 : 0))
                let point = CGPoint(x: x, y: inset + (1 - fraction) * plotHeight)
                if previousHadValue, !sample.breakBefore {
                    curve.addLine(to: point)
                } else {
                    curve.move(to: point)
                    starts.addEllipse(in: CGRect(x: point.x - 0.75, y: point.y - 0.75, width: 1.5, height: 1.5))
                }
                previousHadValue = true
            }
            if highlightLatest {
                context.addFilter(.shadow(color: color.opacity(0.65), radius: 3))
            }
            context.stroke(curve, with: .color(color), lineWidth: highlightLatest ? 1.8 : 1)
            context.fill(starts, with: .color(color))
            if highlightLatest, previousHadValue, let end = curve.currentPoint {
                let dot = Path(ellipseIn: CGRect(x: end.x - 3, y: end.y - 3, width: 6, height: 6))
                context.fill(dot, with: .color(color))
                context.stroke(dot, with: .color(.white), lineWidth: 0.8)
            }
        }
        .clipped()
    }
}
