import CoreGraphics
import Foundation

/// The whole café is measured in the same portrait points as the living room.
/// Offsets in the scene manifest are in room widths from the middle anchor.
struct CafeFloor {
    private struct Scene: Decodable {
        struct Layer: Decodable {
            let image: String
            let x, y, w, h: Double
        }
        struct Room: Decodable {
            struct Spot: Decodable { let x, y: Double }
            let spots: [Spot]
        }
        let version, anchorIndex: Int
        let room: Room
        let props: [String: Layer]
        let layers: [String: [String]]
        let canvasPoints, viewportPoints, panelEdgesPixels: [Double]
    }

    private struct Animals: Decodable {
        struct Clip: Decodable {
            let frames, durationMs, advancePixels: Double
            var seconds: Double { durationMs / 1000 }
        }
        let version: Int
        let tilePixels, feetPixels: [Int]
        let appearances: [String]
        let actions: [String: Clip]
    }

    struct Layer {
        let name: String
        let rect, clip: CGRect
    }

    struct Artwork<ID: Hashable> {
        let images: [String: CGImage]
        let strips: [ID: String]

        func tile(for id: ID, strip: String, frame: Int) -> CGImage? {
            if let image = images[strip] {
                return image.cropping(to: CGRect(x: frame * 400, y: 0, width: 400, height: 320))
            }
            // A pose can change during a touch. Until the next strip is ready,
            // keep a real tile from this same resident at the current position.
            guard let prior = strips[id] else { return nil }
            return images[prior]?.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 320))
        }
    }

    struct Pose: Equatable {
        let x, y: Double
        let action: String
        let frame: Int
        let mirrored: Bool
        var rect: CGRect { CGRect(x: x - 64, y: y - 302 * 128.0 / 400, width: 128, height: 102.4) }
        var hit: CGRect { CGRect(x: x - 52, y: y - 77, width: 104, height: 78) }
        // The highlight sits inside this member’s existing target, even in the back row.
        var highlight: CGRect { CGRect(x: x - 48, y: y - 14, width: 96, height: 14) }
        func visible(at offset: Double) -> Bool { x + 64 > offset && x - 64 < offset + 390 }

        // Keep partial artwork at the sides of the viewport, but never offer a
        // sliver as a button. Return the usable rect in scaled canvas points.
        func target(at offset: Double, scale: Double) -> CGRect? {
            let left = max(hit.minX, offset)
            let right = min(hit.maxX, offset + 390)
            let width = (right - left) * scale
            // On narrow phones half the hit area can be just under 44 pt.
            // Only extend inward while the centre and half a tile still fit.
            let canWiden = (offset...offset + 390).contains(x) && rect.width * scale / 2 >= 44
            guard hit.height * scale >= 44, width >= 44 || canWiden else { return nil }
            let origin = min(left * scale, (offset + 390) * scale - 44)
            return CGRect(x: origin, y: hit.minY * scale, width: max(44, width), height: hit.height * scale)
        }
    }

    private let scene: Scene
    private let animals: Animals
    private let walk, sit, sleep: Animals.Clip
    let canvas = CGSize(width: 1170, height: 844)
    let center = 390.0

    // Anchor the first viewport to the selected pet when returning from a
    // full-screen view. Keep the usual composition when the pet already fits.
    func entryOffset(for selection: Pose?) -> Double {
        guard let selection, !(center + 70...center + 320).contains(selection.x) else { return center }
        return min(canvas.width - 390, max(0, selection.x - 195))
    }

    init?(folder: URL?) {
        guard let folder,
              let sceneData = try? Data(contentsOf: folder.appendingPathComponent("cafe-scene.json")),
              let animalData = try? Data(contentsOf: folder.appendingPathComponent("cafe-animals.json")),
              let scene = try? JSONDecoder().decode(Scene.self, from: sceneData),
              let animals = try? JSONDecoder().decode(Animals.self, from: animalData),
              scene.version == 1, scene.canvasPoints == [1170, 844], scene.viewportPoints == [390, 844],
              scene.room.spots.indices.contains(scene.anchorIndex), scene.panelEdgesPixels == [0, 780, 1560, 2340],
              animals.version == 1, !animals.appearances.isEmpty,
              animals.tilePixels == [400, 320], animals.feetPixels == [200, 302],
              let walk = animals.actions["walk"], let sit = animals.actions["sit"], let sleep = animals.actions["sleep"],
              walk.advancePixels == 128, [walk, sit, sleep].allSatisfy({ $0.frames > 0 && $0.seconds > 0 })
        else { return nil }
        self.scene = scene
        self.animals = animals
        self.walk = walk
        self.sit = sit
        self.sleep = sleep
        guard ["day", "dusk", "night"].allSatisfy({ layers($0).count == 4 }) else { return nil }
    }

    // Pick the dominant plate of RoomWindow's two linear crossfades.
    static func light(_ altitude: Double) -> String {
        altitude < -5 ? "night" : altitude < 3.5 ? "dusk" : "day"
    }

    func layers(_ light: String) -> [Layer] {
        let spot = scene.room.spots[scene.anchorIndex]
        let edges = scene.panelEdgesPixels
        return (scene.layers[light] ?? []).enumerated().compactMap { n, key in
            guard let layer = scene.props[key] else { return nil }
            let rect = CGRect(x: ((spot.x + layer.x) * canvas.width).rounded(),
                              y: (spot.y * canvas.height + layer.y * canvas.width).rounded(),
                              width: (layer.w * canvas.width).rounded(), height: (layer.h * canvas.width).rounded())
            // Left, middle and right have overlapping source pixels. Mask only those
            // three at the shared edge. Espresso is already shaded on its counter.
            let clip = n >= 3 ? rect : CGRect(x: edges[n] / 2, y: 0,
                                              width: (edges[n + 1] - edges[n]) / 2, height: canvas.height)
            return Layer(name: layer.image, rect: rect, clip: clip)
        }
    }

    func visibleLayers(_ light: String, x: Double) -> [Layer] {
        layers(light).filter { $0.clip.maxX > x && $0.clip.minX < x + 390 }
    }

    /// A presentation choice only. No model, role, name or previous roster is stored.
    func appearance(device: String, agent: String) -> String {
        let seed = (device + "/" + agent).utf8.reduce(UInt(0)) { $0 &* 31 &+ UInt($1) }
        return animals.appearances[Int(seed % UInt(animals.appearances.count))]
    }

    // Seven independent routes, never more than four visible even at the panel seams.
    static let capacity = 7

    // Indices into the current roster only. A member outside the usual seven
    // takes the centre while selected. The other six keep their original paths.
    static func occupants(count: Int, selected: Int?) -> [Int] {
        var slots = Array(0..<min(count, capacity))
        if let selected, selected >= capacity, selected < count {
            slots[0] = selected
        }
        return slots
    }

    func pose(slot: Int, count: Int, elapsed: Double, still: Bool) -> Pose {
        let path: (start: Double, y: Double, steps: Double, delay: Double)
        switch slot {
        case 0: path = (585, 701, 2, 0.7)
        case 1: path = (462, 618, count >= 6 ? -4 : -9, 3.4)
        case 2: path = (708, 618, count >= 7 ? 4 : 9, 5.8)
        case 3: path = (320, 701, -6, 1.8)
        case 4: path = (850, 701, 6, 4.1)
        case 5: path = (74, 618, 2, 2.5)
        default: path = (1096, 618, -2, 4.9)
        }
        let duration = abs(path.steps) * walk.seconds
        let distance = path.steps * walk.advancePixels * 128 / 400
        let rest = sit.seconds * Double(slot % 2 + 2)
        let nap = sleep.seconds * Double(slot % 3 + 1)
        let t = (elapsed - path.delay).truncatingRemainder(dividingBy: 2 * duration + rest + nap)
        let x: Double, action: String, time: Double, clip: Animals.Clip
        let returning = t >= duration + nap
        if t < 0 || t >= 2 * duration + nap {
            (x, action, time, clip) = (path.start, "sit", t < 0 ? elapsed : t - 2 * duration - nap, sit)
        } else if t >= duration && !returning {
            (x, action, time, clip) = (path.start + distance, "sleep", t - duration, sleep)
        } else {
            time = returning ? t - duration - nap : t
            x = path.start + distance * (returning ? 1 - time / duration : time / duration)
            action = "walk"
            clip = walk
        }
        let frame = Int(max(0, time) * clip.frames / clip.seconds) % Int(clip.frames)
        return Pose(x: x, y: path.y, action: still ? "sit" : action, frame: still ? 0 : frame,
                    mirrored: returning != (path.steps < 0))
    }
}

extension CafeFloor {
    enum ReviewStep: CaseIterable { case request, read, reply }

    /// The detail crops the existing café, without adding a second room or a
    /// background asset. Poses use the same feet, tile width and stride as the floor.
    struct ReviewMotion {
        static let window = CGRect(x: 295, y: 162, width: 615, height: 600)
        static let width = 390.0
        let step: ReviewStep
        let duration: Double
        let frames: Int
        let stride: Double

        func poses(at tick: Int) -> (researcher: Pose, reviewer: Pose) {
            let sample = min(frames, max(0, tick))
            let progress = Double(sample) / Double(frames)
            let tile = sample % (step == .request ? frames / 2 : frames)
            let x = 65 + stride * (step == .request ? progress : 1)
            let left = Pose(x: x, y: 325, action: step == .request ? "carry" : step == .reply ? "listen" : "sit",
                            frame: step == .read ? 0 : tile, mirrored: false)
            let right = Pose(x: 282, y: 325, action: step == .read ? "listen" : "sit",
                             frame: step == .read ? tile : 0, mirrored: true)
            return (left, right)
        }
    }

    func reviewMotion(_ step: ReviewStep) -> ReviewMotion? {
        guard let carry = animals.actions["carry"], let listen = animals.actions["listen"],
              carry.frames == 16, carry.advancePixels == walk.advancePixels, carry.seconds == walk.seconds,
              listen.frames == 8, listen.seconds > 0, sit.frames == 8 else { return nil }
        return ReviewMotion(step: step, duration: step == .request ? 2 * carry.seconds : listen.seconds,
                            frames: Int(step == .request ? 2 * carry.frames : listen.frames),
                            stride: 2 * carry.advancePixels * 128 / 400)
    }
}
