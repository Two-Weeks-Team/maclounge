import ImageIO
import MacLoungeKit
import SwiftUI

/// Keep the room's existing image cache free of café strips. This decoder owns
/// no images. The visible scene owns only the current plates and active clips.
private actor CafeDecoder {
    func image(_ name: String, in folder: URL) -> CGImage? {
        let still = name.hasSuffix("@0")
        let asset = still ? String(name.dropLast(2)) : name
        let url = folder.appendingPathComponent(asset + ".webp") as CFURL
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        guard still else { return image }
        // A subimage retains its entire strip. Detach one original-size tile
        // while the selected animal is stationary.
        let rect = CGRect(x: 0, y: 0, width: 400, height: 320)
        guard let tile = image.cropping(to: rect),
              let pixels = CGContext(data: nil, width: 400, height: 320, bitsPerComponent: 8, bytesPerRow: 1600,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        pixels.draw(tile, in: rect)
        return pixels.makeImage()
    }
}

private struct CafeOrigin: PreferenceKey {
    static let defaultValue = -390.0
    static func reduce(value: inout Double, nextValue: () -> Double) { value = nextValue() }
}

struct CafeScene: View {
    typealias Index = CottageEvidenceIndex
    let floor: CafeFloor
    let folder: URL
    let page: Index.Snapshot
    let visit: CafeVisit
    let failed: () -> Void
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var elapsed: Double?
    @State private var offset = 390.0
    @State private var light = Self.lighting
    @State private var images = [String: CGImage]()
    @State private var decoder = CafeDecoder()

    private struct Resident: Identifiable {
        let id: Index.AgentID
        let evidence: Index.Evidence
        let strip: String
        let pose: CafeFloor.Pose
    }

    private static var lighting: String {
        CafeFloor.light(RoomSky(date: .now).sun.altitude)
    }

    private var residents: [Resident] {
        page.agents.enumerated().compactMap { i, agent in
            guard let event = page.events.last(where: { $0.assignment.agentID == agent.id.agentID }) else { return nil }
            let pose = floor.pose(slot: i, count: page.agents.count, elapsed: elapsed ?? visit.floorTime, still: visit.selection != nil)
            let pet = floor.appearance(device: agent.id.deviceID, agent: agent.id.agentID)
            let strip = "cafe-\(pet)-\(pose.action)" + (visit.selection == nil ? "" : "@0")
            return Resident(id: agent.id, evidence: event, strip: strip, pose: pose)
        }
    }

    var body: some View {
        GeometryReader { viewport in
            let scale = viewport.size.width / 390
            let everyone = residents
            let visible = everyone.filter { $0.pose.visible(at: offset) }.sorted { $0.pose.y < $1.pose.y }
            let layers = floor.visibleLayers(light, x: offset)
            let required = Set(layers.map(\.name) + visible.map(\.strip))
            let selection = visit.selection
            let selected = everyone.first { $0.id.agentID == selection?.assignment.agentID }
            let moving = !visible.isEmpty && selected == nil && !reduceMotion
            let interval = visible.contains { $0.pose.action == "walk" } ? 33 : 120
            ScrollViewReader { scroller in
                ScrollView(.horizontal) {
                    ZStack(alignment: .topLeading) {
                        if layers.allSatisfy({ images[$0.name] != nil }) {
                            ForEach(layers, id: \.name) { layer in
                                plate(layer, scale: scale)
                            }
                            if let selected, selected.pose.visible(at: offset) {
                                let mark = selected.pose.highlight
                                Ellipse().fill(LoungeStyle.lime)
                                    .overlay(Ellipse().strokeBorder(LoungeStyle.ink, lineWidth: 1.5))
                                    .frame(width: mark.width * scale, height: mark.height * scale)
                                    .position(x: mark.midX * scale, y: mark.midY * scale)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                            ForEach(visible) { resident in
                                animal(resident, scale: scale, preview: resident.id == selected?.id ? selection : nil)
                            }
                        }
                        // Anchors for the roster exist even where no image is decoded.
                        ForEach(everyone) { resident in
                            Color.clear.frame(width: 1, height: 1)
                                .id(resident.id)
                                .position(x: resident.pose.x * scale, y: resident.pose.y * scale)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: floor.canvas.width * scale, height: floor.canvas.height * scale, alignment: .topLeading)
                    .background {
                        GeometryReader { content in
                            Color.clear.preference(key: CafeOrigin.self,
                                                   value: content.frame(in: .named("cafePan")).minX / scale)
                        }
                    }
                }
                .coordinateSpace(name: "cafePan")
                .defaultScrollAnchor(.center)
                .scrollIndicators(.hidden)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityIdentifier("cafe-pan")
                .onPreferenceChange(CafeOrigin.self) { offset = min(780, max(0, -$0)) }
                .task(id: selected?.id) {
                    guard let selected, !(offset + 70...offset + 320).contains(selected.pose.x) else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) {
                        scroller.scrollTo(selected.id, anchor: .center)
                    }
                }
            }
            .frame(height: floor.canvas.height * scale)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .clipped()
            .onDisappear {
                if visit.showing, let elapsed { visit.floorTime = elapsed }
                images.removeAll()
            }
            .task(id: required) {
                images = images.filter { required.contains($0.key) }
                var added = [String: CGImage]()
                for name in required.sorted() where images[name] == nil {
                    let image = await decoder.image(name, in: folder)
                    guard !Task.isCancelled else { return }
                    guard let image else { failed(); return }
                    added[name] = image
                }
                guard !Task.isCancelled else { return }
                images.merge(added) { _, new in new }
            }
            .task(id: moving ? interval : 0) {
                guard moving else { return }
                let began = ProcessInfo.processInfo.systemUptime
                let initial = elapsed ?? visit.floorTime
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(interval)) } catch { return }
                    elapsed = initial + ProcessInfo.processInfo.systemUptime - began
                }
            }
            .task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    light = Self.lighting
                }
            }
        }
        .background(LoungeStyle.butter)
        .ignoresSafeArea()
    }

    @ViewBuilder private func plate(_ layer: CafeFloor.Layer, scale: Double) -> some View {
        if let image = images[layer.name] {
            // Snap one shared edge in *viewport* pixels, including the fractional scroll.
            let start = edge(layer.clip.minX, scale)
            let end = edge(layer.clip.maxX, scale)
            Image(decorative: image, scale: 1).resizable()
                .frame(width: layer.rect.width * scale, height: layer.rect.height * scale)
                .offset(x: layer.rect.minX * scale - start)
                .frame(width: end - start, alignment: .leading)
                .clipped(antialiased: false)
                .offset(x: start, y: layer.rect.minY * scale)
                .allowsHitTesting(false)
        }
    }

    private func edge(_ x: Double, _ scale: Double) -> Double {
        ((x - offset) * scale * displayScale).rounded() / displayScale + offset * scale
    }

    @ViewBuilder private func animal(_ resident: Resident, scale: Double,
                                     preview: Index.Evidence?) -> some View {
        let pose = resident.pose
        let tile = CGRect(x: pose.frame * 400, y: 0, width: 400, height: 320)
        let cel = images[resident.strip]?.cropping(to: tile)
        if let cel {
            Ellipse().fill(Color(red: 57 / 255, green: 32 / 255, blue: 26 / 255).opacity(0.24))
                .frame(width: 74 * scale, height: 9 * scale)
                .blur(radius: 3 * scale)
                .position(x: pose.x * scale, y: (pose.y - 3.54) * scale)
                .allowsHitTesting(false)
            Image(decorative: cel, scale: 1).resizable()
                .frame(width: pose.rect.width * scale, height: pose.rect.height * scale)
                .scaleEffect(x: pose.mirrored ? -1 : 1)
                .position(x: pose.rect.midX * scale, y: pose.rect.midY * scale)
                .allowsHitTesting(false)
        }
        // A selected pet and the name below open the same event. The floor
        // highlight never adds a second tap area over another member.
        if cel != nil || preview != nil {
            Button {
                if let preview { visit.openPreview(preview) }
                else { visit.select(resident.evidence, detail: false) }
            } label: {
                Color.clear.frame(width: max(44, pose.hit.width * scale), height: max(44, pose.hit.height * scale))
                    .contentShape(Rectangle())
            }
            .position(x: pose.hit.midX * scale, y: pose.hit.midY * scale)
            .accessibilityLabel(preview == nil ? "Team member \(resident.id.agentID)" : "Show evidence for \(resident.id.agentID)")
            .accessibilityIdentifier(preview == nil ? "cafe-animal-\(resident.id.agentID)" : "cafe-marker")
        }
    }
}
