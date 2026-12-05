import MacLoungeKit
import SwiftUI

struct MemoryHistoryView: View {
    let history: MemoryHistory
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
                    rangeControls
                }
            }

            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let samples = history.samples(in: range, at: now)
                let count = samples.filter { $0.usage != nil || $0.pressure != nil }.count
                graph(samples, start: now - range.seconds)
                    .frame(height: 74)
                    .overlay(alignment: .topLeading) {
                        if count < 2 {
                            Text(count == 0 ? "Waiting for readings" : "Collecting readings")
                                .font(.caption2)
                                .foregroundStyle(DeviceFinish.screenInk)
                                .padding(7)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Memory History")
                    .accessibilityValue("\(range.displayName), \(count) readings")
                    .accessibilityIdentifier("memoryHistory")
            }

            HStack {
                Text("−\(range.displayName)")
                Spacer()
                Text("Now")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(DeviceFinish.screenInk)
            .accessibilityHidden(true)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { legend }
                VStack(alignment: .leading, spacing: 3) { legend }
            }
            .font(.caption2)
            .accessibilityHidden(true)
        }
    }

    private var chartTitle: some View {
        Text("Memory Used")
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

    @ViewBuilder
    private var legend: some View {
        Text("Pressure").foregroundStyle(DeviceFinish.screenInk)
        ForEach(MemoryPressure.allCases, id: \.self) { pressure in
            Label {
                Text(pressure.displayName)
            } icon: {
                RoundedRectangle(cornerRadius: 1)
                    .fill(pressure.displayColor)
                    .frame(width: 9, height: 3)
            }
            .foregroundStyle(DeviceFinish.screenInk)
            .fixedSize()
        }
    }

    private func graph(_ samples: [MemoryHistory.Sample], start: TimeInterval) -> some View {
        Canvas(rendersAsynchronously: true) { context, size in
            let waveformHeight = size.height - 15
            let end = start + range.seconds
            func x(_ sample: MemoryHistory.Sample) -> CGFloat {
                let fraction = (sample.receivedAt - start) / (end - start)
                return max(0, min(size.width, CGFloat(fraction) * size.width))
            }
            func usageY(_ usage: Double) -> CGFloat {
                (1 - CGFloat(usage)) * (waveformHeight - 5) + 2
            }
            func pressureY(_ pressure: MemoryPressure) -> CGFloat {
                switch pressure {
                case .normal: size.height - 3
                case .warning: size.height - 8
                case .critical: size.height - 13
                }
            }
            var grid = Path()
            for y in [0.25, 0.5, 0.75, 1.0].map({ $0 * waveformHeight }) {
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            for fraction in [0.25, 0.50, 0.75] {
                let x = fraction * size.width
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: waveformHeight))
            }
            context.stroke(grid, with: .color(.white.opacity(0.12)), lineWidth: 0.5)

            var usagePath = Path()
            var usageMarks = Path()
            var pressurePaths: [MemoryPressure: Path] = [:]
            var pressureMarks: [MemoryPressure: Path] = [:]
            var previous: MemoryHistory.Sample?
            for sample in samples {
                let position = x(sample)
                if let usage = sample.usage {
                    let point = CGPoint(x: position, y: usageY(usage))
                    if let previous, !sample.breakBefore, previous.usage != nil {
                        usagePath.addLine(to: point)
                    } else {
                        usagePath.move(to: point)
                        let mark = CGRect(x: max(0, position - 0.75), y: point.y - 0.75, width: 1.5, height: 1.5)
                        usageMarks.addEllipse(in: mark)
                    }
                }
                if let pressure = sample.pressure {
                    let y = pressureY(pressure)
                    if let previous, !sample.breakBefore, let priorPressure = previous.pressure {
                        let bottom = pressureY(priorPressure)
                        pressurePaths[priorPressure, default: Path()].move(to: CGPoint(x: x(previous), y: bottom))
                        pressurePaths[priorPressure, default: Path()].addLine(to: CGPoint(x: position, y: bottom))
                        pressurePaths[priorPressure, default: Path()].addLine(to: CGPoint(x: position, y: y))
                    }
                    if sample.breakBefore || previous?.pressure != pressure {
                        let mark = CGRect(x: max(0, position - 1), y: y - 0.8, width: 1.5, height: 1.6)
                        pressureMarks[pressure, default: Path()].addRect(mark)
                    }
                }
                previous = sample
            }
            context.stroke(usagePath, with: .color(DeviceFinish.signal), lineWidth: 1)
            context.fill(usageMarks, with: .color(DeviceFinish.signal))
            for pressure in MemoryPressure.allCases {
                if let path = pressurePaths[pressure] {
                    context.stroke(path, with: .color(pressure.displayColor), lineWidth: 1.8)
                }
                if let marks = pressureMarks[pressure] {
                    context.fill(marks, with: .color(pressure.displayColor))
                }
            }
        }
        .clipped()
        .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
    }
}
