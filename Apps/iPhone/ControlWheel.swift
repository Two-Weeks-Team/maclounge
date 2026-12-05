import SwiftUI

struct ControlWheel: View {
    let tint: Color
    let canRun: Bool
    let select: (Int) -> Void
    let run: () -> Void
    @State private var dragAngle: Double?
    @State private var distance: Double = 0
    private let size: CGFloat = 156

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.16, green: 0.20, blue: 0.19))
                .overlay(Circle().strokeBorder(.white.opacity(0.12)))
                .gesture(DragGesture(minimumDistance: 6)
                    .onChanged { drag in rotate(at: drag.location) }
                    .onEnded { _ in
                        dragAngle = nil
                        distance = 0
                    })
                .accessibilityHidden(true)
            HStack {
                navigationButton("chevron.left", label: "이전 즐겨찾기", step: -1)
                Spacer()
                navigationButton("chevron.right", label: "다음 즐겨찾기", step: 1)
            }
            Button(action: run) {
                Image(systemName: "play.fill")
                    .font(.headline)
                    .foregroundStyle(canRun ? .black : .secondary)
                    .frame(width: 56, height: 56)
                    .background(canRun ? tint : Color.gray.opacity(0.25), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canRun)
            .accessibilityLabel("선택한 동작 실행")
            .accessibilityIdentifier("runAction")
        }
        .frame(width: size, height: size)
    }

    private func navigationButton(_ icon: String, label: String, step: Int) -> some View {
        Button { select(step) } label: {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
