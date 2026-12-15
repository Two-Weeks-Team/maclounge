import Foundation
import MacLoungeKit
import SwiftUI
#if canImport(UIKit)
import UIKit
typealias LoungePlatformImage = UIImage
#else
import AppKit
typealias LoungePlatformImage = NSImage
#endif

/// The rendered room, props and cat frames, and where each sits. Both apps read the same manifest and images, so the
/// Mac preview and the iPhone room place everything at the same spots.
struct LoungeArt: Decodable {
    struct Point: Decodable, Equatable {
        let x: Double
        let y: Double
    }

    struct Room: Decodable {
        let width: Double
        let height: Double
        /// Each spot's anchor, as fractions of the room's width and height.
        let spots: [Point]
        /// How far in front of the spots the cat walks, in room widths.
        let walkLine: Double
        /// How far from a spot the cat is out of the room, in room widths.
        let exit: Double
    }

    /// A rectangle placed relative to a spot's anchor, in room widths.
    struct Layer: Decodable, Equatable {
        let image: String?
        let x: Double
        let y: Double
        let w: Double
        let h: Double
    }

    struct Action: Decodable {
        let frames: Int
        let cyclic: Bool
        let inBox: Bool
        /// Where the cat stands at the first and last frame, relative to the spot, in room widths.
        let start: [Double]
        let end: [Double]
        /// Frames where a paw touches the yarn ball.
        let contacts: [Int]?
        /// Where the cat stands on each frame, relative to the middle spot, in room widths.
        let ground: [[Double]]?
    }

    struct Walk: Decodable {
        /// Room widths per second.
        let speed: Double
    }

    let fps: Double
    let room: Room
    let walk: Walk
    let props: [String: Layer]
    let actions: [String: Action]

    var aspectRatio: Double { room.width / room.height }

    static let shared: LoungeArt? = {
        guard let url = folder?.appendingPathComponent("lounge-art.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LoungeArt.self, from: data)
    }()

    static let folder = Bundle.main.url(forResource: "LoungeArt", withExtension: nil)

    func prop(_ item: LoungeItem) -> Layer? { props[item.artName] }

    func spot(_ spot: LoungeSpot) -> Point { room.spots[spot.rawValue] }

    /// The frame's rectangle in a room drawn \`size.width\` wide, with its anchor \`dx\` room widths right of the spot.
    func rect(_ layer: Layer, at spot: LoungeSpot, dx: Double = 0, in size: CGSize) -> CGRect {
        let anchor = self.spot(spot)
        let width = size.width
        return CGRect(x: (anchor.x + dx + layer.x) * width, y: anchor.y * size.height + layer.y * width,
                      width: layer.w * width, height: layer.h * width)
    }

    /// Ground is measured in room widths from the anchor, even on the vertical axis.
    func cat(_ frame: CatFrame, in size: CGSize) -> (picture: LoungeLayerImage, feet: CGPoint) {
        let action = actions[frame.clip]
        let drawing = frame.drawing(on: action?.ground ?? [])
        let start = action?.start
        let dx = drawing?.dx ?? start?.first ?? 0
        let dy = drawing?.dy ?? start?.dropFirst().first ?? room.walkLine
        let feet = CGPoint(x: (frame.x + dx) * size.width, y: room.spots[1].y * size.height + dy * size.width)
        let cel = drawing?.cel ?? frame.companion
        let width = cel.width * size.width
        let rect = CGRect(x: feet.x - width / 2, y: feet.y - cel.baseline * size.width,
                          width: width, height: cel.height * size.width)
        return (LoungeLayerImage(name: cel.name, rect: rect, mirrored: cel.mirrored), feet)
    }

    func restingCat(in layout: LoungeLayout, size: CGSize) -> LoungeLayerImage {
        cat(CatFrame(clip: "rest", frame: 0, x: spot(layout.spot(of: .cushion)).x), in: size).picture
    }
}

extension LoungeItem {
    var artName: String {
        switch self {
        case .cushion: "cushion"
        case .box: "box"
        case .toy: "yarn"
        }
    }
}

/// Decoded art, read only when drawn. Every frame is decoded once into memory and counted by its pixels, and the
/// cache stays under a fixed number of bytes: the room, the props and the frames of the current action fit, and
/// frames not drawn for a while are dropped and read again when needed.
enum LoungeImages {
    /// Allow room for both themes, props and the current companion drawings.
    #if canImport(UIKit)
    // During twilight, two 3× room layers share the cache with the current and next cat strips.
    static let byteLimit = 40 * 1024 * 1024
    #else
    static let byteLimit = 24 * 1024 * 1024
    #endif

    private static let cache: NSCache<NSString, LoungePlatformImage> = {
        let cache = NSCache<NSString, LoungePlatformImage>()
        cache.totalCostLimit = byteLimit
        return cache
    }()

    static func image(_ name: String) -> LoungePlatformImage? {
        if let image = cache.object(forKey: name as NSString) { return image }
        if let split = name.lastIndex(of: "@"), let index = Int(name[name.index(after: split)...]),
           let strip = image(String(name[..<split])) {
            #if canImport(UIKit)
            let source = strip.cgImage
            #else
            let source = strip.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #endif
            let rect = CGRect(x: index * 400, y: 0, width: 400, height: 320)
            guard let tile = source?.cropping(to: rect) else { return nil }
            #if canImport(UIKit)
            return UIImage(cgImage: tile)
            #else
            return NSImage(cgImage: tile, size: rect.size)
            #endif
        }
        let ext = name.hasPrefix("room-") ? "jpg" : "webp"
        guard let url = Bundle.main.url(forResource: name, withExtension: ext)
                ?? LoungeArt.folder?.appendingPathComponent("\(name).\(ext)"),
              let loaded = LoungePlatformImage(contentsOfFile: url.path) else { return nil }
        #if canImport(UIKit)
        // Decoded now, so drawing a frame never decodes it again and its cost is what it holds.
        let image = loaded.preparingForDisplay() ?? loaded
        let pixels = Int(image.size.width * image.scale * image.size.height * image.scale)
        #else
        let image = loaded
        let pixels = image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        #endif
        cache.setObject(image, forKey: name as NSString, cost: pixels * 4)
        return image
    }

    static func swiftUI(_ name: String) -> Image? {
        guard let image = image(name) else { return nil }
        #if canImport(UIKit)
        return Image(uiImage: image)
        #else
        return Image(nsImage: image)
        #endif
    }
}

/// One picture placed at its rectangle in the room.
struct LoungeLayerImage: View {
    let name: String
    let rect: CGRect
    var mirrored = false

    var body: some View {
        if let image = LoungeImages.swiftUI(name) {
            image
                .resizable()
                .interpolation(.high)
                .frame(width: rect.width, height: rect.height)
                .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                .position(x: rect.midX, y: rect.midY)
                .accessibilityHidden(true)
        }
    }
}

/// The room with its wall and floor in the layout's theme and each prop on its spot. Whatever the caller draws in
/// \`cat\` sits in front of the props; \`front\` is drawn last, for the box's front over a cat inside it.
struct LoungeRoomLayers<Cat: View>: View {
    let art: LoungeArt
    let layout: LoungeLayout
    var showsBoxFront = false
    /// Props drawn from these offsets instead of their spot, in room widths, such as a wiggling yarn ball.
    var nudges: [LoungeItem: CGSize] = [:]
    @ViewBuilder var cat: (CGSize) -> Cat

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                LoungeLayerImage(name: "room-sunlit-\(layout.theme.rawValue)", rect: CGRect(origin: .zero, size: size))
                ForEach(LoungeSpot.allCases) { spot in
                    let item = layout.item(at: spot)
                    if let layer = art.prop(item), let image = layer.image {
                        let nudge = nudges[item] ?? .zero
                        LoungeLayerImage(name: image, rect: art.rect(layer, at: spot, dx: nudge.width, in: size)
                            .offsetBy(dx: 0, dy: nudge.height * size.width))
                            .shadow(color: .black.opacity(0.17), radius: size.width * 0.009,
                                    x: size.width * 0.004, y: size.width * 0.008)
                    }
                }
                cat(size)
                if showsBoxFront, let front = art.props["boxFront"], let image = front.image {
                    LoungeLayerImage(name: image, rect: art.rect(front, at: layout.spot(of: .box), in: size))
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .aspectRatio(art.aspectRatio, contentMode: .fit)
    }
}

extension LoungeRoomLayers where Cat == EmptyView {
    init(art: LoungeArt, layout: LoungeLayout) {
        self.init(art: art, layout: layout, cat: { _ in EmptyView() })
    }
}
