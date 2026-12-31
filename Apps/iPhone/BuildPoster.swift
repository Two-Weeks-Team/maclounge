import MacLoungeKit
import SwiftUI

/// Local layout preferences for the two existing labels. No extra views, hit targets or accessibility elements.
/// The enclosing sheet compares the label values in this layout pass without retaining them.
struct CachePosterLabels: PreferenceKey {
    struct LabelBounds {
        enum Field { case project, amount, controls }
        let field: Field
        let text: String
        let bounds: Anchor<CGRect>
    }

    static var defaultValue: [LabelBounds] { [] }

    static func reduce(value: inout [LabelBounds], nextValue: () -> [LabelBounds]) {
        value.append(contentsOf: nextValue())
    }
}

/// One illustrated panel per decision. The artwork never supplies a status or a value.
struct BuildPoster<Footer: View>: View {
    let project: String?
    let value: String
    let caption: String
    @ViewBuilder let footer: () -> Footer
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Label(project ?? "Original move", systemImage: "folder.fill")
                        .font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .printed(.white, radius: 18, depth: 1)
                        .accessibilityIdentifier(project == nil ? "cache-original" : "cache-project")
                        .anchorPreference(key: CachePosterLabels.self, value: .bounds) { rect in
                            project.map { name in
                                [.init(field: .project, text: name, bounds: rect)]
                            } ?? []
                        }
                    Text(value)
                        .font(type.isAccessibilitySize ? .largeTitle.weight(.black) : .system(size: 43, weight: .black, design: .rounded))
                        .minimumScaleFactor(0.72)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(project == nil ? "cache-count" : "cache-size")
                        .anchorPreference(key: CachePosterLabels.self, value: .bounds) { rect in
                            project.map { _ in
                                [.init(field: .amount, text: value, bounds: rect)]
                            } ?? []
                        }
                    Text(caption).font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 18).padding(.vertical, 18)
                .padding(.trailing, type.isAccessibilitySize ? 18 : 8)
                .zIndex(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !type.isAccessibilitySize {
                    Color.clear.frame(width: type > .large ? 110 : 143)
                        .overlay(alignment: .bottomTrailing) {
                            ZStack {
                                Circle().fill(.white.opacity(0.46)).scaleEffect(1.12)
                                LoungeImages.swiftUI("living-box-curious")?.resizable().scaledToFit()
                                Image(systemName: "sparkle").font(.title3).offset(x: -70, y: -48)
                            }
                            .frame(width: type > .large ? 122 : 161)
                            .accessibilityHidden(true)
                        }
                }
            }
            .frame(minHeight: type.isAccessibilitySize ? nil : 178)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(LoungeStyle.ink)
            .background(LinearGradient(colors: project == nil ? [LoungeStyle.leaf, LoungeStyle.lime] :
                                       [LoungeStyle.butter, Color(red: 1, green: 0.83, blue: 0.51)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .clipped()
            footer()
        }
        .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
        .printed(LoungeStyle.surface)
    }
}

struct MovePoster: View {
    let moved: Int
    let planned: Int
    let team: CacheTeamNote?
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        BuildPoster(project: nil, value: "\(moved) of \(planned)",
                    caption: "Moved to Trash") {
            if let reading = team?.reading {
                Rectangle().fill(LoungeStyle.ink).frame(height: 1.5)
                let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                                   : AnyLayout(HStackLayout(spacing: 14))
                row {
                    amount("Moved to Trash", reading.movedBytes, id: "cache-moved-bytes")
                    Divider()
                    amount("Space freed", reading.creditedBytes, id: "cache-credited-bytes")
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
            }
        }
    }

    private func amount(_ label: String, _ bytes: Int64, id: String) -> some View {
        let value = bytes == 0 ? "0 bytes" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.subheadline.weight(.medium)).foregroundStyle(LoungeStyle.muted)
            Text(value).font(.system(.title2, design: .rounded, weight: .heavy))
                .accessibilityLabel("\(label), \(value)").accessibilityIdentifier(id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BuildEvidence: View {
    let title: String
    let team: CacheTeamNote?
    let prefix: String
    @State private var expanded = false

    var body: some View {
        if let team { details(team) }
    }

    private func details(_ team: CacheTeamNote) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Button { expanded.toggle() } label: {
                HStack {
                    Label(title, systemImage: "person.2.fill").font(.headline)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.subheadline.bold())
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier(prefix + "-toggle")
            if expanded {
                ForEach(Array(team.lines { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                    .enumerated()), id: \.offset) { item in
                    Text(item.element).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(prefix)-\(item.offset)")
                    Divider()
                }
                if prefix == "cache-team" {
                    Text("The agents only gave advice. Your answer decided what moved.")
                        .foregroundStyle(LoungeStyle.muted).accessibilityIdentifier("cache-team-footer")
                }
            }
        }
    }
}
