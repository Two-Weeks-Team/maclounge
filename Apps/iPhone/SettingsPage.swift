import SwiftUI

extension LoungeAction {
    static var neutral: Self {
        Self(fill: LoungeStyle.surface, ink: LoungeStyle.text, line: LoungeStyle.text)
    }

    static var destructive: Self {
        Self(fill: LoungeStyle.page, ink: LoungeStyle.warning, line: LoungeStyle.warning)
    }
}

/// Use the same page for Connection Help from the room and from Settings.
/// The enclosing NavigationStack owns Done and the native back button.
struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content() }
                .lineLimit(nil)
                .frame(maxWidth: 560, alignment: .leading)
                .padding(19)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(LoungeStyle.text)
        .background(LoungeStyle.page.ignoresSafeArea())
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if !type.isAccessibilitySize {
                    Image(systemName: symbol).accessibilityHidden(true)
                }
                Text(title).accessibilityAddTraits(.isHeader)
            }
            .font(.system(.title3, design: .rounded, weight: .bold))
            .fixedSize(horizontal: false, vertical: true)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
