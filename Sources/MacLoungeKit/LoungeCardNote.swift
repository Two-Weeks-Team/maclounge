#if os(macOS)
import SwiftUI

/// A short note under a Lounge card's lines, such as "Suggestion only.". Caption size in the primary label colour: the
/// secondary colour on the quaternary card fill is 3.8:1 in the light appearance, below the 4.5:1 that text needs.
public struct LoungeCardNote: View {
  private let text: LocalizedStringKey
  public init(_ text: LocalizedStringKey) { self.text = text }
  public var body: some View { Text(text).font(.caption).foregroundStyle(.primary) }
}
#endif
