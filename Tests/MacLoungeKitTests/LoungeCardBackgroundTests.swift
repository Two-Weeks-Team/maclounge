#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import MacLoungeKit

/// The Lounge card background drawn offscreen (no window is shown). A test process cannot switch Increase Contrast
/// once AppKit has read it, so the increased look is chosen directly; the real Increase Contrast colours are checked
/// on the QA build.
@MainActor
final class LoungeCardBackgroundTests: XCTestCase {
  private func card(_ contrast: ColorSchemeContrast?) -> some View {
    let lines = VStack(alignment: .leading, spacing: 10) {
      Text(verbatim: "Still open: MMMMMMMM").font(.headline)
      Text(verbatim: "Suggestion only.").font(.caption).foregroundStyle(.secondary)
    }.padding(14).frame(width: 260, alignment: .leading)
    return Group {
      if let contrast { lines.modifier(LoungeCardBackground(contrast: contrast)) } else {
        lines.background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
      }
    }.padding(20).background(Color(nsColor: .windowBackgroundColor))
  }

  private func render(_ view: some View, _ appearance: NSAppearance.Name) -> NSBitmapImageRep {
    let host = NSHostingView(rootView: view)
    host.appearance = NSAppearance(named: appearance)
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep
  }

  private func luminance(_ c: NSColor) -> Double {
    let s = c.usingColorSpace(.sRGB)!
    func lin(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * lin(s.redComponent) + 0.7152 * lin(s.greenComponent) + 0.0722 * lin(s.blueComponent)
  }

  private func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

  /// The most distant colour from the card fill within a band of rows, in points from the top of the card's text.
  private func textContrast(_ rep: NSBitmapImageRep, rows: ClosedRange<CGFloat>) -> Double {
    let scale = CGFloat(rep.pixelsWide) / rep.size.width
    let fill = luminance(rep.colorAt(x: Int(26 * scale), y: Int(26 * scale))!)
    var best = 1.0
    for y in stride(from: (34 + rows.lowerBound) * scale, to: (34 + rows.upperBound) * scale, by: 1) {
      for x in stride(from: 34 * scale, to: 200 * scale, by: 1) {
        best = max(best, ratio(luminance(rep.colorAt(x: Int(x), y: Int(y))!), fill))
      }
    }
    return best
  }

  func testTheDefaultCardLooksAsItDidBefore() {
    for appearance in [NSAppearance.Name.darkAqua, .aqua] {
      let shared = render(card(.standard), appearance), before = render(card(nil), appearance)
      XCTAssertEqual(shared.tiffRepresentation, before.tiffRepresentation, appearance.rawValue)
    }
  }

  func testIncreasedContrastNeverBringsTheTextCloserToTheCard() {
    for appearance in [NSAppearance.Name.darkAqua, .aqua] {
      let standard = render(card(.standard), appearance), increased = render(card(.increased), appearance)
      let scale = CGFloat(standard.pixelsWide) / standard.size.width
      let fillStandard = luminance(standard.colorAt(x: Int(26 * scale), y: Int(26 * scale))!)
      let fillIncreased = luminance(increased.colorAt(x: Int(26 * scale), y: Int(26 * scale))!)
      // Text is light on a dark window and dark on a light one: the increased card must not move towards it.
      if appearance == .darkAqua { XCTAssertLessThanOrEqual(fillIncreased, fillStandard) } else {
        XCTAssertGreaterThanOrEqual(fillIncreased, fillStandard)
      }
      for (name, rows) in [("title", CGFloat(0)...16), ("caption", 26...40)] {
        XCTAssertGreaterThanOrEqual(
          textContrast(increased, rows: rows), textContrast(standard, rows: rows), "\(appearance.rawValue) \(name)")
      }
      // The outline keeps the card's edge visible against the window.
      let edge = luminance(increased.colorAt(x: Int(20.5 * scale), y: Int(60 * scale))!)
      XCTAssertNotEqual(edge, fillIncreased, accuracy: 0.001, appearance.rawValue)
    }
  }

  func testTheCardNoteIsReadableInEveryAppearanceAndContrast() {
    for appearance in [NSAppearance.Name.darkAqua, .aqua] {
      for contrast in [ColorSchemeContrast.standard, .increased] {
        let note = VStack(alignment: .leading) { LoungeCardNote("Suggestion only. MMMMMMMM") }
          .padding(14).frame(width: 260, alignment: .leading).modifier(LoungeCardBackground(contrast: contrast))
          .padding(20).background(Color(nsColor: .windowBackgroundColor))
        let ratio = textContrast(render(note, appearance), rows: 0...14)
        XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(appearance.rawValue) \(contrast)")
      }
    }
  }
}
#endif
