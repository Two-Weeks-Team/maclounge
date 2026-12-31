import MacLoungeKit
import SwiftUI

/// The picture and VoiceOver describe the same metric at the same instant.
struct UsageHistory {
    struct Point {
        let timeFraction: Double
        let percent: Double
        let startsSegment: Bool

        func position(in size: CGSize) -> CGPoint {
            // Leave room for the entire marker at 0%, 100% and both ends of the window.
            CGPoint(x: 4 + timeFraction * max(0, size.width - 8),
                    y: 4 + (1 - percent / 100) * max(0, size.height - 8))
        }
    }

    let range: HistoryRange
    let points: [Point]
    let recent: MetricsHistory.Sample?
    let percent: Int?
    let isStarting: Bool
    let isCurrent: Bool
    let caption: String
    let accessibilityValue: String

    init(history: MetricsHistory, range: HistoryRange, memory: Bool, now: TimeInterval, status: ConnectionStatus) {
        self.range = range
        let samples = history.samples(in: range, at: now)
        let fresh = ConnectionStatus.resolve(lastReceivedAt: samples.last?.receivedAt, now: now) == .live
        recent = status == .live && fresh ? samples.last : nil

        var series: [Point] = []
        series.reserveCapacity(samples.count)
        var previousHadValue = false
        for sample in samples {
            guard let value = memory ? sample.usage.map({ $0 * 100 }) : sample.cpuPercent else {
                previousHadValue = false
                continue
            }
            let time = (sample.receivedAt - (now - range.seconds)) / range.seconds
            series.append(Point(timeFraction: time, percent: value,
                                startsSegment: !previousHadValue || sample.breakBefore))
            previousHadValue = true
        }
        points = series
        percent = series.last.map { Int($0.percent.rounded()) }
        isStarting = samples.isEmpty && status != .stale
        // A fresh packet can omit just this metric. Keep its last point at its actual time.
        isCurrent = previousHadValue && recent != nil
        if let value = percent {
            caption = isCurrent ? "Current" : "Previous"
            let detail = isCurrent ? "now \(value) percent" : "last \(value) percent, current unavailable"
            let count = series.count == 1 ? "1 reading" : "\(series.count) readings"
            accessibilityValue = "\(range.displayName), 0 to 100 percent, \(count), \(detail)"
        } else {
            if isStarting {
                caption = status == .waiting ? "Waiting for Mac" : "Collecting readings…"
            } else {
                caption = memory ? "No memory readings" : "No CPU readings"
            }
            accessibilityValue = "\(range.displayName), 0 readings, \(isStarting ? caption : "unavailable")"
        }
    }
}

struct UsageGraph: View {
    let history: UsageHistory
    let tint: Color
    @ScaledMetric(relativeTo: .headline) private var captionSize: CGFloat = 15
    @ScaledMetric(relativeTo: .title) private var valueSize: CGFloat = 28

    var body: some View {
        if let percent = history.percent {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(history.caption)
                        .font(.system(size: min(captionSize, 17), weight: .medium))
                    Text(verbatim: "\(percent)%")
                        .font(.system(size: min(valueSize, 33), weight: .bold, design: .rounded))
                        .foregroundStyle(history.isCurrent ? tint : .white)
                }
                .frame(width: 82, alignment: .leading)
                VStack(spacing: 2) {
                    HStack(spacing: 4) {
                        plot
                        VStack(alignment: .trailing, spacing: 0) {
                            Text("100%")
                            Spacer()
                            Text("50%")
                            Spacer()
                            Text("0%")
                        }
                        .frame(width: 32, alignment: .trailing)
                    }
                    HStack {
                        Text("\(history.range.displayName) ago")
                        Spacer()
                        Text("Now")
                    }
                    .padding(.trailing, 36)
                }
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: history.isStarting ? "clock" : "minus.circle")
                    .foregroundStyle(tint)
                Text(history.caption)
            }
            .font(.system(size: min(captionSize, 20), weight: .semibold, design: .rounded))
        }
    }

    private var plot: some View {
        let color = history.isCurrent ? tint : Color(white: 0.8)
        return Canvas { context, size in
            var grid = Path()
            for fraction in [0.0, 0.5, 1.0] {
                let y = 4 + fraction * max(0, size.height - 8)
                grid.move(to: CGPoint(x: 4, y: y))
                grid.addLine(to: CGPoint(x: size.width - 4, y: y))
            }
            context.stroke(grid, with: .color(.white.opacity(0.25)), lineWidth: 0.6)

            var curve = Path()
            var starts = Path()
            for (index, sample) in history.points.enumerated() {
                let point = sample.position(in: size)
                if sample.startsSegment {
                    curve.move(to: point)
                    if index != history.points.count - 1 {
                        starts.addEllipse(in: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3))
                    }
                } else {
                    curve.addLine(to: point)
                }
            }
            context.stroke(curve, with: .color(color), lineWidth: 1.8)
            context.fill(starts, with: .color(color))
            if let end = history.points.last?.position(in: size) {
                let dot = Path(ellipseIn: CGRect(x: end.x - 3, y: end.y - 3, width: 6, height: 6))
                context.fill(dot, with: .color(history.isCurrent ? color : .black))
                context.stroke(dot, with: .color(color), lineWidth: 1.5)
            }
        }
        .clipped()
    }
}
