import MacLoungeKit
import SwiftUI

struct CPUHistoryView: View {
    let history: MetricsHistory
    @Binding var range: HistoryRange

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    chartTitle.fixedSize()
                    Spacer(minLength: 0)
                    rangeControls.fixedSize()
                }
                VStack(alignment: .leading, spacing: 0) {
                    chartTitle
                    rangeControls.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 4) {
                    chartTitle
                    rangeMenu
                }
            }

            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let samples = history.samples(in: range, at: now)
                let count = samples.filter { $0.cpuPercent != nil }.count
                HStack(spacing: 5) {
                    VStack(alignment: .trailing) {
                        Text("100%")
                        Spacer(minLength: 0)
                        Text("0%")
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(DeviceFinish.screenInk)
                    graph(samples, start: now - range.seconds)
                        .overlay(alignment: .topLeading) {
                            if count < 2 {
                                Text(count == 0 ? "Waiting for readings" : "Collecting readings")
                                    .font(.caption2)
                                    .foregroundStyle(DeviceFinish.screenInk)
                                    .padding(7)
                            }
                        }
                }
                .frame(height: 74)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("CPU Usage History")
                .accessibilityValue("\(range.displayName), \(count) readings, 0 to 100 percent")
                .accessibilityIdentifier("cpuHistory")
            }

            HStack {
                Text("−\(range.displayName)")
                Spacer()
                Text("Now")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(DeviceFinish.screenInk)
            .accessibilityHidden(true)

        }
    }

    private var chartTitle: some View {
        Text("CPU Usage")
            .font(.caption.weight(.medium))
            .foregroundStyle(DeviceFinish.screenInk)
    }

    private var rangeControls: some View {
        HStack(spacing: 2) {
            ForEach(HistoryRange.allCases) { item in
                Button { range = item } label: {
                    Text(item.displayName)
                        .font(.caption2.monospacedDigit().weight(range == item ? .semibold : .regular))
                        .foregroundStyle(range == item ? DeviceFinish.signal : DeviceFinish.screenInk)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(range == item ? DeviceFinish.signal.opacity(0.12) : .clear,
                                    in: RoundedRectangle(cornerRadius: 4))
                        .frame(minHeight: 33)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(range == item ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("History Range")
    }

    private var rangeMenu: some View {
        Menu {
            Picker("History Range", selection: $range) {
                ForEach(HistoryRange.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(range.displayName)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .foregroundStyle(DeviceFinish.signal)
            .background(DeviceFinish.signal.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("History Range")
        .accessibilityValue(range.displayName)
        .accessibilityIdentifier("cpuHistoryRangeMenu")
    }

    private func graph(_ samples: [MetricsHistory.Sample], start: TimeInterval) -> some View {
        Canvas(rendersAsynchronously: true) { context, size in
            let plotHeight = max(0, size.height - 4)
            var grid = Path()
            for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
                let y = 2 + fraction * plotHeight
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            for fraction in [0.25, 0.50, 0.75] {
                let x = fraction * size.width
                grid.move(to: CGPoint(x: x, y: 2))
                grid.addLine(to: CGPoint(x: x, y: plotHeight + 2))
            }
            context.stroke(grid, with: .color(.white.opacity(0.12)), lineWidth: 0.5)

            var curve = Path()
            var starts = Path()
            var previous: MetricsHistory.Sample?
            for sample in samples {
                if let cpu = sample.cpuPercent {
                    let x = (sample.receivedAt - start) / range.seconds * size.width
                    let point = CGPoint(x: x, y: 2 + (1 - cpu / 100) * plotHeight)
                    if !sample.breakBefore, previous?.cpuPercent != nil {
                        curve.addLine(to: point)
                    } else {
                        curve.move(to: point)
                        starts.addEllipse(in: CGRect(x: point.x - 0.75, y: point.y - 0.75, width: 1.5, height: 1.5))
                    }
                }
                previous = sample
            }
            context.stroke(curve, with: .color(DeviceFinish.signal), lineWidth: 1)
            context.fill(starts, with: .color(DeviceFinish.signal))
        }
        .clipped()
        .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
    }
}
