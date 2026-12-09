import SwiftUI

enum LoungeTheme: String, CaseIterable, Identifiable {
    case terracotta, sage

    var id: Self { self }
    var title: String { rawValue.capitalized }
    var artwork: String { "Lounge\(title)" }
}

struct LoungeScene: View {
    let theme: LoungeTheme

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pet: UUID?

    var body: some View {
        Button {
            pet = UUID()
        } label: {
            GeometryReader { room in
                Image(theme.artwork)
                    .resizable()
                    .scaledToFill()
                    .frame(width: room.size.width, height: room.size.height)
                    .scaleEffect(pet != nil && !reduceMotion ? 1.018 : 1)
                    .overlay {
                        RadialGradient(colors: [.white.opacity(pet == nil ? 0 : 0.23), .clear],
                                       center: UnitPoint(x: 0.51, y: 0.57), startRadius: 5, endRadius: 106)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: pet != nil)
                    .clipShape(.rect(cornerRadius: 13))
                    .overlay {
                        RoundedRectangle(cornerRadius: 13).strokeBorder(.black.opacity(0.24), lineWidth: 1)
                    }
            }
            .padding(3)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .fill(.linearGradient(colors: [Color(white: 0.39), Color(white: 0.81)],
                                          startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
            }
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sleeping cat")
        .accessibilityValue(pet == nil ? "\(theme.title), resting" : "\(theme.title), purring")
        .accessibilityHint("Pets the cat.")
        .accessibilityIdentifier("loungeCat")
        .task(id: pet) {
            guard let currentPet = pet else { return }
            do {
                try await Task.sleep(for: .milliseconds(925))
                if pet == currentPet { pet = nil }
            } catch {
                // A newer tap takes over the response.
            }
        }
    }
}

struct DecorateLoungeView: View {
    @Binding var theme: LoungeTheme

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(LoungeTheme.allCases) { option in
                    Button {
                        theme = option
                    } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            Image(option.artwork)
                                .resizable()
                                .scaledToFit()
                            HStack(spacing: 12) {
                                Text(option.title)
                                    .font(.headline)
                                Spacer()
                                Image(systemName: option == theme ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(option == theme ? .primary : .secondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(14)
                        }
                        .foregroundStyle(DeviceFinish.caseInk)
                        .background(Color(white: 0.96))
                        .clipShape(.rect(cornerRadius: 16))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16).strokeBorder(.black.opacity(0.14), lineWidth: 1)
                        }
                        .contentShape(.rect(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(option == theme ? .isSelected : [])
                    .accessibilityIdentifier("loungeTheme-\(option.rawValue)")
                }
            }
            .frame(maxWidth: 460)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(SatinMetal().ignoresSafeArea())
    }
}
