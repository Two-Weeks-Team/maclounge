import SwiftUI

/// The illustrations keep their printed colours. Surfaces carrying live readings follow the device.
enum LoungeStyle {
    static let ink = Color(red: 0.114, green: 0.098, blue: 0.09)
    static let paper = Color(red: 0.984, green: 0.973, blue: 0.941)
    static let lime = Color(red: 0.835, green: 0.98, blue: 0.447)
    static let butter = Color(red: 0.996, green: 0.945, blue: 0.808)
    static let leaf = Color(red: 0.925, green: 0.976, blue: 0.808)
    static let sky = Color(red: 0.855, green: 0.918, blue: 1)
    static let brick = Color(red: 0.643, green: 0.18, blue: 0.13)
    static let page = paired(paper, ink)
    static let text = paired(ink, paper)
    static let surface = paired(.white, Color(red: 0.20, green: 0.18, blue: 0.165))
    static let muted = paired(Color(white: 0.34), Color(white: 0.81))
    static let warning = paired(brick, Color(red: 1, green: 0.72, blue: 0.63))

    private static func paired(_ light: Color, _ dark: Color) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
    }
}

extension View {
    func printed(_ fill: Color, radius: CGFloat = 23, depth: CGFloat = 3, line: Color = LoungeStyle.ink) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background { shape.fill(line).offset(y: depth); shape.fill(fill) }
            .backgroundStyle(fill)
            .overlay { shape.strokeBorder(line, lineWidth: 1.7).allowsHitTesting(false) }
    }

    func paperCard() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .printed(LoungeStyle.surface, radius: 19, depth: 2, line: LoungeStyle.text)
    }
}

struct LoungeAction: ButtonStyle {
    var fill = LoungeStyle.lime
    var ink = LoungeStyle.ink
    var line = LoungeStyle.ink
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(ink)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 54)
            .printed(fill, radius: 17, depth: configuration.isPressed ? 0 : 3, line: line)
            .contentShape(Rectangle())
            .offset(y: configuration.isPressed ? 3 : 0)
            .opacity(enabled ? 1 : 0.58)
    }
}

/// Depress the printed surface without moving the button's hit area.
struct LoungePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .offset(y: configuration.isPressed ? 2 : 0)
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}
