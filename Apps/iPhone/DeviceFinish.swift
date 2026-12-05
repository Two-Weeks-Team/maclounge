import MacLoungeKit
import SwiftUI

enum DeviceFinish {
    static let caseInk = Color(red: 0.13, green: 0.15, blue: 0.16)
    static let caseWarning = Color(red: 0.40, green: 0.22, blue: 0.08)
    static let screenInk = Color(red: 0.72, green: 0.79, blue: 0.75)
    static let signal = Color(red: 0.61, green: 0.86, blue: 0.69)
    static let warning = Color(red: 0.98, green: 0.72, blue: 0.39)

    static let edgeLight = LinearGradient(colors: [
        .white.opacity(0.79), .white.opacity(0.18), .black.opacity(0.25),
    ], startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct SatinMetal: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: Color(red: 0.84, green: 0.85, blue: 0.85), location: 0),
            .init(color: Color(red: 0.93, green: 0.93, blue: 0.91), location: 0.37),
            .init(color: Color(red: 0.82, green: 0.83, blue: 0.82), location: 0.71),
            .init(color: Color(red: 0.76, green: 0.78, blue: 0.79), location: 1),
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
        .overlay {
            Canvas { context, size in
                var grain = Path()
                for row in stride(from: 1.0, to: Double(size.height), by: 2.5) {
                    let y = CGFloat(row)
                    grain.move(to: CGPoint(x: 0, y: y))
                    grain.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grain, with: .color(.white.opacity(0.27)), lineWidth: 0.35)
            }
        }
        .overlay(alignment: .leading) {
            LinearGradient(colors: [.white.opacity(0.63), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: 2)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

extension MemoryPressure {
    var displayColor: Color {
        switch self {
        case .normal: DeviceFinish.signal
        case .warning: DeviceFinish.warning
        case .critical: Color(red: 1.0, green: 0.50, blue: 0.48)
        }
    }
}

extension View {
    func lcdPanel() -> some View {
        self
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 13)
                    .fill(LinearGradient(colors: [
                        Color(red: 0.075, green: 0.12, blue: 0.115),
                        Color(red: 0.04, green: 0.065, blue: 0.065)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [.black.opacity(0.55), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 13)
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 13, topTrailingRadius: 13))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.13), lineWidth: 1)
                    }
            }
            .padding(3)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .fill(LinearGradient(colors: [Color(white: 0.23), Color(white: 0.43), Color(white: 0.66)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16).strokeBorder(.black.opacity(0.25), lineWidth: 0.7)
                    }
                    .shadow(color: .white.opacity(0.74), radius: 0.3, y: 1)
            }
            .foregroundStyle(.white)
    }
}

struct FavoriteKeyStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? Color(white: 0.96) : DeviceFinish.caseInk)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(LinearGradient(colors: selected
                        ? [Color(white: configuration.isPressed ? 0.19 : 0.29), Color(white: 0.22)]
                        : [Color(white: configuration.isPressed ? 0.76 : 0.95), Color(white: 0.77)],
                        startPoint: .top, endPoint: .bottom))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(selected ? .black.opacity(0.36) : .black.opacity(0.21), lineWidth: 0.7)
                    }
                    .shadow(color: .black.opacity(configuration.isPressed ? 0 : 0.15), radius: 0.7, y: 1)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}
