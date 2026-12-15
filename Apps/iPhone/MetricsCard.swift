import MacLoungeKit
import SwiftUI

struct MetricsCard: View {
    let history: MetricsHistory
    let cpuValue: String
    let memoryValue: String
    let pressure: MemoryPressure?
    let diskFree: String?
    let diskTotal: String?
    @Binding var range: HistoryRange
    let reviewDisk: (() -> Void)?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var axisMinimum: CGFloat = 38
    @State private var rotatingMetric = Metric.cpu
    @AccessibilityFocusState private var focusedReading: Reading?
    @AppStorage("historyGraphDisplay") private var display = Display.automatic

    private enum Display: String, CaseIterable {
        case automatic, cpu, memory

        var choice: String {
            switch self {
            case .automatic: "Automatic"
            case .cpu: "Keep CPU"
            case .memory: "Keep Memory"
            }
        }

        var title: String {
            switch self {
            case .automatic: "Auto"
            case .cpu: "CPU"
            case .memory: "Memory"
            }
        }
    }

    private var activeMetric: Metric {
        switch display {
        case .automatic: rotatingMetric
        case .cpu: .cpu
        case .memory: .memory
        }
    }

    private enum Reading: Hashable {
        case primary(Metric), history(Metric), secondary(Metric)
    }

    private enum Rotation { case stopped, paused, running }

    private var rotation: Rotation {
        guard scenePhase == .active, display == .automatic else { return .stopped }
        // Keep the currently focused value in the accessibility tree while it is being read.
        return focusedReading == nil ? .running : .paused
    }

    private enum Metric: Hashable {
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
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .trailing, spacing: 3) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let now = ProcessInfo.processInfo.systemUptime
                    let samples = history.samples(in: range, at: now)
                    VStack(alignment: .leading, spacing: 5) {
                        rotatingContent { metric in
                            primaryReading(for: metric)
                                .accessibilityFocused($focusedReading, equals: .primary(metric))
                        }
                        rotatingContent { metric in
                            plot(samples, now: now, metric: metric)
                                .accessibilityFocused($focusedReading, equals: .history(metric))
                        }
                    }
                    // Change the unit, numbers and graph together. A crossfade superimposes % and GB.
                    .animation(nil, value: activeMetric)
                }

                Text("Now")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(DeviceFinish.screenInk)
                    .accessibilityHidden(true)
            }

            ViewThatFits(in: .horizontal) {
                if !dynamicTypeSize.isAccessibilitySize {
                    controls(rangeControls)
                    controls(rangeMenu)
                }
                VStack(alignment: .leading, spacing: 8) {
                    rangeMenu
                    displayMenu
                    pressureReading.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }

            VStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    DashboardMetricRow(title: "Memory", value: memoryValue,
                                       accessibilityTitle: "Memory Used / Total", textStyle: .subheadline)
                        .accessibilityFocused($focusedReading, equals: .secondary(.memory))
                        .opacity(activeMetric == .cpu ? 1 : 0)
                        .accessibilityHidden(activeMetric != .cpu)
                    DashboardMetricRow(title: "CPU", value: cpuValue, textStyle: .subheadline)
                        .accessibilityFocused($focusedReading, equals: .secondary(.cpu))
                        .opacity(activeMetric == .memory ? 1 : 0)
                        .accessibilityHidden(activeMetric != .memory)
                }
                .animation(nil, value: activeMetric)
                diskReading
            }
            .padding(.top, 4)
        }
        .task(id: rotation) {
            switch rotation {
            case .stopped:
                // Start the next automatic session on CPU even when Memory was last visible.
                rotatingMetric = .cpu
                return
            case .paused:
                return
            case .running:
                break
            }

            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                rotatingMetric = rotatingMetric == .cpu ? .memory : .cpu
            }
        }
    }

    private func primaryReading(for metric: Metric) -> some View {
        let current = metric == .cpu ? cpuValue : memoryValue
        let accessibilityTitle = metric == .cpu ? "CPU" : "Memory Used / Total"
        return DashboardMetricRow(title: metric.title, value: current,
                                  accessibilityTitle: accessibilityTitle, textStyle: .subheadline, valueStyle: .title2)
    }

    private func rotatingContent<Content: View>(_ content: (Metric) -> Content) -> some View {
        ZStack(alignment: .topLeading) {
            content(.cpu)
                .opacity(activeMetric == .cpu ? 1 : 0)
                .allowsHitTesting(activeMetric == .cpu)
                .accessibilityHidden(activeMetric != .cpu)
            content(.memory)
                .opacity(activeMetric == .memory ? 1 : 0)
                .allowsHitTesting(activeMetric == .memory)
                .accessibilityHidden(activeMetric != .memory)
        }
    }

    private var pressureReading: some View {
        let value = pressure?.displayName ?? "Unavailable"
        return VStack(alignment: .trailing, spacing: 2) {
            Text("Memory Pressure")
                .foregroundStyle(DeviceFinish.screenInk)
            Label(value, systemImage: pressureSymbol)
                .fontWeight(.semibold)
                .foregroundStyle(pressure?.displayColor ?? DeviceFinish.screenInk)
        }
        .font(.caption2)
        .multilineTextAlignment(.trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Memory Pressure")
        .accessibilityAddTraits(.isStaticText)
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
        let readingCount = count == 1 ? "1 reading" : "\(count) readings"
        return HStack(spacing: 5) {
            VStack(alignment: .trailing) {
                Text("100%")
                Spacer(minLength: 0)
                Text("0%")
            }
            .font(.system(.caption2, design: .monospaced))
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(DeviceFinish.screenInk)
            UsageGraph(samples: samples, start: now - range.seconds, range: range, memory: metric == .memory)
                .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                .overlay(alignment: .topLeading) {
                    if count < 2 {
                        ViewThatFits(in: .horizontal) {
                            Text(count == 0 ? "Waiting for readings" : "Collecting readings").fixedSize()
                            Text(count == 0 ? "Waiting…" : readingCount)
                        }
                        .font(.caption2)
                        .foregroundStyle(DeviceFinish.screenInk)
                        .padding(7)
                    }
                }
        }
        .frame(height: max(104, axisMinimum))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("\(metric.title) History")
        .accessibilityValue("\(range.displayName), \(readingCount), 0 to 100 percent")
        .accessibilityIdentifier("metricsHistory")
    }

    @ViewBuilder
    private var diskReading: some View {
        switch (diskFree, diskTotal) {
        case let (free?, total?):
            diskRow("Disk Free / Total", value: "\(free) / \(total)")
        case let (free?, nil):
            diskRow("Disk Free", value: free)
        case let (nil, total?):
            diskRow("Disk Total", value: total)
        case (nil, nil):
            EmptyView()
        }
    }

    @ViewBuilder
    private func diskRow(_ title: String, value: String) -> some View {
        let row = DashboardMetricRow(title: title, value: value, textStyle: .subheadline)
        if let reviewDisk {
            Button(action: reviewDisk) {
                HStack(spacing: 6) {
                    DashboardMetricRow(title: title == "Disk Free / Total" ? "Disk Free" : title,
                                       value: value, accessibilityTitle: title, textStyle: .subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityHidden(true)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(DeviceFinish.signal)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .accessibilityHint("Review files on your Mac")
            .accessibilityIdentifier("metric-\(title)")
        } else {
            row
        }
    }

    private func controls(_ ranges: some View) -> some View {
        HStack(spacing: 4) {
            ranges.fixedSize()
            displayMenu.fixedSize()
            Spacer(minLength: 0)
            pressureReading.fixedSize()
        }
    }

    private var displayMenu: some View {
        Menu {
            Picker("History Graph", selection: $display) {
                ForEach(Display.allCases, id: \.self) { option in
                    Text(option.choice).tag(option)
                }
            }
        } label: {
            HStack(spacing: 4) {
                // Reserve the widest choice so changing graphs never shifts the other controls.
                ZStack {
                    Text(Display.memory.title).hidden()
                    Text(display.title)
                }
                Image(systemName: "chevron.down")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(DeviceFinish.signal)
            .fixedSize()
            .padding(.horizontal, 4)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("History Graph")
        .accessibilityInputLabels([Text(display.title), Text("History Graph")])
        .accessibilityValue(display.choice)
        .accessibilityHint("Choose a graph to keep on screen or switch every five seconds.")
        .accessibilityIdentifier("historyDisplay")
    }

    private var rangeControls: some View {
        HStack(spacing: 2) {
            ForEach(HistoryRange.allCases) { item in
                Button { range = item } label: {
                    Text(item.displayName)
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(range == item ? DeviceFinish.screen : DeviceFinish.screenInk)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(range == item ? DeviceFinish.signal : .clear,
                                    in: RoundedRectangle(cornerRadius: 4))
                        .frame(minWidth: 44, minHeight: 44)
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
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(DeviceFinish.screen)
            .background(DeviceFinish.signal, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("History Range")
        .accessibilityValue(range.displayName)
        .accessibilityIdentifier("metricsHistoryRangeMenu")
    }
}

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
