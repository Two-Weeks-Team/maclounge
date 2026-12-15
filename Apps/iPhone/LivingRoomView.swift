import MacLoungeKit
import SwiftUI

struct LivingRoomView<Header: View>: View {
    @ObservedObject var link: PhoneLink
    let dark: Bool
    let reduceMotion: Bool
    @Binding var range: HistoryRange
    let memoryText, diskText: String
    let review: (() -> Void)?
    @ViewBuilder let header: () -> Header
    @State private var memory = false

    private var cpu: BowlReading? { BowlReading(percent: link.metrics?.cpuPercent) }
    private var water: BowlReading? {
        guard let metrics = link.metrics, let used = metrics.memoryUsed, metrics.memoryTotal > 0 else { return nil }
        return BowlReading(percent: Double(used) / Double(metrics.memoryTotal) * 100)
    }

    var body: some View {
        GeometryReader { viewport in
            let scale = viewport.size.width / 390
            ZStack {
                RoomWindow(dark: dark, reduceMotion: reduceMotion)
                television.position(x: 172, y: 343)
                Image(systemName: "apple.logo")
                    .font(.system(size: 14)).foregroundStyle(DeviceFinish.caseInk).position(x: 172, y: 438)
                    .accessibilityHidden(true)
                drive.position(x: 222, y: 491)
                bowl(cpu, isWater: false).position(x: 103, y: 729.5)
                bowl(water, isWater: true).position(x: 287, y: 729.5)
                RoomCat(visit: link.visit, reduceMotion: reduceMotion, cpu: cpu, water: water,
                        graph: (memory ? water : cpu).map { 1 - $0.remaining })
                VStack(spacing: 5) {
                    header()
                    visitCaption
                    Spacer()
                }
                .padding(.top, 49)
            }
            .frame(width: 390, height: 844)
            .scaleEffect(scale)
            .position(x: viewport.size.width / 2, y: viewport.size.height / 2)
            .buttonStyle(.plain)
        }
        .background(dark ? Color.black : Color(red: 0.94, green: 0.88, blue: 0.79))
    }

    private var television: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(memory ? "Memory Usage" : "CPU Usage") { memory.toggle() }
                    .font(.system(size: 14, weight: .semibold))
                    .frame(height: 44)
                Spacer()
                ForEach(HistoryRange.allCases) { item in
                    Button {
                        range = item
                    } label: {
                        Text(item == .oneHour ? "1h" : "\(item.rawValue / 60)m")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 40, height: 24)
                            .background(.white.opacity(item == range ? 0.15 : 0), in: Capsule())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(item.displayName)
                    .accessibilityAddTraits(item == range ? .isSelected : [])
                }
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let samples = link.metricsHistory.samples(in: range, at: now)
                HStack(spacing: 6) {
                    UsageGraph(samples: samples, start: now - range.seconds, range: range,
                               memory: memory, highlightLatest: true)
                        .overlay(alignment: .leading) {
                            if samples.count < 2 { Text("Collecting readings…") }
                        }
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("100%")
                        Spacer()
                        Text("50%")
                        Spacer()
                        Text("0%")
                    }
                }
                .frame(height: 70)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(memory ? "Memory History" : "CPU History")
                .accessibilityValue("\(range.displayName), \(samples.count) readings")
            }
            HStack {
                Text("\(range.displayName) ago")
                Spacer()
                Text("Now")
            }
            .padding(.trailing, 36)
            HStack(spacing: 5) {
                if let pressure = link.metrics?.memoryPressure {
                    Image(systemName: pressure == .normal ? "circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(pressure.displayColor)
                        .accessibilityLabel("Memory pressure \(pressure.displayName)")
                }
                Text("Memory used")
                Spacer()
                Text(memoryText).fontWeight(.semibold)
            }
            .font(.system(size: 12))
            .padding(.top, 6)
        }
        .frame(width: 278)
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.white)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    @ViewBuilder private var drive: some View {
        if let review {
            Button(action: review) { diskReading }
                .accessibilityIdentifier("diskFree")
        } else {
            diskReading.accessibilityElement(children: .combine)
        }
    }

    private var diskReading: some View {
        VStack(spacing: 5) {
            HStack {
                Text("Disk Free").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(diskText).font(.system(size: 17, weight: .bold)).monospacedDigit()
            }
            if let free = link.metrics?.diskFree, let total = link.metrics?.diskTotal, total > 0 {
                ProgressView(value: min(1, Double(free) / Double(total)))
                    .tint(dark ? .mint : .teal)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 190, height: 46)
        .contentShape(Rectangle())
        .foregroundStyle(dark ? Color.white : DeviceFinish.caseInk)
    }

    private func bowl(_ reading: BowlReading?, isWater: Bool) -> some View {
        Button {
            memory = isWater
        } label: {
            ZStack(alignment: .topLeading) {
                if let reading {
                    let height = reading.remaining * (isWater ? 65 : 62)
                    LoungeImages.swiftUI(isWater ? "living-mem" : "living-cpu")?
                        .resizable().frame(width: 176, height: 84)
                        .offset(y: 66 - height)
                        .opacity(height > 0 ? 1 : 0)
                        .frame(width: 176, height: 137, alignment: .top)
                        .mask {
                            Path { path in
                                path.move(to: CGPoint(x: 10, y: 14))
                                path.addQuadCurve(to: CGPoint(x: 166, y: 14), control: CGPoint(x: 88, y: -2))
                                path.addLine(to: CGPoint(x: 155, y: 65))
                                path.addQuadCurve(to: CGPoint(x: 21, y: 65), control: CGPoint(x: 88, y: 81))
                                path.closeSubpath()
                            }
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: height)
                }
                VStack(spacing: 0) {
                    Text(isWater ? "MEM" : "CPU")
                        .font(.system(size: 12, weight: .bold)).tracking(1)
                        .overlay(alignment: .leading) {
                            if memory == isWater {
                                Circle().fill(isWater ? Color.cyan : .mint)
                                    .frame(width: 6, height: 6).offset(x: -13)
                            }
                        }
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(reading.map { String($0.percent) } ?? "—")
                            .font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                        if reading != nil { Text("%").font(.system(size: 17, weight: .bold)) }
                    }
                }
                .foregroundStyle(dark ? Color.white : DeviceFinish.caseInk)
                .position(x: 88, y: 99)
            }
            .frame(width: 176, height: 137)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(isWater ? "Memory usage" : "CPU usage")
        .accessibilityValue(reading.map { "\($0.percent)%" } ?? "Unavailable")
        .accessibilityHint("Show history on the TV")
        .accessibilityIdentifier(isWater ? "memoryBowl" : "cpuBowl")
    }

    private var visitText: String? {
        switch link.visit.stage {
        case .home: LoungeScene.notice(for: link.visit.outcome)
        case .leaving: "Heading to your Mac…"
        case .away: link.visit.acknowledged ? "Visiting your Mac" : "Heading to your Mac…"
        case .recalling, .coming: "Coming home…"
        }
    }

    @ViewBuilder private var visitCaption: some View {
        if let visitText {
            HStack {
                Text(visitText).accessibilityIdentifier("visitStatus")
                if link.visit.stage == .away || link.visit.stage == .leaving {
                    Button("Call Home") { link.callCatHome() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("callHome")
                }
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(.regularMaterial, in: Capsule())
        }
    }
}
