import MacLoungeKit
import SwiftUI

enum DeviceFinish {
    static let backdrop = Color(red: 0.09, green: 0.10, blue: 0.10)
    static let caseInk = Color(red: 0.94, green: 0.92, blue: 0.85)
    static let screenInk = Color(red: 0.72, green: 0.79, blue: 0.75)
    static let signal = Color(red: 0.61, green: 0.86, blue: 0.69)
    static let warning = Color(red: 0.98, green: 0.72, blue: 0.39)

    static let caseSurface = LinearGradient(colors: [
        Color(red: 0.34, green: 0.34, blue: 0.31),
        Color(red: 0.23, green: 0.24, blue: 0.22),
        Color(red: 0.16, green: 0.17, blue: 0.16),
    ], startPoint: .topLeading, endPoint: .bottomTrailing)

    static let edgeLight = LinearGradient(colors: [
        .white.opacity(0.32), .white.opacity(0.06), .black.opacity(0.65),
    ], startPoint: .topLeading, endPoint: .bottomTrailing)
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
                RoundedRectangle(cornerRadius: 15)
                    .fill(LinearGradient(colors: [
                        Color(red: 0.09, green: 0.14, blue: 0.13),
                        Color(red: 0.05, green: 0.08, blue: 0.08)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [.black.opacity(0.55), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 13)
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 15, topTrailingRadius: 15))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.14), lineWidth: 1)
                    }
            }
            .padding(6)
            .background {
                RoundedRectangle(cornerRadius: 21)
                    .fill(LinearGradient(colors: [.black.opacity(0.88), .black.opacity(0.47)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay {
                        RoundedRectangle(cornerRadius: 21)
                            .strokeBorder(DeviceFinish.edgeLight, lineWidth: 1)
                    }
            }
            .foregroundStyle(.white)
    }
}

struct FavoriteKeyStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? .black : DeviceFinish.caseInk)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(LinearGradient(colors: selected
                        ? [DeviceFinish.caseInk.opacity(configuration.isPressed ? 0.63 : 0.95),
                           DeviceFinish.caseInk.opacity(0.68)]
                        : [Color(white: configuration.isPressed ? 0.18 : 0.32), Color(white: 0.17)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(DeviceFinish.edgeLight, lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(configuration.isPressed ? 0.11 : 0.55),
                            radius: configuration.isPressed ? 1 : 2, y: configuration.isPressed ? 0 : 2)
            }
            .contentShape(RoundedRectangle(cornerRadius: 9))
    }
}
