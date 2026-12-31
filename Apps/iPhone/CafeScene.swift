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
    @State private var measuredOffset: Double?
    @State private var light = Self.lighting
    @State private var artwork = CafeFloor.Artwork<Index.AgentID>(images: [:], strips: [:])
    @State private var decoder = CafeDecoder()

    struct OnScreenCount: PreferenceKey {
        static let defaultValue = 0
        static func reduce(value: inout Int, nextValue: () -> Int) { value += nextValue() }
    }

    private struct Assets: Equatable {
        let plates: Set<String>
        let strips: [Index.AgentID: String]
    }

    private struct Resident: Identifiable, Equatable {
        let id: Index.AgentID
        let evidence: Index.Evidence
        let strip: String
        let pose: CafeFloor.Pose
    }

    private static var lighting: String {
        CafeFloor.light(RoomSky(date: .now).sun.altitude)
    }

    private var residents: [Resident] {
        let focus = visit.selection.flatMap { event in
            page.agents.firstIndex { $0.id.agentID == event.assignment.agentID }
        }
        let occupants = CafeFloor.occupants(count: page.agents.count, selected: focus)
        return occupants.enumerated().compactMap { slot, index in
            let agent = page.agents[index]
            guard let event = page.events.last(where: { $0.assignment.agentID == agent.id.agentID }) else { return nil }
            let pose = floor.pose(slot: slot, count: occupants.count, elapsed: elapsed ?? visit.floorTime, still: visit.selection != nil)
            let pet = floor.appearance(device: agent.id.deviceID, agent: agent.id.agentID)
            let strip = "cafe-\(pet)-\(pose.action)" + (visit.selection == nil ? "" : "@0")
            return Resident(id: agent.id, evidence: event, strip: strip, pose: pose)
        }
    }

    var body: some View {
        GeometryReader { viewport in
            let scale = viewport.size.width / 390
            let everyone = residents
            let selection = visit.selection
            let selected = everyone.first { $0.id.agentID == selection?.assignment.agentID }
            let entry = floor.entryOffset(for: selected?.pose)
            // Use the same origin for the first tiles and hit tests as the
            // scroll view. A centered fallback can leave the selected pet inert.
            let offset = measuredOffset ?? entry
            let visible = everyone.filter { $0.pose.visible(at: offset) }.sorted { $0.pose.y < $1.pose.y }
            let layers = floor.visibleLayers(light, x: offset)
            let assets = Assets(plates: Set(layers.map(\.name)),
                                strips: Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0.strip) }))
            let moving = !visible.isEmpty && selected == nil && !reduceMotion
            let interval = visible.contains { $0.pose.action == "walk" } ? 33 : 120
            ScrollViewReader { scroller in
                ScrollView(.horizontal) {
                    ZStack(alignment: .topLeading) {
                        if layers.allSatisfy({ artwork.images[$0.name] != nil }) {
                            ForEach(layers, id: \.name) { layer in
                                plate(layer, scale: scale, offset: offset)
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
                                animal(resident, scale: scale, offset: offset, preview: resident.id == selected?.id ? selection : nil)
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
                    .onGeometryChange(for: Double.self) { content in
                        -content.frame(in: .scrollView(axis: .horizontal)).minX / scale
                    } action: { origin in
                        measuredOffset = min(780, max(0, origin))
                    }
                }
                // A roster or detail return creates a new scroll view. Place it
                // during layout, before the first scroll preference arrives.
                .defaultScrollAnchor(UnitPoint(x: entry / (floor.canvas.width - 390), y: 0.5))
                .scrollIndicators(.hidden)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityIdentifier("cafe-pan")
                // Only a new selection on an already mounted floor should
                // scroll again. Manual panning must not retrigger the jump.
                .onChange(of: selected?.id) {
                    guard let selected, !(offset + 70...offset + 320).contains(selected.pose.x) else { return }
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
                artwork = .init(images: [:], strips: [:])
            }
            .task(id: assets) {
                // Publish a complete replacement. Removing the old clip first
                // removes both its drawing and its Button between down and up.
                let required = assets.plates.union(assets.strips.values)
                var ready = artwork.images.filter { required.contains($0.key) }
                for name in required.sorted() where ready[name] == nil {
                    let image = await decoder.image(name, in: folder)
                    guard !Task.isCancelled else { return }
                    guard let image else { failed(); return }
                    ready[name] = image
                }
                guard !Task.isCancelled else { return }
                artwork = .init(images: ready, strips: assets.strips)
            }
            .task(id: moving ? interval : 0) {
                guard moving else { return }
                #if DEBUG
                // Freeze only the isolated UI-test host. Roster and detail returns
                // still have to restore this time through the normal visit.
                let process = ProcessInfo.processInfo
                if process.arguments.contains("-MacLoungeUITestCafe"),
                   let raw = process.environment["MACLOUNGE_CAFE_FLOOR_SECONDS"],
                   let seconds = Double(raw), (0...60).contains(seconds) {
                    elapsed = seconds
                    return
                }
                #endif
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

    @ViewBuilder private func plate(_ layer: CafeFloor.Layer, scale: Double, offset: Double) -> some View {
        if let image = artwork.images[layer.name] {
            // Snap one shared edge in *viewport* pixels, including the fractional scroll.
            let start = edge(layer.clip.minX, scale, offset)
            let end = edge(layer.clip.maxX, scale, offset)
            Image(decorative: image, scale: 1).resizable()
                .frame(width: layer.rect.width * scale, height: layer.rect.height * scale)
                .offset(x: layer.rect.minX * scale - start)
                .frame(width: end - start, alignment: .leading)
                .clipped(antialiased: false)
                .offset(x: start, y: layer.rect.minY * scale)
                .allowsHitTesting(false)
        }
    }

    private func edge(_ x: Double, _ scale: Double, _ offset: Double) -> Double {
        ((x - offset) * scale * displayScale).rounded() / displayScale + offset * scale
    }

    @ViewBuilder private func animal(_ resident: Resident, scale: Double, offset: Double,
                                     preview: Index.Evidence?) -> some View {
        let pose = resident.pose
        let cel = artwork.tile(for: resident.id, strip: resident.strip, frame: pose.frame)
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
        if cel != nil, let target = pose.target(at: offset, scale: scale) {
            Button {
                if let preview { visit.openPreview(preview) }
                else { visit.select(resident.evidence, detail: false) }
            } label: {
                Color.clear.frame(width: target.width, height: target.height)
                    .contentShape(Rectangle())
            }
            .position(x: target.midX, y: target.midY)
            .preference(key: OnScreenCount.self, value: page.agents.count > CafeFloor.capacity ? 1 : 0)
            .accessibilityLabel(preview == nil ? "Team member \(resident.id.agentID)" : "Show evidence for \(resident.id.agentID)")
            .accessibilityIdentifier(preview == nil ? "cafe-animal-\(resident.id.agentID)" : "cafe-marker")
        }
    }
}

private struct ReviewImages {
    let background, researcher, reviewer: CGImage
}

private extension CafeDecoder {
    // Flatten the overlapping plates inside the selected crop one at a time.
    // The standard room cache never holds these images or the two active clips.
    func reviewBackdrop(_ floor: CafeFloor, folder: URL) -> CGImage? {
        let window = CafeFloor.ReviewMotion.window
        guard let context = CGContext(data: nil, width: Int(window.width * 2), height: Int(window.height * 2),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: 2, y: 2)
        func local(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - window.minX, y: window.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        // A fixed illustration for a past record, independent of the live room clock.
        for layer in floor.layers("day") {
            guard let plate = image(layer.name, in: folder),
                  plate.width == Int(layer.rect.width * 2), plate.height == Int(layer.rect.height * 2)
            else { return nil }
            context.saveGState()
            context.clip(to: local(layer.clip))
            context.draw(plate, in: local(layer.rect))
            context.restoreGState()
        }
        return context.makeImage()
    }

    func reviewImages(_ floor: CafeFloor, folder: URL, record: CottageEvidenceIndex.Discussion,
                      motion: CafeFloor.ReviewMotion) -> ReviewImages? {
        func clip(_ event: CottageEvidenceIndex.Evidence, pose: CafeFloor.Pose) -> CGImage? {
            let pet = floor.appearance(device: event.key.deviceID, agent: event.assignment.agentID)
            let suffix = pose.action == "sit" ? "@0" : ""
            let frames = pose.action == "sit" ? 1 : pose.action == "carry" ? 16 : 8
            guard let strip = image("cafe-\(pet)-\(pose.action)\(suffix)", in: folder),
                  strip.width == frames * 400, strip.height == 320 else { return nil }
            return strip
        }
        let poses = motion.poses(at: 0)
        guard let backdrop = reviewBackdrop(floor, folder: folder),
              let left = clip(record.request, pose: poses.researcher),
              let right = clip(record.read, pose: poses.reviewer) else { return nil }
        return ReviewImages(background: backdrop, researcher: left, reviewer: right)
    }
}

struct CafeReviewScene: View {
    let floor: CafeFloor
    let folder: URL
    let discussion: CottageEvidenceIndex.Discussion
    let motion: CafeFloor.ReviewMotion
    let current: () -> Bool
    @State private var images: ReviewImages?
    @State private var unavailable = false
    @State private var tick = 0
    private static let decoder = CafeDecoder()

    var body: some View {
        VStack(spacing: 0) {
            if let images {
                Image(decorative: images.background, scale: 2)
                    .resizable().scaledToFit()
                    .overlay {
                        GeometryReader { box in
                            let scale = box.size.width / CafeFloor.ReviewMotion.width
                            let poses = motion.poses(at: tick)
                            let active = motion.step == .request ? poses.researcher : poses.reviewer
                            let mark = active.highlight
                            Ellipse().fill(LoungeStyle.lime)
                                .overlay { Ellipse().strokeBorder(LoungeStyle.ink, lineWidth: 1.5) }
                                .frame(width: mark.width * scale, height: mark.height * scale)
                                .position(x: mark.midX * scale, y: mark.midY * scale)
                            animal(poses.researcher, strip: images.researcher, scale: scale)
                            animal(poses.reviewer, strip: images.reviewer, scale: scale)
                            if motion.step != .request || tick == motion.frames {
                                Image(systemName: motion.step.symbol)
                                    .font(.system(size: 21 * scale, weight: .semibold))
                                    .foregroundStyle(LoungeStyle.ink)
                                    .frame(width: 60 * scale, height: 43 * scale)
                                    .background(motion.step.tint, in: Capsule())
                                    .overlay { Capsule().strokeBorder(LoungeStyle.ink, lineWidth: 2) }
                                    .position(x: active.x * scale, y: (active.rect.minY - 29) * scale)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            } else if !unavailable {
                // Keep the rows in place while the local WebP files are decoded.
                Color.clear.aspectRatio(CafeFloor.ReviewMotion.window.size, contentMode: .fit)
            }
        }
        .task {
            guard current() else { unavailable = true; return }
            let art = await Self.decoder.reviewImages(floor, folder: folder, record: discussion, motion: motion)
            guard !Task.isCancelled else { return }
            guard let art, current() else { unavailable = true; return }
            images = art
            let start = ContinuousClock.now
            for frame in 1...motion.frames {
                let time = motion.duration * Double(frame) / Double(motion.frames)
                do { try await Task.sleep(until: start + .seconds(time), clock: .continuous) } catch { return }
                guard !Task.isCancelled else { return }
                tick = frame
            }
        }
        .onDisappear { images = nil; tick = 0 }
    }

    @ViewBuilder private func animal(_ pose: CafeFloor.Pose, strip: CGImage, scale: Double) -> some View {
        if let tile = strip.cropping(to: CGRect(x: pose.frame * 400, y: 0, width: 400, height: 320)) {
            Ellipse().fill(Color(red: 57 / 255, green: 32 / 255, blue: 26 / 255).opacity(0.24))
                .frame(width: 74 * scale, height: 9 * scale)
                .blur(radius: 3 * scale)
                .position(x: pose.x * scale, y: (pose.y - 3.54) * scale)
            Image(decorative: tile, scale: 1).resizable()
                .frame(width: pose.rect.width * scale, height: pose.rect.height * scale)
                .scaleEffect(x: pose.mirrored ? -1 : 1)
                .position(x: pose.rect.midX * scale, y: pose.rect.midY * scale)
        }
    }
}
