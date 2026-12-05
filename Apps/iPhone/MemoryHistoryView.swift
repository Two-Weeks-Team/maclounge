import MacLoungeKit
import SwiftUI

struct MemoryHistoryView: View {
    let history: MemoryHistory
    @Binding var range: HistoryRange

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("History Range", selection: $range) {
                ForEach(HistoryRange.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("historyRange")

            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let samples = history.samples(in: range, at: now)
                graph(samples, start: now - range.seconds)
                    .frame(height: 59)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Memory History")
                    .accessibilityValue("\(range.displayName), \(samples.count) readings")
                    .accessibilityIdentifier("memoryHistory")
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) {
                    legend
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 3) { legend }
            }
            .font(.caption2)
            .accessibilityHidden(true)
        }
    }

    private var legend: some View {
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
        Canvas { context, size in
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
            var previous: MemoryHistory.Sample?
            for sample in samples {
                let position = x(sample)
                if let usage = sample.usage {
                    let point = CGPoint(x: position, y: usageY(usage))
                    if let previous, !sample.breakBefore, let priorValue = previous.usage {
                        usagePath.move(to: CGPoint(x: x(previous), y: usageY(priorValue)))
                        usagePath.addLine(to: point)
                    } else {
                        let mark = CGRect(x: max(0, position - 0.75), y: point.y - 0.75, width: 1.5, height: 1.5)
                        context.fill(Path(ellipseIn: mark), with: .color(DeviceFinish.signal))
                    }
                }
                if let pressure = sample.pressure {
                    let y = pressureY(pressure)
                    if let previous, !sample.breakBefore, let priorPressure = previous.pressure {
                        var step = Path()
                        let left = x(previous)
                        let bottom = pressureY(priorPressure)
                        step.move(to: CGPoint(x: left, y: bottom))
                        step.addLine(to: CGPoint(x: position, y: bottom))
                        step.addLine(to: CGPoint(x: position, y: y))
                        context.stroke(step, with: .color(priorPressure.displayColor), lineWidth: 1.8)
                    }
                    let mark = CGRect(x: max(0, position - 1), y: y - 0.8, width: 1.5, height: 1.6)
                    context.fill(Path(mark), with: .color(pressure.displayColor))
                }
                previous = sample
            }
            context.stroke(usagePath, with: .color(DeviceFinish.signal), lineWidth: 1)
        }
        .clipped()
        .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
    }
}
