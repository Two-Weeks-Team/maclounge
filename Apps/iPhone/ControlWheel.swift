import Darwin
import MacLoungeKit
import SwiftUI

struct ControlWheel: View {
    let selectedAction: MacAction
    let canRun: Bool
    let running: Bool
    let select: (Int) -> Void
    let run: () -> Void
    @State private var dragAngle: Double?
    @State private var distance: Double = 0
    private let size: CGFloat = 174

    var body: some View {
        ZStack {
            outerRim
            ring
            HStack {
                step("chevron.left", title: "Prev", label: "Previous Favorite", offset: -1)
                Spacer(minLength: 58)
                step("chevron.right", title: "Next", label: "Next Favorite", offset: 1)
            }
            .padding(.horizontal, 7)

            Button(action: run) {
                VStack(spacing: 3) {
                    Image(systemName: running ? "hourglass" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                    Text(running ? "BUSY" : "RUN")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(1.1)
                }
                .frame(width: 59, height: 59)
            }
            .buttonStyle(DialCenterStyle(ready: canRun, running: running))
            .disabled(!canRun)
            .accessibilityLabel("Run \(selectedAction.title)")
            .accessibilityValue(running ? "Busy" : (canRun ? "Ready" : "Unavailable"))
            .accessibilityIdentifier("runAction")
        }
        .frame(width: size, height: size)
    }

    private var outerRim: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(white: 0.13), Color(white: 0.28)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Circle().strokeBorder(DeviceFinish.edgeLight, lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.22), radius: 1, y: 1)
            .accessibilityHidden(true)
    }

    private var ring: some View {
        Circle()
            .fill(LinearGradient(colors: [
                Color(red: 0.31, green: 0.32, blue: 0.30),
                Color(red: 0.20, green: 0.21, blue: 0.19),
            ], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Circle().strokeBorder(DeviceFinish.edgeLight, lineWidth: 1)
            }
            .overlay {
                DialIndex(position: MacAction.allCases.firstIndex(of: selectedAction) ?? 0)
                    .stroke(DeviceFinish.caseInk.opacity(0.86), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .padding(13)
                    .allowsHitTesting(false)
            }
            .padding(3)
            .gesture(DragGesture(minimumDistance: 6)
                .onChanged { drag in rotate(at: drag.location) }
                .onEnded { _ in
                    dragAngle = nil
                    distance = 0
                })
            .accessibilityHidden(true)
    }

    private func step(_ symbol: String, title: String, label: String, offset: Int) -> some View {
        Button { select(offset) } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 9, weight: .semibold))
            }
            .frame(width: 44, height: 49)
            .contentShape(Rectangle())
        }
        .buttonStyle(DialStepStyle())
        .accessibilityLabel(label)
    }

    private func rotate(at point: CGPoint) {
        let x = point.x - size / 2
        let y = point.y - size / 2
        guard hypot(x, y) > 34 else {
            dragAngle = nil
            return
        }
        let angle = atan2(y, x)
        defer { dragAngle = angle }
        guard let dragAngle else { return }
        let delta = angle - dragAngle
        distance += atan2(sin(delta), cos(delta))
        guard abs(distance) >= .pi / 4 else { return }
        select(distance > 0 ? 1 : -1)
        distance = 0
    }
}

private struct DialIndex: Shape {
    let position: Int

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let angle = Double(-116 + position * 26) * .pi / 180
        let horizontal = CGFloat(Darwin.cos(angle))
        let vertical = CGFloat(Darwin.sin(angle))
        var mark = Path()
        mark.move(to: CGPoint(x: center.x + (radius - 5) * horizontal,
                              y: center.y + (radius - 5) * vertical))
        mark.addLine(to: CGPoint(x: center.x + radius * horizontal,
                                 y: center.y + radius * vertical))
        return mark
    }
}

private struct DialStepStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? .white : DeviceFinish.caseInk)
            .background(.black.opacity(configuration.isPressed ? 0.25 : 0), in: Capsule())
    }
}

private struct DialCenterStyle: ButtonStyle {
    let ready: Bool
    let running: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .foregroundStyle(ready ? DeviceFinish.caseInk : (running ? DeviceFinish.warning : Color(white: 0.55)))
            .background {
                Circle()
                    .fill(LinearGradient(colors: ready
                        ? [Color(red: pressed ? 0.35 : 0.55, green: pressed ? 0.34 : 0.51, blue: pressed ? 0.29 : 0.43),
                           Color(red: 0.30, green: 0.28, blue: 0.23)]
                        : [Color(white: 0.24), Color(white: 0.14)],
                        startPoint: pressed ? .bottomTrailing : .topLeading,
                        endPoint: pressed ? .topLeading : .bottomTrailing))
                    .overlay {
                        Circle().strokeBorder(pressed ? .black.opacity(0.70) : .white.opacity(0.24), lineWidth: pressed ? 2 : 1)
                    }
                    .shadow(color: .black.opacity(pressed ? 0.10 : 0.28), radius: pressed ? 0 : 1, y: pressed ? 0 : 1)
            }
            .padding(3)
            .background(.black.opacity(0.47), in: Circle())
            .overlay {
                Circle().strokeBorder(DeviceFinish.edgeLight, lineWidth: 1)
            }
            .contentShape(Circle())
    }
}
