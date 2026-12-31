#if os(macOS)
import SwiftUI

/// The background the Lounge panel's cards share: approval requests, proposals, receipts and suggestions.
///
/// By default it is the quaternary fill. Increase Contrast makes that fill much lighter (#343434 becomes #626262 on a
/// dark window), which brings the text on it below 4.5:1. With Increase Contrast on, the card takes the secondary
/// background instead, so its text is at least as far from its background as by default, and a separator outline
/// keeps the card's edge visible.
public struct LoungeCardBackground: ViewModifier {
  @Environment(\.colorSchemeContrast) private var contrast
  private let fixed: ColorSchemeContrast?

  public init() { fixed = nil }
  /// For tests: a process cannot switch Increase Contrast once AppKit has read it.
  init(contrast: ColorSchemeContrast) { fixed = contrast }

  public func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 12)
    if (fixed ?? contrast) == .increased {
      content.background(.background.secondary, in: shape).overlay(shape.strokeBorder(.separator))
    } else {
      content.background(.quaternary, in: shape)
    }
  }
}

extension View {
  /// The shared Lounge card background (LoungeCardBackground).
  public func loungeCardBackground() -> some View { modifier(LoungeCardBackground()) }
}
#endif
