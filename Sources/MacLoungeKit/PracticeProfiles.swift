#if os(iOS)
import ImageIO
import SwiftUI

/// Just the two examples in PracticeSession. Their pictures never select a live agent or grant a role.
enum PracticeSample: String {
  case alex = "Alex"
  case blair = "Blair"

  var profile: String { self == .alex ? "Profile A" : "Profile B" }
  var role: String { self == .alex ? "Reviewer" : "Observer" }
  var label: String { "\(rawValue) · \(profile) · \(role)" }
  var strip: String { self == .alex ? "cafe-shiba-sit" : "cafe-charcoal-sit" }

  // LoungeImages is in the app target. Use the same folder and tile 0 here in the kit.
  func firstFrame(in bundle: Bundle?) -> CGImage? {
    guard let url = bundle?.url(forResource: strip, withExtension: "webp", subdirectory: "LoungeArt")
            ?? bundle?.url(forResource: strip, withExtension: "webp"),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil),
          sheet.width == 8 * 400, sheet.height == 320 else { return nil }
    return sheet.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 320))
  }
}

private struct PracticePortrait: View {
  let sample: PracticeSample
  private static let alex = PracticeSample.alex.firstFrame(in: .main)
  private static let blair = PracticeSample.blair.firstFrame(in: .main)

  var body: some View {
    Color.clear
      .aspectRatio(5 / 4, contentMode: .fit)
      .overlay {
        if let tile = sample == .alex ? Self.alex : Self.blair {
          Image(decorative: tile, scale: 1)
            .resizable().scaledToFit()
            .scaleEffect(x: sample == .alex ? 1 : -1, y: 1)
        } else {
          Image(systemName: "person.crop.circle").resizable().scaledToFit()
            .foregroundStyle(PracticeInk.ink).padding(10)
        }
      }
      .accessibilityHidden(true)
  }
}

struct PracticePanel<Copy: View>: View {
  let sample: PracticeSample?
  let symbol: String
  @ViewBuilder var copy: () -> Copy
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(spacing: 0) {
        // Reserve a separate row so even the largest badge never covers a face.
        HStack(alignment: .top) {
          Label(sample?.profile ?? "Offline practice", systemImage: symbol)
            .font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(PracticeInk.lime, in: RoundedRectangle(cornerRadius: 17))
            .accessibilityHidden(sample != nil)
          Spacer(minLength: 8)
          if !typeSize.isAccessibilitySize {
            Image(systemName: "sparkles").font(.title2).accessibilityHidden(true)
          }
        }
        .padding([.horizontal, .top], 12)
        HStack(spacing: 0) {
          if let sample {
            portrait(sample)
          } else {
            portrait(.alex)
            portrait(.blair)
          }
        }
        .frame(maxWidth: sample == nil ? 332 : 156)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) {
          Ellipse().fill(PracticeInk.ink.opacity(0.065)).frame(height: 52).offset(y: 29)
        }
        .clipped()
      }
      .background(sample == .blair ? PracticeInk.lilac : PracticeInk.butter)
      VStack(alignment: .leading, spacing: 8) {
        if sample == nil { introductions }
        copy()
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16)
    }
    .foregroundStyle(PracticeInk.ink)
    .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
    .practicePrint(.white, line: PracticeInk.title)
  }

  private func portrait(_ sample: PracticeSample) -> some View {
    PracticePortrait(sample: sample)
      .background(alignment: .bottom) {
        Ellipse().fill(PracticeInk.ink.opacity(0.15)).frame(height: 12)
          .padding(.horizontal, 18).blur(radius: 4)
      }
  }

  @ViewBuilder private var introductions: some View {
    if typeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: 6) {
        Text("Alex · Reviewer")
        Text("Blair · Observer")
      }
      .font(.headline)
    } else {
      HStack(spacing: 8) {
        introduction(.alex)
        introduction(.blair)
      }
    }
  }

  private func introduction(_ sample: PracticeSample) -> some View {
    VStack(spacing: 2) {
      Text(sample.rawValue).font(.system(.title3, design: .rounded, weight: .bold))
      Text(sample.role).font(.subheadline)
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .combine)
  }
}

/// The whole row is one named button, including the avatar and the role.
struct PracticeProfileRow: View {
  let sample: PracticeSample
  let select: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    Button(action: select) {
      row
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
        .padding(12).frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
        .background(PracticeInk.surface, in: RoundedRectangle(cornerRadius: 19))
        .overlay {
          RoundedRectangle(cornerRadius: 19).strokeBorder(PracticeInk.title.opacity(0.55), lineWidth: 1.5)
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(sample.label))
  }

  @ViewBuilder private var row: some View {
    if typeSize.isAccessibilitySize {
      stacked
    } else {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          avatar
          VStack(alignment: .leading, spacing: 3) {
            name
            subtitle
          }
          .fixedSize()
          Spacer(minLength: 0)
          chevron
        }
        stacked
      }
    }
  }

  private var stacked: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        avatar
        name
        Spacer(minLength: 0)
        chevron
      }
      subtitle
    }
  }

  private var avatar: some View {
    Circle().fill(sample == .alex ? PracticeInk.butter : PracticeInk.lilac)
      .frame(width: 58, height: 58)
      .overlay { PracticePortrait(sample: sample).frame(width: 85, height: 68).offset(y: 7) }
      .clipShape(Circle()).accessibilityHidden(true)
  }

  private var name: some View {
    Text(sample.rawValue).font(.system(.title3, design: .rounded, weight: .bold))
      .foregroundStyle(PracticeInk.title)
  }

  private var subtitle: some View {
    Text("\(sample.profile) · \(sample.role)").font(.subheadline).foregroundStyle(PracticeInk.muted)
  }

  private var chevron: some View {
    Image(systemName: "chevron.right").font(.system(size: 17, weight: .semibold))
      .foregroundStyle(PracticeInk.title).accessibilityHidden(true)
  }
}

struct PracticeSchedule: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          title.fixedSize()
          Spacer(minLength: 0)
          version.fixedSize()
        }
        VStack(alignment: .leading, spacing: 6) {
          title
          version
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Schedule change · Version 2")
      .accessibilityAddTraits(.isStaticText)

      VStack(alignment: .leading, spacing: 4) {
        Text("Proposed deadline · 2026").font(.subheadline)
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            Text("Dec 22")
            newDate
          }
          .fixedSize()
          VStack(alignment: .leading, spacing: 6) {
            Text("Dec 22")
            newDate
          }
        }
        .font(.system(.title, design: .rounded, weight: .bold))
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Proposed deadline · Dec 22 to Dec 27, 2026")
      .accessibilityAddTraits(.isStaticText)
    }
  }

  private var title: some View {
    Label("Schedule change", systemImage: "calendar").font(.headline)
  }

  private var version: some View {
    Text("Version 2").font(.subheadline.weight(.semibold))
      .padding(.horizontal, 10).padding(.vertical, 4)
      .background(.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
  }

  // A tight row wraps before the arrow, never between the arrow and its date.
  private var newDate: some View {
    HStack(spacing: 8) {
      Image(systemName: "arrow.right").font(.system(size: 20, weight: .medium))
        .frame(width: 26).accessibilityHidden(true)
      Text("Dec 27").fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(PracticeInk.paper, in: RoundedRectangle(cornerRadius: 9))
    }
  }
}
#endif
