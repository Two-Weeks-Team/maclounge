import SwiftUI

struct ControlWheel: View {
    let selectedTitle: String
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
            .accessibilityLabel("Run \(selectedTitle)")
            .accessibilityValue(running ? "Busy" : (canRun ? "Ready" : "Unavailable"))
            .accessibilityIdentifier("runAction")
        }
        .frame(width: size, height: size)
    }

    private var outerRim: some View {
        Circle()
            .fill(LinearGradient(colors: [.black.opacity(0.82), Color(white: 0.19)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Circle().strokeBorder(DeviceFinish.edgeLight, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.52), radius: 3, y: 3)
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
                DialMarkings().stroke(.white.opacity(0.30), lineWidth: 1)
                    .padding(13)
                    .allowsHitTesting(false)
            }
            .padding(5)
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

private struct DialMarkings: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var marks = Path()
        for angle in [-112.0, -101.0, -90.0, -79.0, -68.0, 68.0, 79.0, 90.0, 101.0, 112.0] {
            let radians = angle * .pi / 180
            let depth = abs(angle) == 90 ? 5.0 : 2.5
            let outer = CGPoint(x: center.x + radius * cos(radians), y: center.y + radius * sin(radians))
            let inner = CGPoint(x: center.x + (radius - depth) * cos(radians),
                                y: center.y + (radius - depth) * sin(radians))
            marks.move(to: inner)
            marks.addLine(to: outer)
        }
        return marks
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
            .foregroundStyle(ready ? Color(white: 0.11) : (running ? DeviceFinish.warning : Color(white: 0.53)))
            .background {
                Circle()
                    .fill(LinearGradient(colors: ready
                        ? [Color(white: pressed ? 0.55 : 0.83), Color(white: pressed ? 0.39 : 0.62)]
                        : [Color(white: 0.24), Color(white: 0.14)],
                        startPoint: pressed ? .bottomTrailing : .topLeading,
                        endPoint: pressed ? .topLeading : .bottomTrailing))
                    .overlay {
                        Circle().strokeBorder(pressed ? .black.opacity(0.70) : .white.opacity(0.24), lineWidth: pressed ? 2 : 1)
                    }
                    .shadow(color: .black.opacity(pressed ? 0.22 : 0.55), radius: pressed ? 0 : 2, y: pressed ? 0 : 2)
            }
            .padding(4)
            .background(.black.opacity(0.62), in: Circle())
            .overlay {
                Circle().strokeBorder(DeviceFinish.edgeLight, lineWidth: 1)
            }
            .contentShape(Circle())
    }
}
