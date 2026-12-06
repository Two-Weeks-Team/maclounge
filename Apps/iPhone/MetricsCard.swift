import MacLoungeKit
import SwiftUI

struct MetricsCard: View {
    let history: MetricsHistory
    let cpuValue: String
    let memoryValue: String
    let pressure: MemoryPressure?
    @Binding var range: HistoryRange
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var activeMetric = Metric.cpu

    private enum Metric {
        case cpu, memory

        var title: String {
            switch self {
            case .cpu: "CPU Usage"
            case .memory: "Memory Usage"
            }
        }

        func fraction(in sample: MetricsHistory.Sample) -> Double? {
            switch self {
            case .cpu: sample.cpuPercent.map { $0 / 100 }
            case .memory: sample.usage
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let samples = history.samples(in: range, at: now)
                ZStack(alignment: .topLeading) {
                    card(for: .cpu, samples: samples, now: now)
                    card(for: .memory, samples: samples, now: now)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.30), value: activeMetric)
            }

            HStack {
                Spacer(minLength: 0)
                if dynamicTypeSize.isAccessibilitySize {
                    rangeMenu
                } else {
                    ViewThatFits(in: .horizontal) {
                        rangeControls.fixedSize()
                        rangeMenu
                    }
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }

            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) { activeMetric = .cpu }

            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                activeMetric = activeMetric == .cpu ? .memory : .cpu
            }
        }
    }

    private func card(for metric: Metric, samples: [MetricsHistory.Sample], now: TimeInterval) -> some View {
        let isActive = activeMetric == metric
        let current = metric == .cpu ? cpuValue : memoryValue
        let accessibilityTitle = metric == .cpu ? "CPU" : "Memory Used / Total"
        return VStack(alignment: .leading, spacing: 5) {
            DashboardMetricRow(title: metric.title, value: current, accessibilityTitle: accessibilityTitle)
            if metric == .memory {
                pressureReading
            } else {
                pressureReading.hidden().accessibilityHidden(true)
            }
            plot(samples, now: now, metric: metric)
        }
        .opacity(isActive ? 1 : 0)
        .allowsHitTesting(isActive)
        .accessibilityHidden(!isActive)
    }

    private var pressureReading: some View {
        let value = pressure?.displayName ?? "Unavailable"
        return HStack(spacing: 5) {
            Text("Memory Pressure")
                .foregroundStyle(DeviceFinish.screenInk)
            Label(value, systemImage: pressureSymbol)
                .fontWeight(.semibold)
                .foregroundStyle(pressure?.displayColor ?? DeviceFinish.screenInk)
        }
        .font(.caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Memory Pressure")
        .accessibilityValue(value)
        .accessibilityIdentifier("pressureStatus")
    }

    private var pressureSymbol: String {
        switch pressure {
        case .normal: "circle.fill"
        case .warning: "exclamationmark.circle.fill"
        case .critical: "exclamationmark.triangle.fill"
        case nil: "circle.dashed"
        }
    }

    private func plot(_ samples: [MetricsHistory.Sample], now: TimeInterval, metric: Metric) -> some View {
        let count = samples.filter { metric.fraction(in: $0) != nil }.count
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                VStack(alignment: .trailing) {
                    Text("100%")
                    Spacer(minLength: 0)
                    Text("0%")
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(DeviceFinish.screenInk)
                graph(samples, start: now - range.seconds, metric: metric)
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
            .accessibilityLabel("\(metric.title) History")
            .accessibilityValue("\(range.displayName), \(count) readings, 0 to 100 percent")
            .accessibilityIdentifier("metricsHistory")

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
        .accessibilityIdentifier("metricsHistoryRangeMenu")
    }

    private func graph(_ samples: [MetricsHistory.Sample], start: TimeInterval, metric: Metric) -> some View {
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
            var previousHadValue = false
            for sample in samples {
                guard let fraction = metric.fraction(in: sample) else {
                    previousHadValue = false
                    continue
                }
                let x = (sample.receivedAt - start) / range.seconds * size.width
                let point = CGPoint(x: x, y: 2 + (1 - fraction) * plotHeight)
                if previousHadValue, !sample.breakBefore {
                    curve.addLine(to: point)
                } else {
                    curve.move(to: point)
                    starts.addEllipse(in: CGRect(x: point.x - 0.75, y: point.y - 0.75, width: 1.5, height: 1.5))
                }
                previousHadValue = true
            }
            context.stroke(curve, with: .color(DeviceFinish.signal), lineWidth: 1)
            context.fill(starts, with: .color(DeviceFinish.signal))
        }
        .clipped()
        .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
    }
}
