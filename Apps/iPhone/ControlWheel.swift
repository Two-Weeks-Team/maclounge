import Darwin
import MacLoungeKit
import SwiftUI

struct ControlWheel: View {
    let size: CGFloat
    let selectedAction: MacAction
    let canRun: Bool
    let running: Bool
    let select: (Int) -> Void
    let run: () -> Void
    @State private var dragAngle: Double?
    @State private var distance: Double = 0

    var body: some View {
        ZStack {
            outerRim
            ring
            HStack {
                step("chevron.left", title: "Prev", label: "Previous Favorite", offset: -1)
                Spacer(minLength: 64)
                step("chevron.right", title: "Next", label: "Next Favorite", offset: 1)
            }
            .padding(.horizontal, 12)

            Button(action: run) {
                VStack(spacing: 3) {
                    Image(systemName: running ? "hourglass" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                    Text(running ? "BUSY" : "RUN")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(1.1)
                }
                .frame(width: centerSize, height: centerSize)
            }
            .buttonStyle(DialCenterStyle(ready: canRun, running: running))
            .disabled(!canRun)
            .accessibilityLabel("Run \(selectedAction.title)")
            .accessibilityValue(running ? "Busy" : (canRun ? "Ready" : "Unavailable"))
            .accessibilityIdentifier("runAction")
        }
        .frame(width: size, height: size)
    }

    private var centerSize: CGFloat { max(63, size * 0.33) }

    private var outerRim: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(white: 0.46), Color(white: 0.78), Color(white: 0.69)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Circle().strokeBorder(DeviceFinish.edgeLight, lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.16), radius: 1, y: 1)
            .accessibilityHidden(true)
    }

    private var ring: some View {
        Circle()
            .fill(LinearGradient(stops: [
                .init(color: Color(red: 0.97, green: 0.97, blue: 0.95), location: 0),
                .init(color: Color(red: 0.90, green: 0.91, blue: 0.90), location: 0.34),
                .init(color: Color(red: 0.77, green: 0.79, blue: 0.79), location: 1),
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
            .contentShape(Circle())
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
        guard hypot(x, y) > centerSize / 2 else {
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
            .foregroundStyle(DeviceFinish.caseInk)
            .background(.black.opacity(configuration.isPressed ? 0.12 : 0), in: Capsule())
    }
}

private struct DialCenterStyle: ButtonStyle {
    let ready: Bool
    let running: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .foregroundStyle(ready ? Color(white: 0.96) : (running ? DeviceFinish.warning : Color(white: 0.66)))
            .background {
                Circle()
                    .fill(LinearGradient(colors: ready
                        ? [Color(white: pressed ? 0.20 : 0.37), Color(white: pressed ? 0.30 : 0.23)]
                        : [Color(white: 0.32), Color(white: 0.26)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay {
                        Circle().strokeBorder(pressed ? .black.opacity(0.55) : .white.opacity(0.22), lineWidth: pressed ? 2 : 1)
                    }
            }
            .padding(3)
            .background(Color(white: pressed ? 0.33 : 0.45), in: Circle())
            .overlay {
                Circle().strokeBorder(.black.opacity(0.35), lineWidth: 0.7)
            }
            .contentShape(Circle())
    }
}
